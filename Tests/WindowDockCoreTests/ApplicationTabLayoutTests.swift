import XCTest
@testable import WindowDockCore

final class ApplicationTabLayoutTests: XCTestCase {
    func testChoicesKeepTheirWidthsAndWrapInReadingOrder() throws {
        let sizes = [CGSize(width: 120, height: 30), CGSize(width: 240, height: 60),
                     CGSize(width: 180, height: 30), CGSize(width: 120, height: 30)]
        let pages = ApplicationTabLayout.pages(sizes: sizes, limit: CGSize(width: 400, height: 300))
        let page = try XCTUnwrap(pages.first)
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(page.indices, 0 ..< 4)
        XCTAssertEqual(page.frames.map(\.size), sizes)
        XCTAssertEqual(page.frames[0].midY, page.frames[1].midY)
        XCTAssertGreaterThan(page.frames[2].minY, page.frames[1].maxY)
        XCTAssertEqual(page.frames[2].midY, page.frames[3].midY)
        XCTAssertEqual(page.size, CGSize(width: 380, height: 110))
        XCTAssertEqual((page.frames[0].minX + page.frames[1].maxX) / 2, page.size.width / 2)
        XCTAssertEqual((page.frames[2].minX + page.frames[3].maxX) / 2, page.size.width / 2)
    }

    func testOverflowMovesWholeRowsToPagesWithoutClippingOrLosingChoices() {
        let sizes = (0 ..< 25).map { CGSize(width: 116, height: $0 == 5 ? 60 : 30) }
        let limit = CGSize(width: 400, height: 120)
        let pages = ApplicationTabLayout.pages(sizes: sizes, limit: limit)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.flatMap(\.indices), Array(sizes.indices))
        XCTAssertEqual(pages.flatMap(\.frames).map(\.size), sizes)
        for page in pages {
            XCTAssertLessThanOrEqual(page.size.height, limit.height)
            for (offset, frame) in page.frames.enumerated() {
                XCTAssertTrue(CGRect(origin: .zero, size: page.size).contains(frame))
                XCTAssertFalse(page.frames.prefix(offset).contains { $0.intersects(frame) })
            }
        }
        XCTAssertEqual(pages.last?.size, CGSize(width: 132, height: 46))
    }
}
