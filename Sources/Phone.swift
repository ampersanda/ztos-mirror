import Foundation

/// The SSH link to the phone. The system's own ssh makes it, so the keys and
/// settings in ~/.ssh work. On the phone it starts wayvnc for the picture,
/// reachable only through this link, and passes touches to the ztOS shell.
final class Phone {
    enum Event { case scale(Double), ready, ended(String) }

    /// wayvnc's port on the phone. Not 5901: a mirror.sh may be running.
    static let vncPort = 5902

    // one line per event, read by `line` below
    private static func remote(fps: Int) -> String { """
        export XDG_RUNTIME_DIR=/run/user/$(id -u); export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}
        command -v wayvnc >/dev/null || { echo ZT:nowayvnc; exit 3; }
        pkill -u "$(id -u)" -f '^wayvnc -S .*ztmirror' 2>/dev/null
        s=$(sed -n 's/^scale *= *//p' ~/.config/ztmetro/config 2>/dev/null | tail -1); echo "ZT:scale ${s:-3}"
        log=$XDG_RUNTIME_DIR/ztmirror-vnc.log; c=$XDG_RUNTIME_DIR/ztmetro.ctl
        wayvnc -S "$XDG_RUNTIME_DIR/ztmirror-vnc.ctl" --disable-input --max-fps=\(fps) 127.0.0.1 \(vncPort) >"$log" 2>&1 & W=$!
        { while IFS= read -r l; do [ -p "$c" ] && printf '%s\\n' "$l" > "$c"; done; kill $W 2>/dev/null; } <&0 & R=$!
        trap 'kill $W $R 2>/dev/null' EXIT
        sleep 1; kill -0 $W 2>/dev/null || { echo "ZT:novnc $(tail -n 1 "$log")"; exit 4; }
        echo ZT:ready
        wait $W
        echo "ZT:vncdied $(grep -E 'ERROR|Warning' "$log" | tail -n 1)"
        """
    }

    static let folder: URL = {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ztOS Mirror")
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()
    static let knownHosts = folder.appendingPathComponent("known_hosts")

    /// A free port on this Mac for the tunnel's near end.
    static func freePort() -> Int {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p -> Int32 in
                _ = bind(s, p, len)
                return getsockname(s, p, &len)
            }
        }
        return Int(UInt16(bigEndian: a.sin_port))
    }

    let port = Phone.freePort()
    private let ssh = Process()
    private let input = Pipe()
    private var errors = ""
    private var said = false

    /// `on` is called on the main queue. `.ended` comes once, with what to tell the person.
    init(host: String, user: String, password: String, key: String, fps: Int, on: @escaping (Event) -> Void) {
        var env = ProcessInfo.processInfo.environment
        var options = ["StrictHostKeyChecking=accept-new", "UserKnownHostsFile=\(Phone.knownHosts.path)",
                       "ExitOnForwardFailure=yes", "ConnectTimeout=8", "ServerAliveInterval=10",
                       "ServerAliveCountMax=6", "NumberOfPasswordPrompts=1"]
        // only that key: ssh would try every key it knows first, and a phone hangs up after a few
        let identity = key.isEmpty ? [] : ["-i", key, "-o", "IdentitiesOnly=yes"]
        if password.isEmpty {
            options.append("BatchMode=yes")  // keys only, and no question on a terminal we don't have
        } else {
            // ssh asks this script for the password; it is never on a command line
            let ask = Phone.folder.appendingPathComponent("askpass.sh")
            try? "#!/bin/sh\nprintf '%s\\n' \"$ZTMIRROR_PASSWORD\"\n".write(to: ask, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ask.path)
            env["SSH_ASKPASS"] = ask.path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["ZTMIRROR_PASSWORD"] = password
        }
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = options.flatMap { ["-o", $0] } + identity
            + ["-L", "127.0.0.1:\(port):127.0.0.1:\(Phone.vncPort)", "--", "\(user)@\(host)", Phone.remote(fps: fps)]
        ssh.environment = env
        ssh.standardInput = input
        let (out, err) = (Pipe(), Pipe())
        ssh.standardOutput = out
        ssh.standardError = err

        var text = ""
        out.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            DispatchQueue.main.async {
                text += s
                while let nl = text.firstIndex(of: "\n") {
                    self.line(String(text[..<nl]), on)
                    text = String(text[text.index(after: nl)...])
                }
            }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            DispatchQueue.main.async { self.errors += s }
        }
        ssh.terminationHandler = { _ in
            // after the pipes' last lines, which are queued on main before this
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.end(Phone.reason(self.errors), on)
            }
        }
        do { try ssh.run() } catch { end("Could not start ssh: \(error.localizedDescription)", on) }
    }

    private func line(_ l: String, _ on: (Event) -> Void) {
        if l.hasPrefix("ZT:scale "), let s = Double(l.dropFirst(9)), s > 0 { on(.scale(s)) }
        else if l == "ZT:ready" { on(.ready) }
        else if l == "ZT:nowayvnc" { end("The phone has no wayvnc. Install it there: sudo pacman -S wayvnc", on) }
        else if l.hasPrefix("ZT:novnc") { end("wayvnc did not start on the phone. \(l.dropFirst(9))", on) }
        else if l.hasPrefix("ZT:vncdied") { end("wayvnc stopped on the phone. \(l.dropFirst(11))", on) }
    }

    private func end(_ why: String, _ on: (Event) -> Void) {
        guard !said else { return }
        said = true
        on(.ended(why))
    }

    /// ssh's own words, made into one line a person can act on.
    static func reason(_ errors: String) -> String {
        if errors.contains("IDENTIFICATION HAS CHANGED") {
            return "This is not the phone this Mac saw before at that address. If you flashed it again, choose Forget Saved Phones in the menu and connect again."
        }
        if errors.contains("UNPROTECTED PRIVATE KEY") { return "ssh will not use that key file: others can read it. Run chmod 600 on it." }
        if errors.contains("Permission denied") {
            return "The phone refused the user name, the password or the key. If the phone takes keys only, choose its key file at SSH key."
        }
        if errors.contains("timed out") || errors.contains("No route") || errors.contains("Could not resolve")
            || errors.contains("Connection refused") {
            return "No phone answered at that address. Is the cable in, and the phone on?"
        }
        let last = errors.split(separator: "\n").last.map(String.init) ?? ""
        return last.isEmpty ? "The link to the phone closed." : last
    }

    /// One command for the shell's control pipe: `down 1 X Y`, `move 1 X Y`, `up 1` in its points, `back`, `home`, `screen on`.
    func send(_ command: String) {
        guard ssh.isRunning else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    func close() {
        said = true
        if ssh.isRunning { ssh.terminate() }
    }
}
