import Cocoa
import zlib

/// The phone's picture: a small VNC (RFB 3.8) reader for wayvnc, ZRLE only,
/// drawn in this view. The mouse over it is one finger on the phone.
final class Screen: NSView {
    /// "down", "move" or "up", and the place as 0...1 from the top left.
    var touch: ((String, NSPoint) -> Void)?
    /// The phone's screen in pixels, once known. Main queue.
    var onSize: ((NSSize) -> Void)?
    /// The picture stopped, with what to tell the person. Main queue, once.
    var onEnd: ((String) -> Void)?

    private struct Ended: Error { let why: String }
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var stopped = false
    /// The picture as it is now, for a screenshot. Main queue.
    private(set) var image: CGImage?
    private var latest: (Data, Int, Int)?  // the same, for a recording that begins on a still screen
    private var recorder: Recorder?
    private var frames = 0

    /// Frames that came since the last call.
    func counted() -> Int {
        lock.lock()
        defer { frames = 0; lock.unlock() }
        return frames
    }

    /// Start (with a recorder) or stop (nil) writing the frames to a film.
    func record(_ r: Recorder?) {
        lock.lock()
        recorder = r
        if let (data, w, h) = latest { r?.add(data, width: w, height: h) }
        lock.unlock()
    }
    private var stage = "hello"

