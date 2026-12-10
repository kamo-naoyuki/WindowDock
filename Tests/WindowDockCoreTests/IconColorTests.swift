import WindowDockCore
import XCTest

final class IconColorTests: XCTestCase {
    private func pixels(_ groups: [(count: Int, rgba: [UInt8])]) -> [UInt8] {
        groups.flatMap { group in (0 ..< group.count).flatMap { _ in group.rgba } }
    }

    private func hueDistance(_ first: Double, _ second: Double) -> Double {
        let distance = abs(first - second)
        return min(distance, 1 - distance)
    }

    func testSolidColorGivesItsOwnColor() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([(100, [0, 122, 255, 255])])))
        XCTAssertEqual(color.hue, 211.3 / 360, accuracy: 0.002)
        XCTAssertEqual(color.saturation, 1, accuracy: 0.001)
        XCTAssertEqual(color.brightness, 1, accuracy: 0.001)
    }

    func testWhiteAndBlackPartsDoNotDiluteTheColor() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([
            (50, [255, 255, 255, 255]), (20, [20, 20, 20, 255]), (30, [255, 204, 0, 255]),
        ])))
        XCTAssertEqual(color.hue, 48.0 / 360, accuracy: 0.002)
        XCTAssertEqual(color.saturation, 1, accuracy: 0.001)
        XCTAssertEqual(color.brightness, 1, accuracy: 0.001)
    }

    func testColorlessIconsHaveNoColor() {
        XCTAssertNil(IconColor.dominant(inPremultipliedRGBA: pixels([
            (40, [0, 0, 0, 255]), (30, [255, 255, 255, 255]), (30, [128, 120, 125, 255]),
        ])))
        XCTAssertNil(IconColor.dominant(inPremultipliedRGBA: pixels([
            (97, [240, 240, 240, 255]), (3, [255, 0, 0, 255]),
        ])))
        XCTAssertNil(IconColor.dominant(inPremultipliedRGBA: pixels([(100, [0, 0, 0, 0])])))
        XCTAssertNil(IconColor.dominant(inPremultipliedRGBA: []))
    }

    func testFaintPixelsAreIgnored() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([
            (60, [100, 0, 0, 100]), (40, [0, 200, 0, 255]),
        ])))
        XCTAssertEqual(color.hue, 1.0 / 3, accuracy: 0.002)
    }

    func testPremultipliedPixelsGiveTheirUnpremultipliedColor() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([(100, [0, 61, 128, 128])])))
        XCTAssertEqual(color.hue, 211.3 / 360, accuracy: 0.005)
        XCTAssertEqual(color.brightness, 1, accuracy: 0.01)
    }

    /// Red and blue parts give red, the larger one, rather than a purple neither part shows.
    func testMostCommonHueWinsWithoutMixingOtherHues() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([
            (40, [0, 0, 255, 255]), (60, [255, 0, 0, 255]),
        ])))
        XCTAssertLessThan(hueDistance(color.hue, 0), 0.002)
    }

    /// Reds on both sides of hue 0 average to red, not to the cyan opposite it.
    func testHuesAcrossRedAverageToRed() throws {
        let color = try XCTUnwrap(IconColor.dominant(inPremultipliedRGBA: pixels([
            (50, [255, 0, 21, 255]), (50, [255, 21, 0, 255]),
        ])))
        XCTAssertLessThan(hueDistance(color.hue, 0), 0.005)
    }

    func testTintKeepsTheHueAndRaisesFaintOrDarkColors() {
        let dark = IconColor(hue: 0.6, saturation: 0.2, brightness: 0.3).tint
        XCTAssertEqual(dark, IconColor(hue: 0.6, saturation: 0.45, brightness: 0.65))
        let vivid = IconColor(hue: 0.1, saturation: 0.9, brightness: 0.8)
        XCTAssertEqual(vivid.tint, vivid)
    }
}
