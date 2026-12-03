import AppKit

enum Theme {
    static let background = color(light: 0xFFFFFF, dark: 0x141211)
    static let surface = color(light: 0xFFFFFF, dark: 0x1A1817)
    static let sidebar = color(light: 0xFAFAF9, dark: 0x181615)
    static let border = color(light: 0xE7E5E4, dark: 0x2A2725)
    static let text = color(light: 0x0C0A09, dark: 0xE7E5E4)
    static let muted = color(light: 0x79716B, dark: 0x8A837E)
    static let hover = color(light: 0xFFF7ED, dark: 0x221F1D)
    static let accent = rgb(0xF54900)
    static let green = rgb(0x00A63E)
    static let red = rgb(0xE7000B)
    static let stone = rgb(0x79716B)

    private static let fonts = NSCache<NSNumber, NSFont>()

    static func font(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let isBold = weight >= .semibold
        let key = NSNumber(value: Double(size) * (isBold ? -1 : 1))
        if let cached = fonts.object(forKey: key) { return cached }
        let font = NSFont(name: isBold ? "JetBrainsMono-Bold" : "JetBrainsMono-Regular", size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: weight)
        fonts.setObject(font, forKey: key)
        return font
    }

    private static func color(light: Int, dark: Int) -> NSColor {
        let light = rgb(light), dark = rgb(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
