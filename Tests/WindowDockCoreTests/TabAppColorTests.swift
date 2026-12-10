import XCTest

@testable import WindowDockCore

final class TabAppColorTests: XCTestCase {
    func testPreferredColorIsStableAndInRange() {
        let index = TabAppColor.preferredIndex(for: "com.google.Chrome", paletteCount: 8)
        XCTAssertTrue((0 ..< 8).contains(index))
        // A fixed value: per-process seeded hashing would change it between launches.
        XCTAssertEqual(index, TabAppColor.preferredIndex(for: "com.google.Chrome", paletteCount: 8))
        XCTAssertEqual(TabAppColor.preferredIndex(for: "", paletteCount: 8), Int(UInt64(0xCBF2_9CE4_8422_2325) % 8))
        XCTAssertEqual(TabAppColor.preferredIndex(for: "x", paletteCount: 0), 0)
    }

    func testGivesEachAppItsPreferredColorWhenFree() {
        let safari = "com.apple.Safari", code = "com.microsoft.VSCode"
        let preferred = [safari, code].map { TabAppColor.preferredIndex(for: $0, paletteCount: 8) }
        XCTAssertNotEqual(preferred[0], preferred[1])
        XCTAssertEqual(TabAppColor.assign([safari, code, safari], paletteCount: 8),
                       [safari: preferred[0], code: preferred[1]])
    }

    func testDifferentAppsGetDifferentColorsWhileAnyAreLeft() {
        let apps = (0 ..< 8).map { "app.\($0)" }
        let colors = TabAppColor.assign(apps, paletteCount: 8)
        XCTAssertEqual(Set(colors.values).count, 8)
        let crowded = TabAppColor.assign(apps + ["app.extra"], paletteCount: 8)
        XCTAssertEqual(crowded.count, 9)
        XCTAssertEqual(crowded["app.extra"], TabAppColor.preferredIndex(for: "app.extra", paletteCount: 8))
    }

    func testAppsKeepTheirColorsAsOthersComeAndGo() {
        // Two apps that prefer the same color: the first takes it, the second moves on.
        let apps = (0 ..< 200).map { "app.\($0)" }
        guard let (first, second) = apps.lazy.flatMap({ a in apps.lazy.map { (a, $0) } }).first(where: {
            $0 != $1 && TabAppColor.preferredIndex(for: $0, paletteCount: 8)
                == TabAppColor.preferredIndex(for: $1, paletteCount: 8)
        }) else { return XCTFail("no colliding apps") }
        let both = TabAppColor.assign([first, second], paletteCount: 8)
        XCTAssertEqual(both[first], TabAppColor.preferredIndex(for: first, paletteCount: 8))
        XCTAssertNotEqual(both[second], both[first])
        // Removing the first app or reordering tabs keeps the second app's color; the removed app is dropped.
        let remaining = TabAppColor.assign([second], keeping: both, paletteCount: 8)
        XCTAssertEqual(remaining, [second: both[second]!])
        XCTAssertEqual(TabAppColor.assign([second, first], keeping: both, paletteCount: 8), both)
    }

    func testIgnoresKeptColorsOutsideThePalette() {
        XCTAssertEqual(TabAppColor.assign(["app"], keeping: ["app": 9], paletteCount: 8),
                       ["app": TabAppColor.preferredIndex(for: "app", paletteCount: 8)])
        XCTAssertEqual(TabAppColor.assign(["app"], paletteCount: 0), [:])
    }
}
