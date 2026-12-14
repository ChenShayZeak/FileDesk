import Foundation

enum SearchScope {
    case current, global
}

extension FileSystem {
    @MainActor
    static func searchMac(term: String, tag: String?, showHidden: Bool, sort: FileSort,
                          onBatch: @MainActor ([FileItem]) -> Void) async throws -> [FileItem] {
        var filters: [NSPredicate] = []
        if !term.isEmpty {
            filters.append(NSPredicate(format: "%K CONTAINS[cd] %@ OR kMDItemUserTags CONTAINS[cd] %@",
                                       NSMetadataItemFSNameKey, term, term))
        }
        if let tag {
            filters.append(NSPredicate(format: "kMDItemUserTags ==[c] %@", tag))
        }
        guard !filters.isEmpty else { return [] }

        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        // Spotlight rejects compound predicates with a single clause.
        query.predicate = filters.count == 1 ? filters[0] : NSCompoundPredicate(andPredicateWithSubpredicates: filters)
        let finished = NotificationCenter.default.notifications(named: .NSMetadataQueryDidFinishGathering)
        guard query.start() else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "无法启动 Spotlight，请检查系统搜索设置。")
            ])
        }
        defer { query.stop() }
        for await event in finished where event.object as? NSMetadataQuery === query { break }
        try Task.checkCancellation()
        query.disableUpdates()

        var matches: [FileItem] = []
        let count = query.resultCount
        for start in stride(from: 0, to: count, by: 128) {
            try Task.checkCancellation()
            let paths = (start..<min(start + 128, count)).compactMap { index in
                let result = query.result(at: index) as? NSMetadataItem
                return result?.value(forAttribute: NSMetadataItemPathKey) as? String
            }
            let batch = try await matchingItems(paths, term: term, tag: tag, showHidden: showHidden)
            matches.append(contentsOf: batch)
            onBatch(batch)
        }
        return await sortedResults(matches, sort: sort)
    }

    private static func matchingItems(_ paths: [String], term: String, tag: String?,
                                      showHidden: Bool) async throws -> [FileItem] {
        try paths.compactMap { path in
            try Task.checkCancellation()
            if !showHidden && path.contains("/.") { return nil }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else { return nil }
            let item = item(at: URL(fileURLWithPath: path, isDirectory: directory.boolValue))
            guard showHidden || !item.isHidden,
                  FileItem.matches(name: item.name, tags: item.tags, term: term, tag: tag) else { return nil }
            return item
        }
    }

    private static func sortedResults(_ items: [FileItem], sort: FileSort) async -> [FileItem] {
        items.sorted(using: sort)
    }
}
