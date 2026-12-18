import XCTest
@testable import LXMusicIOSNative

final class MusicInterfaceTests: XCTestCase {
    func testRemovalKeepsReadingPosition() {
        XCTAssertEqual(MusicNavigation.afterRemoval(at: 1, in: ["a", "c", "d"]), "c")
        XCTAssertEqual(MusicNavigation.afterRemoval(at: 2, in: ["a", "b"]), "b")
        XCTAssertEqual(MusicNavigation.afterRemoval(at: 0, in: ["b"]), "b")
        XCTAssertNil(MusicNavigation.afterRemoval(at: 0, in: [String]()))
    }

    func testOnlyAvailableMovesAreOffered() {
        XCTAssertFalse(MusicNavigation.canMove(0, by: -1, count: 2))
        XCTAssertTrue(MusicNavigation.canMove(0, by: 1, count: 2))
        XCTAssertFalse(MusicNavigation.canMove(1, by: 1, count: 2))
        XCTAssertTrue(MusicNavigation.canMove(1, by: -1, count: 2))
        XCTAssertFalse(MusicNavigation.canMove(0, by: 1, count: 1))
        XCTAssertFalse(MusicNavigation.canMove(2, by: -1, count: 2))
    }

    func testBackgroundAndAutomaticPagesDoNotInterruptSpeech() {
        XCTAssertFalse(MusicNavigation.shouldAnnounce(visible: false, automatic: false, failed: true))
        XCTAssertFalse(MusicNavigation.shouldAnnounce(visible: true, automatic: true, failed: false))
        XCTAssertTrue(MusicNavigation.shouldAnnounce(visible: true, automatic: false, failed: false))
        XCTAssertTrue(MusicNavigation.shouldAnnounce(visible: true, automatic: true, failed: true))
    }

    func testReducedMotionAndUnknownTracksHaveNoSlide() {
        XCTAssertGreaterThan(MusicNavigation.coverOffset(from: 0, to: 1, reduceMotion: false), 0)
        XCTAssertLessThan(MusicNavigation.coverOffset(from: 2, to: 1, reduceMotion: false), 0)
        XCTAssertEqual(MusicNavigation.coverOffset(from: 2, to: 1, reduceMotion: true), 0)
        XCTAssertEqual(MusicNavigation.coverOffset(from: nil, to: 1, reduceMotion: false), 0)
        XCTAssertEqual(MusicNavigation.coverOffset(from: 1, to: 1, reduceMotion: false), 0)
    }

    func testCoverEffectRespectsDisplaySettings() {
        XCTAssertTrue(CoverPalette.enabled(artwork: true, opaque: false, increasedContrast: false))
        XCTAssertFalse(CoverPalette.enabled(artwork: false, opaque: false, increasedContrast: false))
        XCTAssertFalse(CoverPalette.enabled(artwork: true, opaque: true, increasedContrast: false))
        XCTAssertFalse(CoverPalette.enabled(artwork: true, opaque: false, increasedContrast: true))
    }

    func testPaletteUsesBothHalvesAndIgnoresTransparentPixels() throws {
        let palette = try XCTUnwrap(CoverPalette(rgba: [255,0,0,255, 0,0,0,0, 0,0,255,255, 0,0,255,255]))
        XCTAssertGreaterThan(palette.top.x, palette.top.z)
        XCTAssertGreaterThan(palette.bottom.z, palette.bottom.x)
        XCTAssertNil(CoverPalette(rgba: []))
        XCTAssertNil(CoverPalette(rgba: [0,0,0,0, 0,0,0,0]))
        XCTAssertNil(CoverPalette(rgba: [1,2,3]))
    }

    func testCoverSurfacesKeepTextContrast() {
        func luminance(_ rgb: SIMD3<Double>) -> Double {
            func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb.x) + 0.7152 * linear(rgb.y) + 0.0722 * linear(rgb.z)
        }
        for dark in [true, false] {
            for raw: SIMD3<Double> in [.zero, SIMD3(repeating: 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] {
                let background = luminance(CoverPalette.surface(raw, dark: dark))
                for foreground in [CoverPalette.ink(dark: dark), CoverPalette.accent(dark: dark)] {
                    let text = luminance(foreground)
                    XCTAssertGreaterThanOrEqual((max(background, text) + 0.05) / (min(background, text) + 0.05), 4.5)
                }
            }
        }
    }
}
