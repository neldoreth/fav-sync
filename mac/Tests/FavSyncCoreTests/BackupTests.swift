import XCTest
@testable import FavSyncCore

final class BackupTests: XCTestCase {
    let forest: Forest = ["toolbar": [Item(title: "A & <b>", url: "https://a?x=1&y=\"2\""),
                                      Item(title: "F", children: [Item(title: "B", url: "https://b")])]]

    func testRoundTripAndHTML() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try Backup.write([BackupSource(name: "Chrome - a/b", bookmarks: forest)], to: folder, label: "t")
        XCTAssertEqual(try Backup.read(file).sources[0].bookmarks["toolbar"], forest["toolbar"])
        let html = Backup.html(forest)
        XCTAssertTrue(html.contains("A &amp; &lt;b&gt;"))
        XCTAssertFalse(html.contains("<b>"))
    }

    func testCombineDoesNotDuplicate() {
        let once = Backup.combine(Tree(), forest)
        XCTAssertEqual(Backup.combine(once, forest), once)
        XCTAssertEqual(once.bookmarkCount, 2)
    }
}
