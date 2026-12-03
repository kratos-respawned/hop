import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Hop.iconset")
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

// macOS 26+ puts an .icns on a gray plate unless its tile matches Apple's grid shape exactly, so no custom squircle.
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 824 * 0.225, cornerHeight: 824 * 0.225, transform: nil)

let steps: CGPath = {
    let path = CGMutablePath()
    path.addLines(between: [(100, 924), (100, 760), (306, 760), (306, 640), (512, 640), (512, 520), (718, 520), (718, 400), (924, 400), (924, 924)].map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}()

func png(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.concatenate(CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: CGFloat(size)))
    ctx.addPath(tile)
    ctx.clip()
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fill(CGRect(x: 100, y: 100, width: 824, height: 824))
    ctx.setFillColor(color(0xF54900))
    ctx.fillEllipse(in: CGRect(x: 582, y: 128, width: 320, height: 320))
    ctx.addPath(steps)
    ctx.setFillColor(color(0x0C0A09))
    ctx.fillPath()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

try png(size: 1024).write(to: root.appendingPathComponent("docs/icon.png"))

let output = root.appendingPathComponent("Resources/Hop.icns")
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", output.path])
iconutil.waitUntilExit()
print(output.path)
