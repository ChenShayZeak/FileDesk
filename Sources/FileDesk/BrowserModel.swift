import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct Favorite: Identifiable {
    let url: URL
    let title: String
    let symbol: String

    var id: URL { url }
}

struct FileNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var encryptedCopy: EncryptedCopy? = nil
    var archiveNeedingSevenZip: URL? = nil
}

@MainActor
@Observable
final class BrowserLibrary {
    let windows = NSHashTable<BrowserModel>.weakObjects()
    let preferences: UserDefaults
    let fileSystem = FileSystem()
    let encryptedFiles = EncryptedFileSessions()
    private(set) var checkingAtLaunch = false
    private var pendingUpdate: AppRelease?

    var canCheckForUpdate: Bool {
        !checkingAtLaunch && !windows.allObjects.contains { $0.isWorking || $0.session != nil }
    }

    var updateReady: Bool { pendingUpdate != nil && canCheckForUpdate }

    func checkForUpdateAtLaunch(app: URL = Bundle.main.bundleURL, updater: AppUpdater = AppUpdater()) async {
        checkingAtLaunch = true
        defer { checkingAtLaunch = false }
        guard let current = try? AppUpdater.installedApp(launchedFrom: app).version,
              let release = try? await updater.latest(),
              release.version.compare(current, options: .numeric) == .orderedDescending else { return }
        pendingUpdate = release
    }

    func takePendingUpdate() -> AppRelease? {
        guard updateReady else { return nil }
        defer { pendingUpdate = nil }
        return pendingUpdate
    }

    var savedTags: [String] {
        didSet { preferences.set(savedTags, forKey: "savedTags") }
    }
    var recentFiles: [RecentFile] {
        didSet { RecentFile.save(recentFiles, to: preferences) }
    }
    var recentPaths: [String] {
        didSet { preferences.set(recentPaths, forKey: "recentPaths") }
    }
    var customFavorites: [Favorite] {
        didSet { preferences.set(customFavorites.map { $0.url.path }, forKey: "favorites") }
    }

    init(preferences: UserDefaults) {
        self.preferences = preferences
        savedTags = preferences.stringArray(forKey: "savedTags") ?? []
        recentFiles = RecentFile.load(from: preferences)
        recentPaths = preferences.stringArray(forKey: "recentPaths") ?? []
        customFavorites = (preferences.stringArray(forKey: "favorites") ?? []).map {
            let url = URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
            return Favorite(url: url, title: FileManager.default.displayName(atPath: $0), symbol: "bookmark")
        }
    }
}

@MainActor
@Observable
final class BrowserModel {
    private let library: BrowserLibrary
    private var preferences: UserDefaults { library.preferences }
    private var fileSystem: FileSystem { library.fileSystem }
    private var encryptedFiles: EncryptedFileSessions { library.encryptedFiles }
    private let home: URL
    private var history: [URL] = []
    private var historyIndex = 0
    private var load: Task<Void, Never>?
    private var indexedPreview: Task<Void, Never>?
    private(set) var scannedCount = 0
    private var allItems: [FileItem] = []

    private(set) var directory: URL
    var recentPaths: [String] { library.recentPaths }
    private var recentFiles: [RecentFile] {
        get { library.recentFiles }
        set { library.recentFiles = newValue }
    }
    var recentFilePaths: [String] { recentFiles.map(\.path) }
    private(set) var items: [FileItem] = []
    private static let searchPageSize = 500
    private var searchLimit = BrowserModel.searchPageSize

    var displayedItems: ArraySlice<FileItem> {
        isSearching ? items.prefix(searchLimit) : items[...]
    }

    func showMoreResultsIfNeeded(after item: FileItem) {
        guard isSearching, items.count >= searchLimit - 30,
              displayedItems.suffix(30).contains(where: { $0.id == item.id }) else { return }
        searchLimit += Self.searchPageSize
    }

