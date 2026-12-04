import XCTest

@testable import WindowDockCore

final class OtherSpaceWindowSearchTests: XCTestCase {
    func testLooksOnlyForUnlistedWindowsOnSpacesNotShown() {
        let targets = OtherSpaceWindowSearch.targets(
            windows: [1, 2, 3, 4, 5],
            listed: [1],
            spaces: [1: [7], 2: [9], 3: [7], 4: [], 5: [7, 9]],
            shown: [7]
        )
        XCTAssertEqual(targets, [2], "1 is listed, 3 and 5 are on the shown Space, 4 has no known Space")
    }

    func testFindsWindowsBeyondTheFirstThousandElementsAndStopsOnceAllAreFound() {
        var tried: [UInt64] = []
        let found = OtherSpaceWindowSearch.find([20, 30], limit: 100_000, isExpired: { false }) { number in
            tried.append(number)
            return switch number {
            case 7: ("listed", 10)
            case 4076: ("second", 30)
            case 425: ("first", 20)
            default: nil
            }
        }
        XCTAssertEqual(found, ["first", "second"])
        XCTAssertEqual(tried.last, 4076)
    }

    func testStopsAtTheLimitOrWhenExpired() {
        var tried = 0
        let limited = OtherSpaceWindowSearch.find([20], limit: 50, isExpired: { false }) { _ -> (String, CGWindowID)? in
            tried += 1
            return nil
        }
        XCTAssertEqual(limited, [])
        XCTAssertEqual(tried, 50)
        tried = 0
        let expired = OtherSpaceWindowSearch.find([20], limit: 50,
                                                  isExpired: { tried >= 3 }) { _ -> (String, CGWindowID)? in
            tried += 1
            return nil
        }
        XCTAssertEqual(expired, [])
        XCTAssertEqual(tried, 3)
        XCTAssertEqual(OtherSpaceWindowSearch.find([], limit: 50, isExpired: { false }) { _ in ("x", 1) }, [])
    }
}
