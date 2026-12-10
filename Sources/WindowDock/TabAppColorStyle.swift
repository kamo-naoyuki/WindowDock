import AppKit
import WindowDockCore

/// Where the colors of tabs colored by application come from.
enum TabAppColorStyle: String, CaseIterable {
    /// The main color of the application's icon; an icon without one takes a palette color.
    case icon
    /// Palette colors that differ between the applications in a workspace.
    case distinct

    var title: String {
        switch self {
        case .icon: "アプリのアイコンに近い色"
        case .distinct: "アプリごとに区別しやすい色"
        }
    }
}

@MainActor
struct TabAppColorStyleSettings {
    private static let key = "tabAppColorStyle"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var style: TabAppColorStyle {
        guard let value = defaults.string(forKey: Self.key) else { return .icon }
        guard let style = TabAppColorStyle(rawValue: value) else {
            WindowAccess.logger.error("Invalid tab app color style: \(value, privacy: .public)")
            return .icon
        }
        return style
    }

    func setStyle(_ style: TabAppColorStyle) {
        defaults.set(style.rawValue, forKey: Self.key)
    }
}

extension IconColor {
    /// The main color of an icon drawn at tab size, where app icons show their simplified look.
    @MainActor
    static func dominant(in image: NSImage) -> IconColor? {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        return drawn ? dominant(inPremultipliedRGBA: pixels) : nil
    }

    var color: NSColor {
        NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
    }
}
