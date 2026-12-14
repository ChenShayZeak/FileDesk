import Foundation

enum SearchScope {
    case current, global
}

extension FileSystem {
    static func searchMac(term: String, tag: String?, showHidden: Bool, sort: FileSort,
                          previewIn directory: URL? = nil, onBatch: @MainActor ([FileItem]) -> Void) async throws -> [FileItem] {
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
        if let directory { query.searchScopes = [directory] }
        else { query.searchScopes = [NSMetadataQueryLocalComputerScope] }
        // Spotlight rejects compound predicates with a single clause.
        query.predicate = filters.count == 1 ? filters[0] : NSCompoundPredicate(andPredicateWithSubpredicates: filters)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        query.operationQueue = queue
        query.notificationBatchingInterval = 0.2
        let center = NotificationCenter.default
        let (progress, signals) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let gathering = center.addObserver(forName: .NSMetadataQueryGatheringProgress, object: query, queue: nil) { _ in
            signals.yield()
        }
        let finished = center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: nil) { _ in
            signals.finish()
        }
        defer {
            center.removeObserver(gathering)
            center.removeObserver(finished)
            query.stop()
        }
        try await startQuery(query)
        // Spotlight can spend seconds gathering a broad query. Preview an early batch
        // without assuming the final index order will match the gathering order.
        var previewed = false
        for await _ in progress {
            try Task.checkCancellation()
            guard !previewed else { continue }
            query.disableUpdates()
            let paths = resultPaths(query, start: 0, limit: 128)
            query.enableUpdates()
            let preview = try matchingItems(paths, term: term, tag: tag, showHidden: showHidden, in: directory)
            if directory != nil { return preview }
            if !preview.isEmpty {
                await onBatch(preview)
                previewed = true
            }
        }
        try Task.checkCancellation()
        query.disableUpdates()
        var matches: [FileItem] = []
        var nextUpdate = ContinuousClock.now
        for start in stride(from: 0, to: query.resultCount, by: 128) {
            try Task.checkCancellation()
            let paths = resultPaths(query, start: start, limit: 128)
            let batch = try matchingItems(paths, term: term, tag: tag, showHidden: showHidden, in: directory)
            if directory != nil { return batch }
            matches.append(contentsOf: batch)
            if ContinuousClock.now >= nextUpdate {
                await onBatch(matches)
                nextUpdate = .now + .milliseconds(200)
            }
        }
        return try sortedMatches(matches, sort: sort)
    }

    // NSMetadataQuery requires start() on the main thread or its operation queue.
    @MainActor
    private static func startQuery(_ query: NSMetadataQuery) throws {
        guard query.start() else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "无法启动 Spotlight，请检查系统搜索设置。")
            ])
        }
    }

    private static func resultPaths(_ query: NSMetadataQuery, start: Int, limit: Int) -> [String] {
        (start..<min(start + limit, query.resultCount)).compactMap { index in
            let result = query.result(at: index) as? NSMetadataItem
            return result?.value(forAttribute: NSMetadataItemPathKey) as? String
        }
    }

    private static func matchingItems(_ paths: [String], term: String, tag: String?,
                                      showHidden: Bool, in root: URL?) throws -> [FileItem] {
        try paths.compactMap { path in
            try Task.checkCancellation()
            if root == nil && !showHidden && path.contains("/.") { return nil }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else { return nil }
            let item = item(at: URL(fileURLWithPath: path, isDirectory: directory.boolValue))
            if let root, !isSearchDescendant(item.url, of: root, showHidden: showHidden) { return nil }
            guard showHidden || !item.isHidden,
                  FileItem.matches(name: item.name, tags: item.tags, term: term, tag: tag) else { return nil }
            return item
        }
    }

    static func isSearchDescendant(_ url: URL, of root: URL, showHidden: Bool) -> Bool {
        var parent = url.deletingLastPathComponent()
        guard parent.pathComponents.starts(with: root.pathComponents) else { return false }
        while parent.path != root.path {
            guard let values = try? parent.resourceValues(forKeys: [.isHiddenKey, .isPackageKey, .isSymbolicLinkKey]),
                  values.isPackage != true, values.isSymbolicLink != true,
                  showHidden || values.isHidden != true else { return false }
            parent.deleteLastPathComponent()
        }
        return true
    }
}
