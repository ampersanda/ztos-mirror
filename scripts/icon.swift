// The app icon: a ztOS tile with a phone outline on it. Writes assets/AppIcon.icns.
// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift scripts/icon.swift assets
import AppKit

let folder = CommandLine.arguments[1]
let set = "\(NSTemporaryDirectory())AppIcon.iconset"
try? FileManager.default.removeItem(atPath: set)
try! FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)

func png(_ px: Int) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let s = CGFloat(px) / 1024
  // the tile, inside the margin macOS icons keep
  NSColor(red: 0, green: 0x50 / 255.0, blue: 0xEF / 255.0, alpha: 1).setFill()
  NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
               xRadius: 185 * s, yRadius: 185 * s).fill()
  // the phone
  NSColor.white.setStroke()
  let phone = NSBezierPath(roundedRect: NSRect(x: 372 * s, y: 250 * s, width: 280 * s, height: 524 * s),
                           xRadius: 36 * s, yRadius: 36 * s)
  phone.lineWidth = 36 * s
  phone.stroke()
  // two tiles on its screen
  NSColor.white.setFill()
  NSRect(x: 430 * s, y: 560 * s, width: 72 * s, height: 72 * s).fill()
  NSRect(x: 522 * s, y: 560 * s, width: 72 * s, height: 72 * s).fill()
  NSRect(x: 430 * s, y: 468 * s, width: 164 * s, height: 72 * s).fill()
  return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
  try! png(size).write(to: URL(fileURLWithPath: "\(set)/icon_\(size)x\(size).png"))
  try! png(size * 2).write(to: URL(fileURLWithPath: "\(set)/icon_\(size)x\(size)@2x.png"))
}
let p = try! Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set, "-o", "\(folder)/AppIcon.icns"])
p.waitUntilExit()
exit(p.terminationStatus)
