import Foundation

/// The color an application icon mostly shows, used to tint the application's tabs.
public struct IconColor: Equatable, Sendable {
    /// 0 ..< 1, starting at red.
    public var hue: Double
    public var saturation: Double
    public var brightness: Double

    public init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    private static let hueBins = 24
    /// Pixels fainter than this are shadows or anti-aliased edges, not the icon.
    private static let minimumAlpha = 0.5
    /// Pixels with less chroma count as black, white or gray.
    private static let minimumChroma = 0.15
    /// An icon whose colorful pixels add up to less chroma than this share of its opaque pixels counts as colorless.
    private static let minimumColorfulShare = 0.08

    /// The average of the icon's colorful pixels around their most common hue, or nil for a black, white or gray
    /// icon. Pixels of other hues don't mix in, so an icon of red and blue parts gives one of them, not purple.
    /// `pixels` holds premultiplied RGBA bytes, four per pixel.
    public static func dominant(inPremultipliedRGBA pixels: [UInt8]) -> IconColor? {
        struct Sample {
            var hue: Double
            var saturation: Double
            var brightness: Double
            var weight: Double
            var bin: Int
        }
        var samples: [Sample] = []
        var opaque = 0
        var binWeights = [Double](repeating: 0, count: hueBins)
        for offset in stride(from: 0, to: pixels.count - 3, by: 4) {
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha >= minimumAlpha else { continue }
            opaque += 1
            let red = min(Double(pixels[offset]) / 255 / alpha, 1)
            let green = min(Double(pixels[offset + 1]) / 255 / alpha, 1)
            let blue = min(Double(pixels[offset + 2]) / 255 / alpha, 1)
            let maximum = max(red, green, blue)
            let chroma = maximum - min(red, green, blue)
            guard chroma >= minimumChroma else { continue }
            let sector: Double = if maximum == red {
                (green - blue) / chroma
            } else if maximum == green {
                (blue - red) / chroma + 2
            } else {
                (red - green) / chroma + 4
            }
            let hue = (sector / 6).truncatingRemainder(dividingBy: 1) + (sector < 0 ? 1 : 0)
            let bin = min(Int(hue * Double(hueBins)), hueBins - 1)
            samples.append(Sample(hue: hue, saturation: chroma / maximum, brightness: maximum, weight: chroma,
                                  bin: bin))
            binWeights[bin] += chroma
        }
        guard opaque > 0, binWeights.reduce(0, +) >= Double(opaque) * minimumColorfulShare else { return nil }
        func near(_ bin: Int, _ center: Int) -> Bool {
            let distance = abs(bin - center)
            return min(distance, hueBins - distance) <= 1
        }
        let smoothed = (0 ..< hueBins).map { center in
            (0 ..< hueBins).filter { near($0, center) }.reduce(0) { $0 + binWeights[$1] }
        }
        let peak = smoothed.indices.max { smoothed[$0] < smoothed[$1] } ?? 0
        var x = 0.0, y = 0.0, saturation = 0.0, brightness = 0.0, total = 0.0
        for sample in samples where near(sample.bin, peak) {
            x += cos(sample.hue * 2 * .pi) * sample.weight
            y += sin(sample.hue * 2 * .pi) * sample.weight
            saturation += sample.saturation * sample.weight
            brightness += sample.brightness * sample.weight
            total += sample.weight
        }
        guard total > 0 else { return nil }
        let angle = atan2(y, x) / (2 * .pi)
        return IconColor(hue: angle < 0 ? angle + 1 : angle, saturation: saturation / total,
                         brightness: brightness / total)
    }

    /// The same hue, saturated and bright enough to show as a tint behind a tab name.
    public var tint: IconColor {
        IconColor(hue: hue, saturation: max(saturation, 0.45), brightness: max(brightness, 0.65))
    }
}