    init(port: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resize
        Thread.detachNewThread {
            var why = ""
            do { try self.run(port) } catch let e as Ended { why = e.why } catch { why = "\(error)" }
            DispatchQueue.main.async { if !self.stopped { self.onEnd?(why) } }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        lock.lock()
        stopped = true
        if fd >= 0 { shutdown(fd, SHUT_RDWR) }  // wakes the reader; it closes
        lock.unlock()
    }

    // MARK: mouse

    private func at(_ e: NSEvent) -> NSPoint {
        let p = convert(e.locationInWindow, from: nil)
        return NSPoint(x: min(max(p.x / bounds.width, 0), 1), y: min(max(1 - p.y / bounds.height, 0), 1))
    }
    override func mouseDown(with e: NSEvent) { touch?("down", at(e)) }
    override func mouseDragged(with e: NSEvent) { touch?("move", at(e)) }
    override func mouseUp(with e: NSEvent) { touch?("up", at(e)) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The wheel or two fingers on the trackpad: a second finger that drags, lifted when the scrolling rests.
    private var wheel: (at: NSPoint, lift: DispatchWorkItem)?
    override func scrollWheel(with e: NSEvent) {
        var p = wheel?.at ?? at(e)
        if wheel == nil { touch?("down2", p) }
        wheel?.lift.cancel()
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
        p.x = min(max(p.x + e.scrollingDeltaX * k / bounds.width, 0), 1)
        p.y = min(max(p.y + e.scrollingDeltaY * k / bounds.height, 0), 1)
        touch?("move2", p)
        let lift = DispatchWorkItem { [weak self] in self?.wheel = nil; self?.touch?("up2", p) }
        wheel = (p, lift)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: lift)
    }

    // MARK: the link, on its own thread

    private func read(_ n: Int) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = b.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, n - got, 0) }
            if r <= 0 { NSLog("screen: recv %d errno %d after %d of %d, stage %@", r, errno, got, n, self.stage); throw Ended(why: "The picture from the phone stopped.") }
            got += r
        }
        return b
    }

    private func write(_ b: [UInt8]) throws {
        var sent = 0
        while sent < b.count {
            let r = b.withUnsafeBytes { send(fd, $0.baseAddress! + sent, b.count - sent, 0) }
            if r <= 0 { throw Ended(why: "The picture from the phone stopped.") }
            sent += r
        }
    }

    private func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
    private func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) << 16 | u16(b, i + 2) }

    /// The tunnel answers before wayvnc does, and then hangs up: try again a few times.
    private func hello(_ port: Int) throws {
        for _ in 0..<12 {
            let s = socket(AF_INET, SOCK_STREAM, 0)
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = in_port_t(port).bigEndian
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            } == 0
            lock.lock()
            let quit = stopped
            if !quit { fd = s }
            lock.unlock()
            if quit { close(s); throw Ended(why: "") }
            if ok, let v = try? read(12), v.starts(with: Array("RFB ".utf8)) { return }
            lock.lock(); fd = -1; lock.unlock()
            close(s)
            Thread.sleep(forTimeInterval: 0.4)
        }
        throw Ended(why: "The phone's screen sharing (wayvnc) did not answer.")
    }

    private func run(_ port: Int) throws {
        try hello(port)
        defer { lock.lock(); close(fd); fd = -1; lock.unlock() }
        stage = "version"
        try write(Array("RFB 003.008\n".utf8))
        let kinds = try read(Int(try read(1)[0]))
        // 1 is "no password": wayvnc listens on the phone itself only, behind SSH
        guard kinds.contains(1) else { throw Ended(why: "The phone's screen sharing asks for a password this app does not give.") }
        try write([1])
        guard try read(4) == [0, 0, 0, 0] else { throw Ended(why: "The phone's screen sharing refused.") }
        try write([1])  // shared: leave other viewers on
        let head = try read(24)
        var (w, h) = (u16(head, 0), u16(head, 2))
        _ = try read(u32(head, 20))  // its name
        guard w > 0, h > 0 else { throw Ended(why: "The phone gave no screen size.") }
        // pixels as blue, green, red, unused: what CGImage reads below
        try write([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
        // ZRLE, and DesktopSize (-223): wayvnc opens at the shell's points and then says the real size
        try write([2, 0, 0, 2, 0, 0, 0, 16, 0xff, 0xff, 0xff, 0x21])
        let sized = { (w: Int, h: Int) in DispatchQueue.main.async { self.onSize?(NSSize(width: w, height: h)) } }
        sized(w, h)

        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        var z = z_stream()
        guard inflateInit_(&z, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Ended(why: "zlib did not start.") }
        defer { inflateEnd(&z) }
        func request(_ all: Bool) -> [UInt8] {
            [3, all ? 0 : 1, 0, 0, 0, 0, UInt8(w >> 8), UInt8(w & 255), UInt8(h >> 8), UInt8(h & 255)]
        }
        stage = "first frame"
        try write(request(true))
        while true {
            switch try read(1)[0] {
            case 0:  // picture
                let n = u16(try read(3), 1)
                var all = false
                for _ in 0..<n {
                    let r = try read(12)
                    let (x, y, rw, rh) = (u16(r, 0), u16(r, 2), u16(r, 4), u16(r, 6))
                    if r[8...11] == [0xff, 0xff, 0xff, 0x21] {  // the screen has a new size
                        guard rw > 0, rh > 0 else { throw Ended(why: "The phone gave no screen size.") }
                        (w, h, all) = (rw, rh, true)
                        pixels = [UInt8](repeating: 255, count: w * h * 4)
                        sized(w, h)
                        continue
                    }
                    guard u32(r, 8) == 16, x + rw <= w, y + rh <= h else { throw Ended(why: "The phone sent a picture this app cannot read.") }
                    let data = try inflate(&z, try read(u32(try read(4), 0)))
                    try zrle(data, x, y, rw, rh, w, &pixels)
                }
                if !all { show(pixels, w, h) }
                stage = "frames"
                try write(request(all))
            case 2: break  // bell
            case 3: _ = try read(u32(try read(7), 3))  // its clipboard
            default: throw Ended(why: "The phone sent something this app cannot read.")
            }
        }
    }

    /// One zlib stream runs through the whole connection.
    private func inflate(_ z: inout z_stream, _ input: [UInt8]) throws -> [UInt8] {
        var out = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 1 << 18)
        var input = input
        try input.withUnsafeMutableBufferPointer { src in
            z.next_in = src.baseAddress
            z.avail_in = uInt(src.count)
            repeat {
                let made: Int = try chunk.withUnsafeMutableBufferPointer { dst in
                    z.next_out = dst.baseAddress
                    z.avail_out = uInt(dst.count)
                    let r = zlib.inflate(&z, Z_SYNC_FLUSH)
                    guard r == Z_OK || r == Z_BUF_ERROR || r == Z_STREAM_END else { throw Ended(why: "The phone's picture was damaged on the way.") }
                    return dst.count - Int(z.avail_out)
                }
                out.append(contentsOf: chunk[0..<made])
                if made == 0 { break }
            } while z.avail_in > 0 || z.avail_out == 0
        }
        return out
    }

    /// ZRLE: tiles of 64 x 64, each plain, one colour, a palette, or runs.
    private func zrle(_ d: [UInt8], _ x: Int, _ y: Int, _ rw: Int, _ rh: Int, _ w: Int, _ pixels: inout [UInt8]) throws {
        var i = 0
        let bad = Ended(why: "The phone's picture was damaged on the way.")
        func byte() throws -> UInt8 {
            guard i < d.count else { throw bad }
            i += 1
            return d[i - 1]
        }
        func colour() throws -> (UInt8, UInt8, UInt8) {
            guard i + 3 <= d.count else { throw bad }
            i += 3
            return (d[i - 3], d[i - 2], d[i - 1])
        }
        for ty in stride(from: 0, to: rh, by: 64) {
            for tx in stride(from: 0, to: rw, by: 64) {
                let (tw, th) = (min(64, rw - tx), min(64, rh - ty))
                func put(_ k: Int, _ c: (UInt8, UInt8, UInt8)) {  // k: place in the tile, row by row
                    let p = ((y + ty + k / tw) * w + x + tx + k % tw) * 4
                    pixels[p] = c.0; pixels[p + 1] = c.1; pixels[p + 2] = c.2
                }
                let kind = Int(try byte())
                var palette = [(UInt8, UInt8, UInt8)]()
                let size = kind == 1 ? 1 : kind <= 16 ? kind : kind >= 130 ? kind - 128 : 0
                for _ in 0..<size { palette.append(try colour()) }
                switch kind {
                case 0:
                    for k in 0..<tw * th { put(k, try colour()) }
                case 1:
                    for k in 0..<tw * th { put(k, palette[0]) }
                case 2...16:
                    let bits = kind == 2 ? 1 : kind <= 4 ? 2 : 4
                    for row in 0..<th {
                        var (have, b) = (0, 0)
                        for col in 0..<tw {
                            if have == 0 { b = Int(try byte()); have = 8 }
                            have -= bits
                            let n = (b >> have) & ((1 << bits) - 1)
                            guard n < size else { throw bad }
                            put(row * tw + col, palette[n])
                        }
                    }
                case 128, 130...255:
                    var k = 0
                    while k < tw * th {
                        var c: (UInt8, UInt8, UInt8)
                        var run = 1
                        if kind == 128 {
                            c = try colour()
                        } else {
                            let n = Int(try byte())
                            guard n & 127 < size else { throw bad }
                            c = palette[n & 127]
                            if n < 128 { put(k, c); k += 1; continue }
                        }
                        var more: UInt8
                        repeat { more = try byte(); run += Int(more) } while more == 255
                        guard k + run <= tw * th else { throw bad }
                        for _ in 0..<run { put(k, c); k += 1 }
                    }
                default: throw bad
                }
            }
        }
    }

    private func show(_ pixels: [UInt8], _ w: Int, _ h: Int) {
        let bytes = Data(pixels)
        lock.lock()
        latest = (bytes, w, h)
        frames += 1
        recorder?.add(bytes, width: w, height: h)
        lock.unlock()
        guard let data = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
        DispatchQueue.main.async { self.image = image; self.layer?.contents = image }
    }
}
