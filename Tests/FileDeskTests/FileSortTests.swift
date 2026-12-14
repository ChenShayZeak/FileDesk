import XCTest
@testable import FileDesk

final class FileSortTests: XCTestCase {
    func testColumnDirectionsKeepFoldersFirstAndUseFileValues() {
        func item(_ name: String, size: Int, time: TimeInterval, folder: Bool = false) -> FileItem {
            FileItem(url: URL(fileURLWithPath: "/").appendingPathComponent(name), name: name,
                     kind: "", isFolder: folder, isHidden: false, isRegularFile: !folder,
                     tags: [], size: size, modified: Date(timeIntervalSince1970: time), fileExtension: "")
        }
        let files = [item("z", size: 0, time: 0, folder: true), item("file10", size: 1, time: 2),
                     item("file2", size: 3, time: 1), item("file3", size: 2, time: 3)]
        let cases: [(FileSort.Field, [String])] = [
            (.name, ["file2", "file3", "file10"]),
            (.modified, ["file2", "file10", "file3"]),
            (.size, ["file10", "file3", "file2"])
        ]
        for (field, ascending) in cases {
            XCTAssertEqual(files.sorted(using: FileSort(field, order: .forward)).map(\.name), ["z"] + ascending)
            XCTAssertEqual(files.sorted(using: FileSort(field, order: .reverse)).map(\.name), ["z"] + ascending.reversed())
        }
    }
}
