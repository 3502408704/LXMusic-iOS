import Foundation

enum MusicNavigation {
    static func afterRemoval<T>(at index: Int, in remaining: [T]) -> T? {
        remaining.indices.contains(index) ? remaining[index] : remaining.last
    }

    static func coverOffset(from: Int?, to: Int?, reduceMotion: Bool) -> Double {
        guard !reduceMotion, let from, let to, from != to else { return 0 }
        return from < to ? 28 : -28
    }

    static func canMove(_ index: Int, by delta: Int, count: Int) -> Bool {
        (0..<count).contains(index) && (0..<count).contains(index + delta)
    }

    static func shouldAnnounce(visible: Bool, automatic: Bool, failed: Bool) -> Bool {
        visible && (!automatic || failed)
    }
}

/// Premultiplied sRGB thumbnail, split horizontally to retain two distinct cover tones.
struct CoverPalette: Equatable, Sendable {
    static func enabled(artwork: Bool, opaque: Bool, increasedContrast: Bool) -> Bool {
        artwork && !opaque && !increasedContrast
    }

    let top: SIMD3<Double>
    let bottom: SIMD3<Double>

    init?(rgba: [UInt8]) {
        guard !rgba.isEmpty, rgba.count.isMultiple(of: 8) else { return nil }
        func mean(_ pixels: Range<Int>) -> SIMD3<Double>? {
            var sum = SIMD3<Double>.zero
            var alpha = 0.0
            for i in stride(from: pixels.lowerBound, to: pixels.upperBound, by: 4) {
                sum += SIMD3(Double(rgba[i]), Double(rgba[i + 1]), Double(rgba[i + 2]))
                alpha += Double(rgba[i + 3])
            }
            return alpha > 0 ? sum / alpha : nil
        }
        let middle = rgba.count / 2
        let upper = mean(0..<middle), lower = mean(middle..<rgba.count)
        guard let color = upper ?? lower else { return nil }
        top = color
        bottom = lower ?? color
    }

    static func surface(_ color: SIMD3<Double>, dark: Bool) -> SIMD3<Double> {
        let gray = (color.x + color.y + color.z) / 3
        let vivid = color * 1.65 - SIMD3(repeating: gray * 0.65)
        let bounded = SIMD3(max(0, min(vivid.x, 1)), max(0, min(vivid.y, 1)), max(0, min(vivid.z, 1)))
        return dark ? bounded * 0.18 + SIMD3(repeating: 0.035) : bounded * 0.15 + SIMD3(repeating: 0.85)
    }

    static func ink(dark: Bool) -> SIMD3<Double> { dark ? SIMD3(0.79, 0.79, 0.83) : SIMD3(0.30, 0.30, 0.34) }
    static func accent(dark: Bool) -> SIMD3<Double> { dark ? SIMD3(1, 0.55, 0.63) : SIMD3(0.67, 0, 0.18) }
}
