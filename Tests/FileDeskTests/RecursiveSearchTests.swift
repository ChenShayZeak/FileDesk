import XCTest
@testable import FileDesk

final class RecursiveSearchTests: XCTestCase {
    func testIndexedPreviewRespectsFolderBoundariesAndVisibility() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        for folder in ["child", ".hidden", "Test.app"] {
            try manager.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        func included(_ path: String, showHidden: Bool = false) -> Bool {
            FileSystem.isSearchDescendant(root.appendingPathComponent(path).standardizedFileURL,
                                          of: root.standardizedFileURL, showHidden: showHidden)
        }
        XCTAssertTrue(included("child/1234.txt"))
        XCTAssertFalse(included("../1234.txt"))
        XCTAssertFalse(included(".hidden/1234.txt"))
        XCTAssertTrue(included(".hidden/1234.txt", showHidden: true))
        XCTAssertFalse(included("Test.app/1234.txt", showHidden: true))
    }

    @MainActor
    func testBroadSearchLoadsMoreOnScrollAndResetsForNewInput() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        for index in 0..<1050 {
            try Data().write(to: nested.appendingPathComponent("1-file-\(index).txt"))
        }
        let model = BrowserModel()
        model.navigate(to: root)
        func waitForResults() async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while model.isLoading && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.readError)
        }
        model.query = "1"
        try await waitForResults()
        XCTAssertEqual(model.items.count, 1050)
        XCTAssertEqual(model.displayedItems.count, 500)
        model.showMoreResultsIfNeeded(after: try XCTUnwrap(model.displayedItems.last))
        XCTAssertEqual(model.displayedItems.count, 1000)
        model.showMoreResultsIfNeeded(after: try XCTUnwrap(model.displayedItems.last))
        XCTAssertEqual(model.displayedItems.map(\.id), model.items.map(\.id))

        model.query = "1-file"
        model.query = "1-file-1049"
        try await waitForResults()
        XCTAssertEqual(model.displayedItems.map(\.name), ["1-file-1049.txt"])
        model.query = "1"
        try await waitForResults()
        XCTAssertEqual(model.displayedItems.count, 500)
    }

    @MainActor
    func testSearchScopeAndFiltersResetTogether() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Report.txt")
        try Data().write(to: file)
        let model = BrowserModel()
        model.navigate(to: directory)
        model.query = "Report"
        model.tagFilter = "Work"
        model.searchScope = .global
        XCTAssertEqual(model.query, "Report")
        XCTAssertEqual(model.tagFilter, "Work")
        XCTAssertEqual(model.searchLocation(of: FileSystem.item(at: file)), file.deletingLastPathComponent().path)

        model.endSearch()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isLoading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.isSearching)
        XCTAssertEqual(model.searchScope, .current)
        XCTAssertEqual(model.items.map(\.name), ["Report.txt"])
    }

    @MainActor
    func testSpotlightAcceptsSingleAndCombinedSearchConditions() async throws {
        let unique = UUID().uuidString
        for (term, tag) in [(unique, nil as String?), ("", unique), (unique, unique)] {
            let results = try await FileSystem.searchMac(term: term, tag: tag, showHidden: false, sort: .name) { _ in }
            XCTAssertTrue(results.isEmpty)
        }
    }

    @MainActor
    func testReusableTagsAreSharedAndPersisted() throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let library = BrowserLibrary(preferences: preferences)
        let first = BrowserModel(library: library)
        let second = BrowserModel(library: library)
        first.rememberTag(" Work ")
        second.rememberTag("work")
        second.rememberTag(" ")
        XCTAssertEqual(second.availableTags, ["Work"])
        XCTAssertEqual(BrowserModel(preferences: preferences).availableTags, ["Work"])
    }

    @MainActor
    func testSearchFindsDistinctPathsAndRespectsVisibilityAndNavigation() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).standardizedFileURL
        defer { try? manager.removeItem(at: directory) }
        let paths = ["Report.txt", "A/Report.txt", "B/Deep/Report.txt", ".hidden/Report.txt", "Test.app/Report.txt"]
        for path in paths {
            let url = directory.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        try manager.createSymbolicLink(at: directory.appendingPathComponent("A/back"), withDestinationURL: directory)
        let taggedFolder = directory.appendingPathComponent("B/Deep", isDirectory: true)
        let tagged = await FileSystem().perform(.setTags(item: taggedFolder, tags: ["归档"]))
        XCTAssertEqual(tagged.completed, 1)

        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(false, forKey: "showHidden")
        let model = BrowserModel(preferences: preferences)
        func waitForResults() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while model.isLoading && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.readError)
        }

        model.navigate(to: directory)
        model.query = "missing"
        model.query = "report"
        try await waitForResults()
        XCTAssertEqual(model.items.map(\.url.path), paths.prefix(3).map { directory.appendingPathComponent($0).path }.sorted())
        XCTAssertEqual(Set(model.items.map(model.searchLocation)), [String(localized: "当前文件夹"), "A", "B/Deep"])

        let selected = directory.appendingPathComponent("A/Report.txt")
        model.selectItem(selected, modifiers: [])
        let visibleResults = model.items.map(\.url)
        model.showHidden = true
        XCTAssertEqual(model.items.map(\.url), visibleResults)
        try await waitForResults()
        XCTAssertEqual(model.selection, [selected])
        XCTAssertEqual(Set(model.items.map(\.url.path)), Set(paths.prefix(4).map { directory.appendingPathComponent($0).path }))
        model.showHidden = false
        try await waitForResults()
        XCTAssertEqual(model.items.map(\.url), visibleResults)
        XCTAssertEqual(model.selection, [selected])
        model.showHidden = true
        model.query = "归档"
        try await waitForResults()
        XCTAssertEqual(model.items.map(\.url), [taggedFolder])

        let report = directory.appendingPathComponent("A/Report.txt")
        let five = ["归档", "二", "三", "四", "五"]
        for url in [report, taggedFolder] {
            let allowed = await FileSystem().perform(.setTags(item: url, tags: five))
            XCTAssertEqual(allowed.completed, 1)
            let rejected = await FileSystem().perform(.setTags(item: url, tags: five + ["六"]))
            XCTAssertEqual(rejected.completed, 0)
            XCTAssertEqual(Set(FileSystem.item(at: URL(fileURLWithPath: url.path)).tags), Set(five))
        }
        let similar = await FileSystem().perform(.setTags(item: directory.appendingPathComponent("Report.txt"), tags: ["归档中"]))
        XCTAssertEqual(similar.completed, 1)
        model.query = ""
        model.tagFilter = "归档"
        try await waitForResults()
        XCTAssertEqual(Set(model.items.map(\.url)), [report, taggedFolder])
        model.query = "Report"
        try await waitForResults()
        XCTAssertEqual(model.items.map(\.url), [report])
        model.tagFilter = "Report"
        try await waitForResults()
        XCTAssertTrue(model.items.isEmpty)
        model.tagFilter = nil
        model.query = "Report"
        model.query = ""
        try await waitForResults()
        XCTAssertEqual(Set(model.items.map(\.name)), ["Report.txt", "A", "B", ".hidden", "Test.app"])
        model.query = "Report"
        model.navigate(to: taggedFolder)
        try await waitForResults()
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.items.map(\.url.path), [taggedFolder.appendingPathComponent("Report.txt").path])
    }
}
