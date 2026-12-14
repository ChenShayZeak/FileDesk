import XCTest
@testable import FileDesk

final class FileSortTests: XCTestCase {
    @MainActor
    func testCreationSortStaysInDownloadsAcrossNavigationSearchAndRelaunch() throws {
        let domain = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let model = BrowserModel(preferences: preferences)
        let regular = FileSort(.size, order: .forward)
        let created = FileSort(.created, order: .reverse)
        model.sort = regular
        model.navigate(to: .downloadsDirectory)
        XCTAssertTrue(model.showsCreationDate)
        XCTAssertTrue(model.sortFields.contains(.created))
        model.sort = created
        XCTAssertEqual(model.sort, created)

        model.query = "test"
        XCTAssertFalse(model.showsCreationDate)
        XCTAssertFalse(model.sortFields.contains(.created))
        XCTAssertEqual(model.sort, regular)
        model.endSearch()
        XCTAssertEqual(model.sort, created)

        model.navigate(to: URL.downloadsDirectory.appendingPathComponent(domain))
        XCTAssertFalse(model.showsCreationDate)
        XCTAssertEqual(model.sort, regular)
        model.goBack()
        XCTAssertEqual(model.sort, created)
        model.goBack()
        XCTAssertFalse(model.showsCreationDate)
        XCTAssertFalse(model.sortFields.contains(.created))
        model.sort = created
        XCTAssertEqual(model.sort, regular)

        let relaunched = BrowserModel(preferences: preferences)
        XCTAssertFalse(relaunched.showsCreationDate)
        XCTAssertEqual(relaunched.sort, regular)
        relaunched.navigate(to: .downloadsDirectory)
        XCTAssertEqual(relaunched.sort, created)
    }

    @MainActor
    func testPreviouslyGlobalCreationSortOnlyAppliesToDownloads() throws {
        let domain = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        preferences.set("创建时间", forKey: "sort")
        preferences.set(false, forKey: "sortDescending")
        let model = BrowserModel(preferences: preferences)
        XCTAssertFalse(model.showsCreationDate)
        XCTAssertEqual(model.sort, .name)
        model.sort = FileSort(.modified)
        let relaunched = BrowserModel(preferences: preferences)
        relaunched.navigate(to: .downloadsDirectory)
        XCTAssertEqual(relaunched.sort, FileSort(.created, order: .forward))
    }

    func testFileItemReadsCreationAndModificationSeparately() throws {
        let manager = FileManager.default
        let file = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        defer { try? manager.removeItem(at: file) }
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let modified = created.addingTimeInterval(600)
        try manager.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: file.path)

        let item = FileSystem.item(at: file)
        XCTAssertEqual(item.created, created)
        XCTAssertEqual(item.modified, modified)
    }

    func testColumnDirectionsKeepFoldersFirstAndUseFileValues() {
        func item(_ name: String, size: Int, time: TimeInterval, folder: Bool = false) -> FileItem {
            FileItem(url: URL(fileURLWithPath: "/").appendingPathComponent(name), name: name,
                     kind: "", isFolder: folder, isHidden: false, isRegularFile: !folder,
                     tags: [], size: size, modified: Date(timeIntervalSince1970: time),
                     created: Date(timeIntervalSince1970: 10 - time), fileExtension: "")
        }
        let files = [item("z", size: 0, time: 0, folder: true), item("file10", size: 1, time: 2),
                     item("file2", size: 3, time: 1), item("file3", size: 2, time: 3)]
        let cases: [(FileSort.Field, [String])] = [
            (.name, ["file2", "file3", "file10"]),
            (.modified, ["file2", "file10", "file3"]),
            (.created, ["file3", "file10", "file2"]),
            (.size, ["file10", "file3", "file2"])
        ]
        for (field, ascending) in cases {
            XCTAssertEqual(files.sorted(using: FileSort(field, order: .forward)).map(\.name), ["z"] + ascending)
            XCTAssertEqual(files.sorted(using: FileSort(field, order: .reverse)).map(\.name), ["z"] + ascending.reversed())
        }
    }
}
