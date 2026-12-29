import XCTest
@testable import FavSyncCore

/// Solo con FAVSYNC_LOCAL=1: lee (sin escribir) los perfiles instalados en este Mac.
final class LocalProfilesTests: XCTestCase {
    func testDownloadsSignedFirefoxExtension() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FAVSYNC_LOCAL"] == "1")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await FirefoxExtension.download(to: folder)
        XCTAssertGreaterThan(try Data(contentsOf: file).count, 5000)
    }

    func testReadsInstalledProfiles() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FAVSYNC_LOCAL"] == "1")
        let found = Browsers.detect()
        for profile in found {
            XCTAssertNoThrow(try Browsers.read(profile.browser, path: profile.path), profile.name)
        }
        for kind in BrowserKind.allCases {
            let mine = found.filter { $0.browser == kind }
            print("LOCAL \(kind.displayName): \(mine.count) perfiles, \(mine.reduce(0) { $0 + ($1.count ?? 0) }) marcadores")
        }
    }
}
