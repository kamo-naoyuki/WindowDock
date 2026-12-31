import XCTest

@testable import WindowDockCore

final class ReleaseNotesTests: XCTestCase {
    private func notes(_ version: String?, silent: Bool = false) -> ReleaseNotes {
        ReleaseNotes(version: version, isSilent: silent, items: [.en: ["Change"]])
    }

    private func unseen(_ notes: [ReleaseNotes], from lastSeen: String?, to current: String, isNewUser: Bool = false)
        -> [String?]
    {
        ReleaseNotes.unseen(in: notes, current: current, lastSeen: lastSeen, isNewUser: isNewUser).map(\.version)
    }

    func testParsesLanguagesAndSilentMark() throws {
        let parsed = try XCTUnwrap(ReleaseNotes(version: "1.0", text: "silent\n\n## ja\n- 変更\n## en\n- **A**\n- B\n"))
        XCTAssertTrue(parsed.isSilent)
        XCTAssertEqual(parsed.items(for: .ja), ["変更"])
        XCTAssertEqual(parsed.items(for: .en), ["**A**", "B"])
        XCTAssertEqual(parsed.items(for: .ko), ["**A**", "B"], "a missing language falls back to English")
        for text in ["", "- no language", "## fr\n- x", "## en\n- x\n## en\n- y", "## en\ntext"] {
            XCTAssertNil(ReleaseNotes(version: "1.0", text: text), text)
        }
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(ReleaseNotes.isVersion("0.2.9", before: "0.2.10"))
        XCTAssertFalse(ReleaseNotes.isVersion("0.2.10", before: "0.2.10"))
        let sorted = ReleaseNotes.sorted([notes("0.2.9"), notes(nil), notes("0.2.10")])
        XCTAssertEqual(sorted.map(\.version), [nil, "0.2.10", "0.2.9"])
    }

    func testUpdateShowsSkippedVersionsOnce() {
        let all = [notes("0.2.9"), notes("0.2.10"), notes("0.2.11"), notes("0.2.12"), notes(nil)]
        XCTAssertEqual(unseen(all, from: "0.2.9", to: "0.2.11"), ["0.2.11", "0.2.10"])
        XCTAssertEqual(unseen(all, from: "0.2.11", to: "0.2.11"), [])
        XCTAssertEqual(unseen(all, from: "0.2.12", to: "0.2.11"), [], "going back to an older version")
    }

    func testFirstLaunchWithThisFeature() {
        let all = [notes("0.2.9"), notes("0.2.10")]
        XCTAssertEqual(unseen(all, from: nil, to: "0.2.10"), ["0.2.10"])
        XCTAssertEqual(unseen(all, from: nil, to: "0.2.10", isNewUser: true), [])
    }

    func testSilentVersionsOpenOnlyAlongsideOthers() {
        XCTAssertEqual(unseen([notes("1.1", silent: true)], from: "1.0", to: "1.1"), [])
        XCTAssertEqual(unseen([notes("1.1"), notes("1.2", silent: true)], from: "1.0", to: "1.2"), ["1.2", "1.1"])
    }

    func testWrittenNotesHaveEveryLanguage() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("release-notes")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let name = file.lastPathComponent
            let parsed = try XCTUnwrap(
                ReleaseNotes(version: name, text: String(contentsOf: file, encoding: .utf8)), name
            )
            let count = parsed.items(for: .en).count
            XCTAssertGreaterThan(count, 0, name)
            for language in UILanguage.allCases {
                XCTAssertEqual(parsed.items[language]?.count, count, "\(name): \(language.rawValue)")
            }
        }
    }
}