    var customFavorites: [Favorite] { library.customFavorites }
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var updateStage: UpdateStage?
    private(set) var workingMessage = String(localized: "正在处理文件…")
    private(set) var readError: String?
    private(set) var status: String?
    var fileToScrollTo: URL?
    var copiedPathsID: UUID?
    private var selectionAnchor: URL?
    var selection: Set<URL> = [] {
        didSet {
            let selected = selection.isEmpty ? [] : items.filter { selection.contains($0.id) }
            selectedItems = selected.count == 1 ? [selected[0].checkingEncryption()] : selected
            if selectionAnchor.map(selection.contains) != true { selectionAnchor = selected.first?.id }
        }
    }

    func fileURLsForDrag(startingAt url: URL) -> [URL] {
        selection.contains(url) ? selectedItems.map(\.url) : [url]
    }

    func selectItem(_ id: URL, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift), let start = items.firstIndex(where: { $0.id == selectionAnchor }),
           let end = items.firstIndex(where: { $0.id == id }) {
            let range = items[min(start, end)...max(start, end)].map(\.id)
            selection = modifiers.contains(.command) ? selection.union(range) : Set(range)
        } else if modifiers.contains(.command) && selection.contains(id) {
            selection.remove(id)
        } else {
            selection = modifiers.contains(.command) ? selection.union([id]) : [id]
            selectionAnchor = id
        }
    }

    func extendGridSelection(rows: Int, columns: Int) -> URL? {
        guard let anchor = selectionAnchor, let first = selectedItems.first, let last = selectedItems.last else { return nil }
        let edge = first.id == anchor ? last.id : first.id
        guard let index = items.firstIndex(where: { $0.id == edge }) else { return nil }
        let row = index / columns + rows
        guard row >= 0, row * columns < items.count else { return nil }
        let target = items[min(row * columns + index % columns, items.count - 1)].id
        selectItem(target, modifiers: .shift)
        return target
    }

    var preview: URL?
    var notice: FileNotice?
    private(set) var session: EncryptedFileSession?
    private(set) var sessionError: String?
    private(set) var isEditingExternally = false
    var sessionDraft: String?
    var searchScope: SearchScope = .current {
        didSet {
            guard searchScope != oldValue, isSearching else { return }
            updateSearch()
        }
    }
    var tagFilter: String? {
        didSet {
            if tagFilter != oldValue { updateSearch() }
        }
    }
    private var listedTags: Set<String> = []
    var availableTags: [String] {
        var seen: Set<String> = []
        return (library.savedTags + listedTags.sorted() + [tagFilter].compactMap { $0 })
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func rememberTag(_ tag: String) {
        let name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !library.savedTags.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        library.savedTags.append(name)
    }

    var query = "" {
        didSet {
            guard searchTerm != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            updateSearch()
        }
    }
    var isSearching: Bool { tagFilter != nil || !searchTerm.isEmpty }

    func endSearch() {
        tagFilter = nil
        query = ""
        searchScope = .current
    }

    private func updateSearch() {
        searchLimit = Self.searchPageSize
        replaceItems(isSearching ? [] : allItems)
        refresh()
    }

    var showHidden: Bool {
        didSet {
            guard showHidden != oldValue else { return }
            preferences.set(showHidden, forKey: "showHidden")
            if !showHidden { allItems.removeAll(where: \.isHidden) }
            refresh(animateVisibility: true)
        }
    }
    var showsCreationDate: Bool {
        !isSearching && directory.path == URL.downloadsDirectory.path
    }

    var sortFields: [FileSort.Field] {
        FileSort.Field.allCases.filter { $0 != .created || showsCreationDate }
    }

    private var regularSort: FileSort
    private var downloadsSort: FileSort?
    var sort: FileSort {
        get { showsCreationDate ? downloadsSort ?? regularSort : regularSort }
        set {
            guard newValue != sort, sortFields.contains(newValue.field) else { return }
            let key = showsCreationDate ? "downloadsSort" : "sort"
            if showsCreationDate { downloadsSort = newValue }
            else { regularSort = newValue }
            preferences.set(newValue.field.rawValue, forKey: key)
            preferences.set(newValue.order == .reverse, forKey: key + "Descending")
            refresh()
        }
    }

    convenience init(preferences: UserDefaults = .standard) {
        self.init(library: BrowserLibrary(preferences: preferences))
    }

    init(library: BrowserLibrary) {
        self.library = library
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        self.home = home
        directory = home
        history = [home]
        showHidden = library.preferences.object(forKey: "showHidden") as? Bool ?? true
        func savedSort(_ key: String) -> FileSort? {
            guard let value = library.preferences.string(forKey: key),
                  let field = FileSort.Field(rawValue: value) else { return nil }
            let descending = library.preferences.object(forKey: key + "Descending") as? Bool
            return FileSort(field, order: descending.map { $0 ? .reverse : .forward })
        }
        let saved = savedSort("sort") ?? .name
        regularSort = saved.field == .created ? .name : saved
        downloadsSort = savedSort("downloadsSort")
        if saved.field == .created, downloadsSort == nil {
            downloadsSort = saved
            library.preferences.set(saved.field.rawValue, forKey: "downloadsSort")
            library.preferences.set(saved.order == .reverse, forKey: "downloadsSortDescending")
        }
        library.windows.add(self)
    }

    var standardFavorites: [Favorite] {
        [
            Favorite(url: home, title: String(localized: "个人目录"), symbol: "house"),
            Favorite(url: home.appendingPathComponent("Desktop", isDirectory: true), title: String(localized: "桌面"), symbol: "desktopcomputer"),
            Favorite(url: home.appendingPathComponent("Documents", isDirectory: true), title: String(localized: "文稿"), symbol: "doc"),
            Favorite(url: home.appendingPathComponent("Downloads", isDirectory: true), title: String(localized: "下载"), symbol: "arrow.down.to.line"),
            Favorite(url: URL(fileURLWithPath: "/Applications", isDirectory: true), title: String(localized: "应用程序"), symbol: "square.grid.2x2")
        ]
    }

    var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func searchLocation(of item: FileItem) -> String {
        let folder = item.url.deletingLastPathComponent()
        if searchScope == .global { return folder.path }
        let parent = folder.pathComponents.dropFirst(directory.pathComponents.count)
        return parent.isEmpty ? String(localized: "当前文件夹") : parent.joined(separator: "/")
    }

    var directoryTitle: String { title(for: directory) }
    private(set) var selectedItems: [FileItem] = []
    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex + 1 < history.count }
    var canGoUp: Bool { directory.path != "/" }
    var isFavorite: Bool { customFavorites.contains { $0.url.path == directory.path } }
    var canFavorite: Bool { !standardFavorites.contains { $0.url.path == directory.path } }

    var breadcrumbs: [URL] {
        var result = [directory]
        var parent = directory
        while !parent.path.isEmpty, parent.path != "/", parent.path != home.path {
            let location = parent.deletingLastPathComponent()
            guard location.path != parent.path, !location.path.isEmpty else { break }
            result.append(location)
            parent = location
        }
        return result.reversed()
    }

    func title(for url: URL) -> String {
        if let favorite = standardFavorites.first(where: { $0.url.path == url.path }) { return favorite.title }
        return url.path == "/" ? String(localized: "磁盘根目录") : url.lastPathComponent
    }

    func navigate(to url: URL) {
        let destination = URL(fileURLWithPath: url.path, isDirectory: true).standardizedFileURL
        guard destination.path != directory.path else { return }
        history = Array(history.prefix(historyIndex + 1)) + [destination]
        historyIndex = history.count - 1
        enter(destination)
    }

    func goToFolder(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let url: URL
        if path.hasPrefix("file://") {
            guard let local = URL(string: path), ["", "localhost"].contains(local.host ?? "") else { return false }
            url = local
        } else {
            url = FileSystem.folderURL(path, relativeTo: directory)
        }
        guard showFileLocation(url) else { return false }
        let visited = directory.path
        if recentPaths.first != visited {
            library.recentPaths = [visited] + recentPaths.filter { $0 != visited }
        }
        return true
    }

    private func showFileLocation(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        let target = URL(fileURLWithPath: url.path, isDirectory: isDirectory.boolValue).standardizedFileURL
        let values = try? target.resourceValues(forKeys: [.isPackageKey, .nameKey])
        if isDirectory.boolValue && values?.isPackage != true {
            navigate(to: target)
        } else {
            let parent = target.deletingLastPathComponent()
            let file = parent.appendingPathComponent(values?.name ?? target.lastPathComponent, isDirectory: isDirectory.boolValue)
            navigate(to: parent)
            endSearch()
            refresh(animateVisibility: false, selecting: file)
        }
        return true
    }

    func removeRecentPath(_ path: String) {
        library.recentPaths.removeAll { $0 == path }
    }

    func openExternalURL(_ url: URL, asFileViewer: Bool = false, decrypt: (FileItem) -> Void) {
        if url.isFileURL, ["", "localhost"].contains(url.host ?? "") {
            let item = FileSystem.item(at: url).checkingEncryption()
            if item.isFolder {
                navigate(to: item.url)
                return
            }
            if item.isEncrypted {
                navigate(to: item.url.deletingLastPathComponent())
                decrypt(item)
                return
            }
            if asFileViewer, showFileLocation(url) { return }
        }
        notice = FileNotice(title: String(localized: "无法打开项目"), message: String(localized: "请选择普通文件夹或 .filedesk 加密文件。"))
    }

    var updateReady: Bool { library.updateReady }

    func checkForUpdate(automatically: Bool = false) async {
        guard library.canCheckForUpdate else { return }
        // Restored windows can all observe the same release. Only the first may present it.
        let pending = library.takePendingUpdate()
        guard !automatically || pending != nil else { return }
        isWorking = true
        if pending == nil { updateStage = .checking }
        defer {
            isWorking = false
            updateStage = nil
        }
        let updater = AppUpdater()
        let alert = NSAlert()
        do {
            let (app, current) = try AppUpdater.installedApp(launchedFrom: Bundle.main.bundleURL)
            let latest: AppRelease?
            if let pending { latest = pending }
            else { latest = try await updater.latest() }
            if let release = latest {
                if release.version.compare(current, options: .numeric) == .orderedDescending {
                    let confirm = NSAlert()
                    confirm.messageText = String(localized: "发现新版本 \(release.version)")
                    confirm.informativeText = String(localized: "当前版本为 \(current)。下载并编译新版本？安装完成后文件桌会自动重启。")
                    confirm.addButton(withTitle: String(localized: "安装更新"))
                    confirm.addButton(withTitle: String(localized: "取消")).keyEquivalent = "\u{1b}"
                    guard confirm.runModal() == .alertFirstButtonReturn else { return }
                    guard try await updater.install(release, at: app, report: { self.updateStage = $0 }) else { return }
                    updateStage = .restarting
                    do {
                        try AppUpdater.relaunchAfterExit(app)
                        // The quit delegate refuses termination while a file operation is active.
                        isWorking = false
                        NSApp.terminate(nil)
                        return
                    } catch {
                        alert.messageText = String(localized: "已安装 \(release.version)")
                        alert.informativeText = String(localized: "未能自动重启。请退出并重新打开文件桌。\n\(error.localizedDescription)")
                    }
                } else {
                    guard !automatically else { return }
                    alert.messageText = String(localized: "已是最新版本")
                    alert.informativeText = String(localized: "已安装版本为 \(current)。")
                }
            } else {
                alert.messageText = String(localized: "暂无可更新的版本")
                alert.informativeText = String(localized: "GitHub 仓库尚未发布正式版本标签。当前版本为 \(current)。")
            }
        } catch {
            alert.messageText = String(localized: "更新失败")
            alert.informativeText = error.localizedDescription
        }
        updateStage = nil
        isWorking = false
        alert.addButton(withTitle: String(localized: "好"))
        alert.runModal()
    }

    func goBack() {
        guard canGoBack else { return }
        historyIndex -= 1
        enter(history[historyIndex])
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        enter(history[historyIndex])
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: directory.deletingLastPathComponent())
    }

    func chooseDirectory(for items: [FileItem]? = nil) {
        if items != nil, isWorking { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = items != nil
        panel.directoryURL = directory
        panel.prompt = items == nil ? String(localized: "打开") : String(localized: "移到这里")
        panel.message = items == nil ? String(localized: "选择要浏览的文件夹") : String(localized: "选择目标文件夹")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        if let items {
            perform(.move(sources: items.map(\.url), destination: destination))
        } else {
            navigate(to: destination)
        }
    }

    func refresh() { refresh(animateVisibility: false) }

    // The recursive scan remains authoritative for unindexed files.
    private func previewSlowSearch() {
        guard items.isEmpty, indexedPreview == nil else { return }
        indexedPreview = Task { [weak self, directory, searchTerm, tagFilter, showHidden, sort] in
            let hits = try? await FileSystem.searchMac(
                term: searchTerm, tag: tagFilter, showHidden: showHidden, sort: sort,
                previewIn: directory, onBatch: { _ in }
            )
            guard !Task.isCancelled, let self, self.items.isEmpty, let hits else { return }
            self.replaceItems(hits)
        }
    }

    private func refresh(animateVisibility: Bool, selecting file: URL? = nil) {
        fileToScrollTo = nil
        load?.cancel()
        indexedPreview?.cancel()
        indexedPreview = nil
        scannedCount = 0
        isLoading = true
        readError = nil
        let directory = self.directory
        let showHidden = self.showHidden
        let sort = self.sort
        let term = searchTerm
        let tag = tagFilter
        let scope = searchScope
        let browsing = !isSearching
        load = Task { [weak self, fileSystem] in
            defer {
                if !Task.isCancelled {
                    self?.indexedPreview?.cancel()
                    self?.indexedPreview = nil
                }
            }
            do {
                let snapshot: [FileItem]
                if browsing {
                    if let file, !showHidden {
                        let contents = try await fileSystem.read(directory, showHidden: true, sort: sort)
                        snapshot = contents.filter { !$0.isHidden || $0.url == file }
                    } else {
                        snapshot = try await fileSystem.read(directory, showHidden: showHidden, sort: sort)
                    }
                    guard !Task.isCancelled else { return }
                    self?.allItems = snapshot
                } else {
                    try await Task.sleep(for: .milliseconds(180))
                    // A refresh keeps the current rows until the replacement is ready.
                    let preview = self?.items.isEmpty == true && !animateVisibility
                    let publish: @MainActor ([FileItem]) -> Void = { [weak self] matches in
                        guard preview, !Task.isCancelled, let self else { return }
                        let limit = min(matches.count, self.searchLimit)
                        guard limit > self.items.count else { return }
                        self.replaceItems(Array(matches.prefix(limit)))
                    }
                    switch scope {
                    case .current:
                        snapshot = try await FileSystem.search(
                            directory, term: term, tag: tag, showHidden: showHidden, sort: sort,
                            onScan: { [weak self] scanned in
                                guard !Task.isCancelled, let self else { return }
                                self.scannedCount = scanned
                                if preview { self.previewSlowSearch() }
                            }, onBatch: publish
                        )
                    case .global:
                        snapshot = try await FileSystem.searchMac(term: term, tag: tag, showHidden: showHidden,
                                                                  sort: sort, onBatch: publish)
                    }
                }
                try Task.checkCancellation()
                let tags = try await FileSystem.tags(in: snapshot)
                guard !Task.isCancelled, let self else { return }
                if browsing { self.listedTags = tags } else { self.listedTags.formUnion(tags) }
                let animate = animateVisibility && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(animate ? .easeInOut(duration: 0.24) : nil) {
                    self.replaceItems(snapshot)
                }
                if let file, let item = snapshot.first(where: { $0.url == file }) {
                    selectItem(item.id, modifiers: [])
                    fileToScrollTo = item.id
                }
                isLoading = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                if browsing { allItems = [] }
                replaceItems([])
                readError = error.localizedDescription
                isLoading = false
            }
        }
    }

    func toggleFavorite() {
        guard canFavorite else { return }
        if let index = customFavorites.firstIndex(where: { $0.url.path == directory.path }) {
            library.customFavorites.remove(at: index)
        } else {
            library.customFavorites.append(Favorite(url: directory, title: directoryTitle, symbol: "bookmark"))
        }
    }

    func open(_ item: FileItem, with openFile: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        if item.isFolder {
            navigate(to: item.url)
        } else if openFile(item.url) {
            recordOpenedFile(item.url)
        } else {
            notice = FileNotice(title: String(localized: "无法打开项目"), message: item.name)
        }
    }

    private func recordOpenedFile(_ url: URL) {
        let entry = RecentFile(url)
        recentFiles = [entry] + recentFiles.filter { $0.path != entry.path }
    }

    func removeRecentFile(_ path: String) {
        recentFiles.removeAll { $0.path == path }
    }

    func refreshRecentFiles() async {
        let snapshot = recentFiles
        let updated = await RecentFile.refresh(snapshot)
        if recentFiles == snapshot, updated != snapshot { recentFiles = updated }
    }

    func refreshBrowser() {
        refresh()
        Task { await refreshRecentFiles() }
    }

    private func renamedRecentFiles(from source: URL, to target: URL) {
        let oldPath = source.standardizedFileURL.path
        let mapped = recentFiles.map { entry in
            guard entry.path == oldPath || entry.path.hasPrefix(oldPath + "/") else { return entry }
            let path = target.path + String(entry.path.dropFirst(oldPath.count))
            return RecentFile(URL(fileURLWithPath: path, isDirectory: false))
        }
        let updated = RecentFile.uniquePaths(mapped)
        if updated != recentFiles { recentFiles = updated }
    }

    func recentFile(at path: String) -> FileItem? {
        guard let index = recentFiles.firstIndex(where: { $0.path == path }) else { return nil }
        guard let resolved = recentFiles[index].resolved() else {
            removeRecentFile(path)
            notice = FileNotice(title: String(localized: "无法打开项目"), message: path)
            return nil
        }
        if recentFiles[index] != resolved {
            var updated = recentFiles
            updated[index] = resolved
            recentFiles = RecentFile.uniquePaths(updated)
        }
        let path = resolved.path
        let item = FileSystem.item(at: URL(fileURLWithPath: path, isDirectory: false))
        guard !item.isFolder, FileManager.default.fileExists(atPath: path) else {
            notice = FileNotice(title: String(localized: "无法打开项目"), message: path)
            return nil
        }
        return item
    }

    func openInTerminal() async {
        let workspace = NSWorkspace.shared
        let title = String(localized: "无法打开终端")
        guard let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            notice = FileNotice(title: title, message: String(localized: "未找到系统终端应用。"))
            return
        }
        do {
            _ = try await workspace.open([directory], withApplicationAt: terminal, configuration: .init())
        } catch {
            notice = FileNotice(title: title, message: error.localizedDescription)
        }
    }

    func reveal(_ items: [FileItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    func copy(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.writeObjects(items.map { $0.url as NSURL }) {
            status = String(localized: "已复制 \(items.count) 个项目到剪贴板")
        } else {
            notice = FileNotice(title: String(localized: "无法复制到剪贴板"), message: String(localized: "请再试一次。"))
        }
    }

    func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let paths = urls.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(paths, forType: .string) {
            copiedPathsID = UUID()
            status = urls.count == 1 ? String(localized: "路径已复制") : String(localized: "已复制 \(urls.count) 条路径")
        } else {
            notice = FileNotice(title: String(localized: "无法复制路径"), message: String(localized: "请再试一次。"))
        }
    }

    func moveDroppedFiles(_ providers: [NSItemProvider], to folder: URL) -> Bool {
        guard !isWorking, !providers.isEmpty else { return false }
        let pending = DispatchGroup()
        var files = Array<URL?>(repeating: nil, count: providers.count)
        // Start all reads while the drop session still grants access to its providers.
        for (index, provider) in providers.enumerated() {
            pending.enter()
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                DispatchQueue.main.async {
                    if let url, url.isFileURL { files[index] = url }
                    pending.leave()
                }
            }
        }
        pending.notify(queue: .main) {
            let sources = files.compactMap { $0 }
            guard sources.count == providers.count, !self.isWorking else {
                self.notice = FileNotice(title: String(localized: "文件操作失败"),
                                         message: String(localized: "未能移动拖入的项目，请重试。"))
                return
            }
            self.perform(.move(sources: sources, destination: folder, isDrop: true))
        }
        return true
    }

    func paste() {
        let contents = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) ?? []
        let urls = contents.compactMap { ($0 as? NSURL).map { $0 as URL } }
        guard !urls.isEmpty else {
            notice = FileNotice(title: String(localized: "剪贴板中没有文件"), message: String(localized: "请先在这里或访达中复制文件。"))
            return
        }
        perform(.copy(sources: urls, destination: directory))
    }

    func clearSessionError() {
        sessionError = nil
    }

    func changePassword(for item: FileItem, old: String, new: String) async -> Bool {
        guard !isWorking, session == nil else { return false }
        sessionError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            try await encryptedFiles.changePassword(item.url, oldPassword: old, newPassword: new)
            status = String(localized: "已修改「\(item.name)」的密码")
            refresh()
            return true
        } catch {
            sessionError = error.localizedDescription
            return false
        }
    }

    func unlock(_ item: FileItem, password: String) async {
        guard !isWorking, session == nil else { return }
        sessionError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            session = try await encryptedFiles.open(item.url, password: password)
            recordOpenedFile(item.url)
        } catch {
            sessionError = error.localizedDescription
        }
    }

    func editSessionExternally() async {
        guard !isWorking, let session else { return }
        sessionError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            if let draft = session.modifiedDraft(sessionDraft) {
                try await encryptedFiles.saveDraft(draft)
            }
            if NSWorkspace.shared.open(session.file) {
                sessionDraft = nil
                isEditingExternally = true
            } else {
                sessionError = String(localized: "macOS 未能用默认应用打开此文件。")
            }
        } catch {
            sessionError = error.localizedDescription
        }
    }

    @discardableResult
    func closeSession(discardingChanges: Bool = false) async -> Bool {
        guard !isWorking else { return false }
        guard session != nil else { return true }
        isWorking = true
        sessionError = nil
        defer { isWorking = false }
        do {
            let changed = try await encryptedFiles.close(
                draft: session?.modifiedDraft(sessionDraft),
                discardingChanges: discardingChanges
            )
            self.session = nil
            sessionDraft = nil
            isEditingExternally = false
            status = changed ? String(localized: "已更新加密文件，临时副本已删除") : String(localized: "临时副本已删除")
            if changed { refresh() }
            return true
        } catch {
            sessionError = error.localizedDescription
            return false
        }
    }

    func explainExternalQuit() {
        sessionError = String(localized: "请在编辑应用中保存并关闭文件，再点「保存并关闭」。")
    }

    private func restoreFromTrash(_ items: [FileSystem.TrashedItem]) {
        var failures: [String] = []
        for item in items.reversed() {
            do { try item.restore() }
            catch { failures.append("\(item.original.lastPathComponent) · \(error.localizedDescription)") }
        }
        if !failures.isEmpty {
            notice = FileNotice(title: String(localized: "未能还原部分项目"), message: failures.joined(separator: "\n"))
        }
        let restored = items.count - failures.count
        if restored > 0 { status = String(localized: "已还原 \(restored) 个项目") }
        refresh()
    }

    func perform(_ operation: FileOperation, undoManager: UndoManager? = nil) {
        guard !isWorking else { return }
        status = nil
        if case .compress = operation {
            workingMessage = String(localized: "正在创建压缩包…")
        } else if case .extract(_, installIfMissing: true) = operation {
            workingMessage = String(localized: "正在准备 7-Zip 并解压…")
        }
        isWorking = true
        Task { [fileSystem] in
            let result = await fileSystem.perform(operation) { source, target in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "是否替换「\(target.lastPathComponent)」？")
                alert.informativeText = String(localized: "目标：\(target.path)\n来源：\(source.path)\n替换会覆盖目标项目及其内容。")
                alert.addButton(withTitle: String(localized: "跳过")).keyEquivalent = "\r"
                alert.addButton(withTitle: String(localized: "替换")).hasDestructiveAction = true
                return alert.runModal() == .alertSecondButtonReturn
            }
            isWorking = false
            workingMessage = String(localized: "正在处理文件…")
            if let undoManager, !result.undoableTrash.isEmpty {
                let items = result.undoableTrash
                undoManager.registerUndo(withTarget: self) { $0.restoreFromTrash(items) }
                undoManager.setActionName(String(localized: "移到废纸篓"))
            }
            if !result.trashedPaths.isEmpty {
                recentFiles.removeAll { entry in
                    result.trashedPaths.contains { entry.path == $0 || entry.path.hasPrefix($0 + "/") }
                }
            }
            if case let .rename(source, _) = operation, let name = result.outputName {
                renamedRecentFiles(from: source, to: source.deletingLastPathComponent().appendingPathComponent(name))
            }
            if let outputName = result.outputName {
                status = String(localized: "\(operation.completion)「\(outputName)」")
            } else if result.completed > 0 {
                status = String(localized: "\(operation.completion)（\(result.completed) 项）")
            }
            if !result.failures.isEmpty {
                let remaining = result.failures.count - 5
                let details = result.failures.prefix(5).joined(separator: "\n")
                let summary = remaining > 0 ? String(localized: "\n另有 \(remaining) 个项目操作失败。") : ""
                notice = FileNotice(
                    title: result.completed > 0 ? String(localized: "部分项目操作失败") : String(localized: "文件操作失败"),
                    message: details + summary
                )
            } else if let source = result.archiveNeedingSevenZip {
                notice = FileNotice(
                    title: String(localized: "安装 7-Zip 并解压？"),
                    message: String(localized: "未找到 7-Zip。文件桌可以从 7-Zip 官方 GitHub 下载并校验安装包，安装到当前用户的应用支持目录，然后继续解压「\(source.lastPathComponent)」。"),
                    archiveNeedingSevenZip: source
                )
            } else if let copy = result.encryptedCopy {
                notice = FileNotice(
                    title: String(localized: "加密成功，要将明文原文件移到废纸篓吗？"),
                    message: String(localized: "已生成「\(copy.encrypted.lastPathComponent)」。请选择是否保留原文件「\(copy.original.lastPathComponent)」。"),
                    encryptedCopy: copy
                )
            }
            if case let .move(sources, destination, _) = operation, result.completed > 0 {
                let moved = Set(sources.map(\.standardizedFileURL))
                for window in library.windows.allObjects where window !== self {
                    if window.directory == destination.standardizedFileURL || window.items.contains(where: { moved.contains($0.id) }) {
                        window.refresh()
                    }
                }
            }
            if case .setHidden = operation { refresh(animateVisibility: true) }
            else { refresh() }
        }
    }

    private func enter(_ destination: URL) {
        directory = destination
        allItems = []
        replaceItems([])
        status = nil
        listedTags = []
        let wasSearching = isSearching
        endSearch()
        if !wasSearching { refresh() }
    }

    private func replaceItems(_ results: [FileItem]) {
        items = results
        if !selection.isEmpty {
            selection.formIntersection(items.lazy.map(\.id))
        }
    }
}
