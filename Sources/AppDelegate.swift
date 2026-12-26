import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let host = NSTextField(string: UserDefaults.standard.string(forKey: "host") ?? "172.16.42.1")
    private let user = NSTextField(string: UserDefaults.standard.string(forKey: "user") ?? "alarm")
    private let password = NSSecureTextField(string: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    /// A private key file for the phone, for one that is not in ~/.ssh. Empty: ssh's own.
    private var key: String {
        get { UserDefaults.standard.string(forKey: "key") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "key"); keyButton.title = keyTitle }
    }
    private var keyTitle: String { key.isEmpty ? "Choose…" : (key as NSString).lastPathComponent }
    private lazy var keyButton = NSButton(title: keyTitle, target: self, action: #selector(chooseKey))
    private lazy var keyClear = NSButton(title: "Clear", target: self, action: #selector(clearKey))
    private lazy var button = NSButton(title: "Connect", target: self, action: #selector(connect))

    private var phone: Phone?
    private var screen: Screen?
    private var scale = 3.0
    private var size = NSSize(width: 1080, height: 1920)

    func applicationDidFinishLaunching(_ note: Notification) {
        if Installer.needed { return Installer.run() }
        menu()
        _ = ticker
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "ztOS Mirror"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        form()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // open "ztOS Mirror.app" --args -autoconnect YES, or the same with defaults write
        if UserDefaults.standard.bool(forKey: "autoconnect") { connect() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { phone?.close() }

    /// A recording must end before the app does, or the file cannot be played.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let r = recorder else { return .terminateNow }
        recorder = nil
        screen?.record(nil)
        r.finish { _ in NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func menu() {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector?, String, NSEvent.ModifierFlags)]) {
            let m = NSMenu(title: title)
            for (name, action, key, flags) in items {
                if name.isEmpty { m.addItem(.separator()); continue }
                let item = m.addItem(withTitle: name, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = flags
            }
            bar.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = m
        }
        let (cmd, shift): (NSEvent.ModifierFlags, NSEvent.ModifierFlags) = (.command, [.command, .shift])
        add("ztOS Mirror", [
            ("About ztOS Mirror", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", cmd), ("", nil, "", cmd),
            ("Disconnect", #selector(disconnect), "d", cmd), ("Forget Saved Phones", #selector(forget), "", cmd), ("", nil, "", cmd),
            ("Quit ztOS Mirror", #selector(NSApplication.terminate(_:)), "q", cmd),
        ])
        add("File", [
            ("Start Recording", #selector(record), "r", cmd), ("", nil, "", cmd),
            ("Save Screenshot", #selector(saveShot), "s", cmd), ("Copy Screenshot", #selector(copyShot), "c", shift),
            ("", nil, "", cmd), ("Show Recordings and Screenshots", #selector(showFiles), "", cmd),
        ])
        add("Edit", [  // so paste works in the fields
            ("Cut", #selector(NSText.cut(_:)), "x", cmd), ("Copy", #selector(NSText.copy(_:)), "c", cmd),
            ("Paste", #selector(NSText.paste(_:)), "v", cmd), ("Select All", #selector(NSText.selectAll(_:)), "a", cmd),
        ])
        add("View", [
            ("Show Frame Rate", #selector(toggleRate), "", cmd), ("Keep on Top", #selector(toggleTop), "t", cmd), ("", nil, "", cmd),
            ("Actual Size", #selector(actual), "1", cmd), ("Half Size", #selector(half), "2", cmd), ("", nil, "", cmd),
            ("Up to 15 Frames a Second", #selector(rate(_:)), "", cmd), ("Up to 30 Frames a Second", #selector(rate(_:)), "", cmd),
            ("Up to 60 Frames a Second", #selector(rate(_:)), "", cmd),
        ])
        add("Phone", [
            ("Back", #selector(back), "[", cmd), ("Start", #selector(home), "h", shift), ("", nil, "", cmd),
            ("Wake Screen", #selector(wake), "", cmd), ("Turn Screen Off", #selector(sleep), "", cmd),
        ])
        NSApp.mainMenu = bar
    }

    // MARK: menu actions

    private var fps: Int { [15, 30, 60].contains(UserDefaults.standard.integer(forKey: "fps")) ? UserDefaults.standard.integer(forKey: "fps") : 30 }
    private var recorder: Recorder?
    private var said = ""  // a short word in the title: a file saved, a failure
    private lazy var ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
        self.rateNow = self.screen?.counted() ?? 0
        self.title()
    }
    private var rateNow = 0  // frames in the last second

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(record):
            return screen?.image != nil
        case #selector(saveShot), #selector(copyShot), #selector(actual), #selector(half): return screen?.image != nil
        case #selector(back), #selector(home), #selector(wake), #selector(sleep), #selector(disconnect): return phone != nil
        case #selector(toggleRate): item.state = UserDefaults.standard.bool(forKey: "showRate") ? .on : .off
        case #selector(toggleTop): item.state = window.level == .floating ? .on : .off
        case #selector(rate(_:)): item.state = item.title.contains(" \(fps) ") ? .on : .off
        default: break
        }
        return true
    }

    /// ~/Movies/ztOS Mirror or ~/Pictures/ztOS Mirror, and a name with the time in it.
    private func file(_ place: FileManager.SearchPathDirectory, _ ext: String) -> URL {
        let folder = FileManager.default.urls(for: place, in: .userDomainMask)[0].appendingPathComponent("ztOS Mirror")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return folder.appendingPathComponent("ztOS \(f.string(from: Date())).\(ext)")
    }

    @objc private func record() {
        if let r = recorder {
            recorder = nil
            screen?.record(nil)
            r.finish { ok in
                self.say(ok ? "saved \(r.url.lastPathComponent)" : "the recording could not be saved")
                if ok { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
            }
        } else if let screen {
            do {
                let r = try Recorder(url: file(.moviesDirectory, "mp4"), width: Int(size.width), height: Int(size.height))
                recorder = r
                screen.record(r)
            } catch { say("could not start a recording: \(error.localizedDescription)") }
        }
        title()
        // now, and not when the menu next opens: a script or a shortcut reads it too
        NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(at: 0)?.title = recorder == nil ? "Start Recording" : "Stop Recording"
    }

    private func png() -> Data? {
        screen?.image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    @objc private func saveShot() {
        let url = file(.picturesDirectory, "png")
        do { try png()?.write(to: url); say("saved \(url.lastPathComponent)") } catch { say("the screenshot could not be saved") }
    }

    @objc private func copyShot() {
        guard let data = png() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: .png)
        say("copied")
    }

    @objc private func showFiles() {
        NSWorkspace.shared.open(file(.moviesDirectory, "").deletingLastPathComponent())
        NSWorkspace.shared.open(file(.picturesDirectory, "").deletingLastPathComponent())
    }

    @objc private func toggleRate() { UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "showRate"), forKey: "showRate"); title() }
    @objc private func toggleTop() { window.level = window.level == .floating ? .normal : .floating }
    @objc private func actual() { resize(1 / (window.backingScaleFactor)) }
    @objc private func half() { resize(0.5 / (window.backingScaleFactor)) }

    /// `k` window points for one pixel of the phone, no larger than the screen allows.
    private func resize(_ k: CGFloat) {
        let most = (window.screen?.visibleFrame.height ?? 800) - 40
        let h = min(size.height * k, most)
        window.setContentSize(NSSize(width: (h * size.width / size.height).rounded(), height: h))
    }

    /// The phone's wayvnc takes its limit when it starts, so this connects again.
    @objc private func rate(_ item: NSMenuItem) {
        guard let n = [15, 30, 60].first(where: { item.title.contains(" \($0) ") }) else { return }
        UserDefaults.standard.set(n, forKey: "fps")
        if phone != nil { stop(""); connect() }
    }

    @objc private func back() { phone?.send("back") }
    @objc private func home() { phone?.send("home") }
    @objc private func wake() { phone?.send("screen on") }
    @objc private func sleep() { phone?.send("screen off") }

    private func say(_ text: String) {
        said = text
        title()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if self.said == text { self.said = ""; self.title() } }
    }

    /// ztOS Mirror · 28 fps · recording 0:12 · saved …
    private func title() {
        var parts = ["ztOS Mirror"]
        if screen != nil, UserDefaults.standard.bool(forKey: "showRate") { parts.append("\(rateNow) fps") }
        if let r = recorder {
            let t = Int(Date().timeIntervalSince(r.began))
            parts.append(String(format: "recording %d:%02d", t / 60, t % 60))
        }
        if !said.isEmpty { parts.append(said) }
        window.title = parts.joined(separator: " · ")
    }

    /// The first screen: where the phone is and who to sign in as.
    private func form(_ message: String = "") {
        password.placeholderString = "empty to use an SSH key"
        status.stringValue = message
        status.textColor = .secondaryLabelColor
        button.keyEquivalent = "\r"
        button.isEnabled = true
        let title = NSTextField(labelWithString: "Show a ztOS phone here")
        title.font = .systemFont(ofSize: 20, weight: .medium)
        let help = NSTextField(wrappingLabelWithString:
            "Plug the phone into this Mac with a USB cable. A new ztOS has the user alarm with the password alarm.")
        help.textColor = .secondaryLabelColor
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Address"), host],
            [NSTextField(labelWithString: "User"), user],
            [NSTextField(labelWithString: "Password"), password],
            [NSTextField(labelWithString: "SSH key"), NSStackView(views: [keyButton, keyClear])],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        let stack = NSStackView(views: [title, help, grid, button, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 28, left: 24, bottom: 24, right: 24)
        let box = NSView()
        box.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48),
        ])
        window.contentView = box
        window.makeFirstResponder(nil)  // not the password field: macOS hangs its Passwords… bubble over the row below
    }

    @objc private func connect() {
        let (h, u) = (host.stringValue.trimmingCharacters(in: .whitespaces), user.stringValue.trimmingCharacters(in: .whitespaces))
        // nothing that ssh could read as an option or a second word
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:"))
        guard !h.isEmpty, !u.isEmpty, !h.hasPrefix("-"), !u.hasPrefix("-"),
              (h + u).unicodeScalars.allSatisfy(ok.contains) else {
            status.stringValue = "Write the phone's address and the user name, with no spaces."
            return
        }
        UserDefaults.standard.set(h, forKey: "host")
        UserDefaults.standard.set(u, forKey: "user")
        button.isEnabled = false
        status.stringValue = "Connecting…"
        phone = Phone(host: h, user: u, password: password.stringValue, key: key, fps: fps) { [weak self] event in
            guard let self else { return }
            switch event {
            case .scale(let s): self.scale = s
            case .ready: self.picture()
            case .ended(let why): self.stop(why)
            }
        }
    }

    /// The phone's wayvnc, through the tunnel's end on this Mac.
    private func picture() {
        guard let phone else { return }
        let view = Screen(port: phone.port)
        view.touch = { what, p in self.touch(what, p) }  // the app delegate lives as long as the app
        view.onSize = { size in
            guard view === self.screen else { return }
            self.size = size
            if self.window.contentView !== view { self.window.contentView = view }
            self.fit()
        }
        // the link's own reason, if it has one, comes a moment later and says more
        view.onEnd = { why in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if view === self.screen { self.stop(why) } } }
        screen = view
    }

    private func stop(_ why: String) {
        if recorder != nil { record() }  // keep what was filmed
        phone?.close()
        phone = nil
        screen?.stop()
        screen = nil
        window.contentAspectRatio = .zero
        window.resizeIncrements = NSSize(width: 1, height: 1)
        form(why)
    }

    @objc private func chooseKey() {
        let panel = NSOpenPanel()
        panel.message = "The private key the phone accepts, such as id_ed25519"
        panel.showsHiddenFiles = true  // keys are often in ~/.ssh
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url { key = url.path }
    }

    @objc private func clearKey() { key = "" }

    @objc private func disconnect() { if phone != nil { stop("") } }

    @objc private func forget() {
        try? FileManager.default.removeItem(at: Phone.knownHosts)
        if phone == nil { status.stringValue = "Forgotten. The next phone to answer is taken as yours." }
    }

    func windowWillClose(_ note: Notification) { screen?.stop(); phone?.close() }

    /// The window keeps the phone's shape, at the height it has now.
    private func fit() {
        window.contentAspectRatio = size
        let h = min(window.contentLayoutRect.height, (window.screen?.visibleFrame.height ?? 800) - 60)
        window.setContentSize(NSSize(width: (h * size.width / size.height).rounded(), height: h))
    }

    /// "down", "move", "up" for the mouse; the same with a 2 for the wheel's finger.
    private func touch(_ what: String, _ p: NSPoint) {
        let id = what.hasSuffix("2") ? 2 : 1
        let verb = what.replacingOccurrences(of: "2", with: "")
        // the shell counts in its own points: pixels over its scale
        let (x, y) = (p.x * size.width / scale, p.y * size.height / scale)
        phone?.send(verb == "up" ? "up \(id)" : String(format: "%@ %d %.1f %.1f", verb, id, x, y))
    }
}
