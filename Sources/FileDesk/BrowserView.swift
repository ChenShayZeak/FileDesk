import AppKit
import QuickLook
import SwiftUI

@MainActor
struct BrowserView: View {
    let model: BrowserModel
    @AppStorage("showSidebar") private var showSidebar = true
    @AppStorage("showInspector") private var showInspector = true
    @AppStorage("gridLayout") private var gridLayout = false
    @AppStorage("showPathHistory") private var showPathHistory = false
    @Environment(\.undoManager) private var undoManager
    @Environment(\.browserAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var showSearchFilters = false
    @FocusState private var filesFocused: Bool
    @State private var prompt: BrowserPrompt?
    @State private var hoveredRecentPath: String?
    @State private var paneDropFolder: URL?
    @State private var dropFolder: URL?
    @State private var pendingRename: URL?
    @State private var trashItems: [FileItem] = []

    private let panelCornerRadius: CGFloat = 18
    private let panelSpacing: CGFloat = 8
    private let sidebarWidth: CGFloat = 182
    private let inspectorWidth: CGFloat = 226

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.38)
    }

    var body: some View {
        @Bindable var model = model

        browserLayout
        .background {
            LinearGradient(colors: [accent.opacity(0.09), .clear],
                           startPoint: .topLeading, endPoint: .center)
                .background(Color(nsColor: .windowBackgroundColor))
                .ignoresSafeArea()
        }
        .onOpenURL { url in
            guard prompt == nil, trashItems.isEmpty, model.session == nil, !model.isWorking else {
                model.notice = FileNotice(title: String(localized: "暂时无法打开项目"), message: String(localized: "请先完成当前操作，然后重新打开「\(url.lastPathComponent)」。"))
                return
            }
            model.openExternalURL(url, asFileViewer: FileViewerPreference.isEnabled, decrypt: crypt)
        }
        .task(id: model.copiedPathsID) {
            guard let id = model.copiedPathsID else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, model.copiedPathsID == id { model.copiedPathsID = nil }
        }
        .task(id: pendingRename) {
            guard let url = pendingRename else { return }
            // Give a second mouse-down the system double-click interval to cancel the rename.
            do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) }
            catch { return }
            pendingRename = nil
            guard model.selection == [url], let item = model.selectedItems.first,
                  filesFocused, !browserDialogPresented, model.session == nil,
                  model.preview == nil, !model.isWorking, NSApp.mainWindow?.isKeyWindow == true else { return }
            rename(item)
        }
        .onChange(of: model.selection) { pendingRename = nil }
        .quickLookPreview($model.preview)
        .sheet(item: $prompt) { prompt in
            switch prompt.content {
            case .goToFolder:
                GoToFolderSheet(model: model)
            case .name(let namePrompt):
                NameSheet(prompt: namePrompt) { model.perform(namePrompt.operation($0)) }
            case .tags(let item):
                TagSheet(item: item, model: model) { model.perform(.setTags(item: item.url, tags: $0)) }
            case .changePassword(let item):
                ChangePasswordSheet(item: item, isWorking: model.isWorking, error: model.sessionError) { old, new in
                    await model.changePassword(for: item, old: old, new: new)
                }
                .interactiveDismissDisabled(model.isWorking)
            case .crypt(let item, let mode):
                if mode == .encrypt {
                    PasswordSheet(item: item, mode: mode) {
                        model.perform(.encrypt(source: item.url, password: $0))
                    }
                } else if let session = model.session {
                    EncryptedSessionSheet(
                        session: session,
                        draft: $model.sessionDraft,
                        isWorking: model.isWorking,
                        isEditingExternally: model.isEditingExternally,
                        error: model.sessionError,
                        openExternally: { Task { await model.editSessionExternally() } },
                        close: { discard in Task { await model.closeSession(discardingChanges: discard) } }
                    )
                    .interactiveDismissDisabled()
                } else {
                    PasswordSheet(item: item, mode: mode, isWorking: model.isWorking, error: model.sessionError) { password in
                        Task { await model.unlock(item, password: password) }
                    }
                    .interactiveDismissDisabled(model.isWorking)
                }
            }
        }
        .onChange(of: model.session?.id) { previous, current in
            if previous != nil && current == nil { prompt = nil }
        }
        .alert(
            model.notice?.title ?? String(localized: "提示"),
            isPresented: Binding(
                get: { model.notice != nil },
                set: { if !$0 { model.notice = nil } }
            ),
            presenting: model.notice
        ) { notice in
            if let copy = notice.encryptedCopy {
                Button("保留原文件", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
                Button("将原文件移到废纸篓", role: .destructive) {
                    model.perform(.trashEncryptedOriginal(copy))
                }
            } else if let source = notice.archiveNeedingSevenZip {
                Button("取消", role: .cancel) {}
                Button("安装并解压") { model.perform(.extract(source, installIfMissing: true)) }
            } else {
                Button("好", role: .cancel) {}
            }
        } message: { notice in
            Text(notice.message)
        }
        .alert(
            "将选中的项目移到废纸篓？",
            isPresented: Binding(
                get: { !trashItems.isEmpty },
                set: { if !$0 { trashItems = [] } }
            ),
            presenting: trashItems
        ) { items in
            Button("移到废纸篓", role: .destructive) {
                model.perform(.trash(sources: items.map(\.url)), undoManager: undoManager)
            }
            .keyboardShortcut(.defaultAction)
            Button("取消", role: .cancel) {}
                .keyboardShortcut(.cancelAction)
        } message: { items in
            Text(items.count == 1 ? items[0].name : String(localized: "已选择 \(items.count) 个项目。"))
        }
    }

    private var browserLayout: some View {
        let copy: (() -> Void)? = fileCommandsEnabled && !model.selection.isEmpty ? { model.copy(model.selectedItems) } : nil
        let paste: (() -> Void)? = fileCommandsEnabled && !model.isWorking && model.readError == nil ? { model.paste() } : nil
        return GeometryReader { window in
            browserContent(width: window.size.width)
        }
        .padding(8)
        .background { deselectionBackground }
        .onCommand(#selector(NSText.copy(_:)), perform: copy)
        .onCommand(#selector(NSText.paste(_:)), perform: paste)
        .onChange(of: model.directory) { _, _ in
            showSearchFilters = false
            filesFocused = true
        }
    }

    private func browserContent(width: CGFloat) -> some View {
        // The viewport animates, but the grid reflows only once to the destination width.
        let gridWidth = max(0, width - (showSidebar ? sidebarWidth + panelSpacing : 0)
                                - (showInspector ? inspectorWidth + panelSpacing : 0))
        let filtersVisible = showSearchFilters || model.isSearching
        return HStack(spacing: 0) {
            SlidingPanel(axis: .horizontal, progress: showSidebar ? 1 : 0, anchor: .topTrailing) {
                sidebar
                    .frame(width: sidebarWidth)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: clearFileSelection)
                    .browserGlass(cornerRadius: panelCornerRadius)
                    .padding(.trailing, panelSpacing)
            }
            .clipped()
            .disabled(!showSidebar)
            .accessibilityHidden(!showSidebar)
            .animation(panelAnimation, value: showSidebar)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    toolbar
                    SlidingPanel(axis: .vertical, progress: filtersVisible ? 1 : 0, anchor: .bottomLeading) {
                        searchFilters
                    }
                    .clipped()
                    .opacity(filtersVisible ? 1 : 0)
                    .allowsHitTesting(filtersVisible)
                    .disabled(!filtersVisible)
                    .accessibilityHidden(!filtersVisible)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: filtersVisible)
                }
                .background { deselectionBackground }
                .browserGlass(cornerRadius: panelCornerRadius)
                .padding(.bottom, panelSpacing)
                HStack(spacing: 0) {
                    filePane(gridWidth: gridWidth)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .background(.background)
                        .contentShape(Rectangle())
                        .onDrop(of: [.fileURL], delegate: FolderMoveDrop(folder: model.directory, model: model, target: $paneDropFolder))
                        .overlay {
                            if paneDropFolder == model.directory && dropFolder == nil {
                                RoundedRectangle(cornerRadius: panelCornerRadius)
                                    .strokeBorder(accent, lineWidth: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: panelCornerRadius, style: .continuous))
                    SlidingPanel(axis: .horizontal, progress: showInspector ? 1 : 0) {
                        FileInspector(
                            items: model.selectedItems, isWorking: model.isWorking,
                            open: open, preview: showPreview, editTags: editTags,
                            crypt: crypt, changePassword: changePassword
                        )
                        .frame(width: inspectorWidth)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: clearFileSelection)
                        .browserGlass(cornerRadius: panelCornerRadius)
                        .padding(.leading, panelSpacing)
                    }
                    .clipped()
                    .disabled(!showInspector)
                    .accessibilityHidden(!showInspector)
                    .animation(panelAnimation, value: showInspector)
                }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if model.copiedPathsID != nil {
                        Label("路径已复制", systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                            .padding(8)
                            .allowsHitTesting(false)
                    }
                }
                SlidingPanel(axis: .vertical, progress: showPathHistory ? 1 : 0) {
                    pathHistory
                        .background { deselectionBackground }
                        .browserGlass(cornerRadius: panelCornerRadius)
                        .padding(.top, panelSpacing)
                }
                .clipped()
                .disabled(!showPathHistory)
                .accessibilityHidden(!showPathHistory)
                .animation(panelAnimation, value: showPathHistory)
                Group {
                    if let stage = model.updateStage {
                        HStack(spacing: 12) {
                            Text(stage.message)
                                .font(.callout)
                            ProgressView(value: stage == .checking ? nil : Double(stage.rawValue),
                                         total: Double(UpdateStage.restarting.rawValue))
                                .progressViewStyle(.linear)
                                .accessibilityLabel(Text(stage.message))
                        }
                        .padding(.horizontal, 15)
                        .frame(height: 33)
                    } else {
                        statusBar
                            .background { deselectionBackground }
                    }
                }
                .browserGlass(cornerRadius: panelCornerRadius)
                .padding(.top, panelSpacing)
            }
        }
    }

    private var sidebar: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                sidebarLabel(String(localized: "常用位置"))
                ForEach(model.standardFavorites) { favorite in
                    favoriteButton(favorite)
                }

                if !model.customFavorites.isEmpty {
                    sidebarLabel(String(localized: "我的收藏"))
                        .padding(.top, 19)
                    ForEach(model.customFavorites) { favorite in
                        favoriteButton(favorite)
                    }
                }
                sidebarLabel(String(localized: "最近使用"))
                    .padding(.top, 19)
                if model.recentFilePaths.isEmpty {
                    Text("尚未打开文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                }
                ForEach(model.recentFilePaths, id: \.self) { path in
                    recentFileButton(path)
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.top, 12)
    }

    private func sidebarLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }

    private func recentFileButton(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        return HStack(spacing: 2) {
            Button {
                if let item = model.recentFile(at: path) { open(item) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "doc")
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                        Text(url.deletingLastPathComponent().path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(path)
            .onDrag {
                guard let item = model.recentFile(at: path) else { return NSItemProvider() }
                return item.dragProvider
            }
            if hoveredRecentPath == path {
                Button {
                    model.removeRecentFile(path)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("从最近使用中移除")
                .accessibilityLabel("从最近使用中移除")
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredRecentPath = path }
            else if hoveredRecentPath == path { hoveredRecentPath = nil }
        }
        .accessibilityAction(named: Text("从最近使用中移除")) { model.removeRecentFile(path) }
    }

    private func favoriteButton(_ favorite: Favorite) -> some View {
        let active = favorite.url.path == model.directory.path
        let targeted = dropFolder == favorite.url
        return Button {
            model.navigate(to: favorite.url)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: favorite.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(favorite.title)
                    .fontWeight(active ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .foregroundStyle(active ? accent : Color.primary)
            .background(active || targeted ? accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if targeted { RoundedRectangle(cornerRadius: 7).strokeBorder(accent, lineWidth: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrop(of: [.fileURL], delegate: FolderMoveDrop(folder: favorite.url, model: model, target: $dropFolder))
        .help(favorite.url.path)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var toolbar: some View {
        @Bindable var model = model

        return HStack(spacing: 9) {
            HStack(spacing: 1) {
                ToolButton(title: String(localized: "后退"), symbol: "chevron.left", action: model.goBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!model.canGoBack)
                ToolButton(title: String(localized: "前进"), symbol: "chevron.right", action: model.goForward)
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!model.canGoForward)
                ToolButton(title: String(localized: "上一级"), symbol: "arrow.up", action: model.goUp)
                    .disabled(!model.canGoUp)
                ToolButton(title: String(localized: "前往文件夹…"), symbol: "arrow.turn.down.right") {
                    prompt = BrowserPrompt(content: .goToFolder)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(browserDialogPresented || model.preview != nil)
            }
            .padding(2)
            .background(BrowserColors.control, in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 6) {
                Button {
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .disabled(browserDialogPresented || model.preview != nil)
                .accessibilityLabel("聚焦搜索")
                TextField("搜索文件名或标签", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityLabel("搜索文件名或标签")
                    .onChange(of: searchFocused) { _, focused in
                        if focused { showSearchFilters = true }
                    }
                    .onExitCommand(perform: endSearch)
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: 32)
            .background(BrowserColors.control, in: RoundedRectangle(cornerRadius: 8))

            shareFiles(model.selectedItems)
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .medium))
                .buttonStyle(.borderless)
                .frame(width: 29, height: 28)
                .help("共享…")

            ToolButton(title: String(localized: "复制路径"), symbol: "link") {
                model.copyPaths(model.selectedItems.map(\.url))
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(model.selection.isEmpty)

            ToolButton(title: String(localized: "在终端中打开当前文件夹"), symbol: "terminal") {
                Task { await model.openInTerminal() }
            }

            ToolButton(title: String(localized: "新建文件夹"), symbol: "folder.badge.plus", action: createFolder)
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model.isWorking || model.readError != nil)

            ToolButton(title: String(localized: "刷新"), symbol: "arrow.clockwise", action: model.refreshBrowser)
                .keyboardShortcut("r", modifiers: .command)

            ToolButton(title: showSidebar ? String(localized: "隐藏左侧栏") : String(localized: "显示左侧栏"), symbol: "sidebar.left", active: showSidebar) {
                showSidebar.toggle()
            }
            ToolButton(title: showInspector ? String(localized: "隐藏详细信息") : String(localized: "显示详细信息"), symbol: "sidebar.right", active: showInspector) {
                showInspector.toggle()
            }
            ToolButton(title: showPathHistory ? String(localized: "隐藏历史路径") : String(localized: "显示历史路径"), symbol: "rectangle.bottomthird.inset.filled", active: showPathHistory) {
                showPathHistory.toggle()
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 44)
    }

    private var searchFilters: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            SearchScopePicker(selection: $model.searchScope)
                .help("全局搜索使用这台 Mac 的 Spotlight 索引")
            Picker("标签筛选", selection: $model.tagFilter) {
                Text("全部标签").tag(nil as String?)
                ForEach(model.availableTags, id: \.self) { tag in
                    Text(verbatim: tag).tag(Optional(tag))
                }
            }
            .frame(maxWidth: 220)
            Spacer(minLength: 0)
            Button("取消", action: endSearch)
        }
        .controlSize(.small)
        .padding(.horizontal, 15)
        .padding(.bottom, 9)
    }

    private func endSearch() {
        model.endSearch()
        searchFocused = false
        showSearchFilters = false
    }

    private func filePane(gridWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                if !model.isSearching { breadcrumbBar }
                HStack(spacing: 9) {
                    Group {
                        if model.isSearching {
                            Text("筛选结果")
                        } else {
                            Text(model.directoryTitle).help(model.directory.path)
                        }
                    }
                    .font(.system(size: 29, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    if !model.isSearching && model.canFavorite {
                        ToolButton(
                            title: model.isFavorite ? String(localized: "移除收藏") : String(localized: "收藏当前文件夹"),
                            symbol: model.isFavorite ? "star.fill" : "star",
                            active: model.isFavorite,
                            action: model.toggleFavorite
                        )
                        .disabled(model.readError != nil)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 1) {
                        ToolButton(title: String(localized: "列表视图"), symbol: "list.bullet", active: !gridLayout) {
                            gridLayout = false
                        }
                        ToolButton(title: String(localized: "网格视图"), symbol: "square.grid.2x2", active: gridLayout) {
                            gridLayout = true
                        }
                    }
                    .padding(2)
                    .browserGlass(cornerRadius: 10)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 17)

            if let error = model.readError {
                emptyState(symbol: "exclamationmark.folder", title: model.isSearching ? String(localized: "搜索失败") : String(localized: "无法读取文件夹"), detail: error) {
                    Button("重新加载", action: model.refresh)
                }
            } else if model.isLoading && model.items.isEmpty {
                ProgressView(!model.isSearching ? String(localized: "正在读取…") : String(localized: "正在搜索…"))
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty {
                Group {
                    if !model.isSearching {
                        emptyState(symbol: "folder", title: String(localized: "文件夹为空"), detail: String(localized: "这里还没有可见的文件。")) {
                            Button("新建文件夹", action: createFolder)
                                .disabled(model.isWorking)
                        }
                    } else {
                        emptyState(symbol: "magnifyingglass", title: String(localized: "没有匹配的文件"), detail: String(localized: "试试其他文件名或标签。")) {
                            if model.tagFilter != nil {
                                Button("清除标签筛选") { model.tagFilter = nil }
                            } else {
                                Button("清除搜索") { model.query = "" }
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .contextMenu { directoryActions }
            } else {
                ScrollViewReader { proxy in
                    Group {
                        if gridLayout {
                            fileGrid(width: gridWidth, proxy: proxy)
                                .frame(width: gridWidth)
                                .animation(nil, value: gridWidth)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .clipped()
                        } else {
                            fileTable
                        }
                    }
                    .onChange(of: model.fileToScrollTo, initial: true) { _, file in
                        if let file {
                            proxy.scrollTo(file, anchor: .center)
                            model.fileToScrollTo = nil
                            filesFocused = true
                        }
                    }
                }
            }
        }
        .background { deselectionBackground }
    }

    private var deselectionBackground: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: clearFileSelection)
    }

    private func clearFileSelection() {
        if !model.selection.isEmpty { model.selection = [] }
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                let breadcrumbs = model.breadcrumbs
                ForEach(breadcrumbs, id: \.self) { location in
                    if location != breadcrumbs.first {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    if location == model.directory {
                        Text(model.title(for: location))
                            .fontWeight(.medium)
                    } else {
                        Button(model.title(for: location)) { model.navigate(to: location) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.system(size: 11))
        }
        .scrollIndicators(.hidden)
        .contextMenu {
            Button("复制当前文件夹路径") { model.copyPaths([model.directory]) }
        }
    }

    private var fileTable: some View {
        @Bindable var model = model

        let sortOrder = Binding<[FileSort]>(
            get: { model.sort.field == .kind ? [] : [model.sort] },
            set: { if let primary = $0.first { model.sort = primary } }
        )
        return Table(of: FileItem.self, selection: $model.selection, sortOrder: sortOrder) {
            TableColumn("名称", sortUsing: FileSort(.name)) { (item: FileItem) in
                Label {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        if item.isHidden { hiddenBadge }
                        if model.isSearching { searchLocation(item) }
                        if !item.tags.isEmpty {
                            Text(item.tags.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } icon: {
                    Image(systemName: item.symbol)
                        .foregroundStyle(item.isFolder ? accent : Color.secondary)
                        .frame(width: 19)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay { fileDragArea(for: item) }
                .help(([!model.isSearching ? item.name : item.url.path] + item.tags).joined(separator: " · "))
            }
            .width(min: 125, ideal: 260)
            TableColumn("修改时间", sortUsing: FileSort(.modified)) { (item: FileItem) in
                Text(item.modified?.formatted(date: .numeric, time: .shortened) ?? "—")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .overlay { fileDragArea(for: item) }
            }
            .width(min: 97, ideal: 136)
            TableColumn("大小", sortUsing: FileSort(.size)) { (item: FileItem) in
                Text(item.formattedSize).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .overlay { fileDragArea(for: item) }
            }
            .width(min: 52, ideal: 72)
        } rows: {
            ForEach(model.items) { item in
                TableRow(item).itemProvider { item.dragProvider }
            }
        }
        .contextMenu(forSelectionType: URL.self) { selection in
            if selection.isEmpty {
                directoryActions
            } else {
                itemActions(model.items.filter { selection.contains($0.id) })
            }
        } primaryAction: { selection in
            if selection.count == 1, let item = model.items.first(where: { selection.contains($0.id) }) {
                open(item)
            }
        }
        .focused($filesFocused)
        .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func fileDragArea(for item: FileItem) -> some View {
        let area = FileDragArea(urls: { model.fileURLsForDrag(startingAt: item.url) }, mouseDown: { pendingRename = nil }) { event in
            filesFocused = true
            if event.clickCount == 2, event.modifierFlags.intersection([.shift, .command]).isEmpty {
                model.selection = [item.id]
                open(item)
            } else if event.clickCount == 1, model.selection == [item.id],
                      event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]) {
                pendingRename = item.id
            } else {
                model.selectItem(item.id, modifiers: event.modifierFlags)
            }
        }
        .accessibilityHidden(true)
        if item.isFolder {
            area.background(dropFolder == item.url ? accent.opacity(0.22) : .clear)
                .onDrop(of: [.fileURL], delegate: FolderMoveDrop(folder: item.url, model: model, target: $dropFolder))
        } else {
            area
        }
    }

    private func fileGrid(width: CGFloat, proxy: ScrollViewProxy) -> some View {
        let spacing: CGFloat = 10
        let padding: CGFloat = 20
        let columns = max(1, Int((width - 2 * padding + spacing) / (108 + spacing)))
        let layout = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns)
        let tileHeight: CGFloat = !model.isSearching ? 100 : 124
        let tiles = LazyVGrid(columns: layout, spacing: spacing) {
            ForEach(model.items) { item in
                let selected = model.selection.contains(item.id)
                Button {
                    filesFocused = true
                    model.selectItem(item.id, modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(item.isFolder ? accent : Color.secondary)
                            .accessibilityHidden(true)
                        Text(item.name)
                            .font(.system(size: 11))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .truncationMode(.middle)
                        if model.isSearching { searchLocation(item) }
                        if !item.tags.isEmpty {
                            Text(item.tags.joined(separator: " · "))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .frame(height: tileHeight)
                    .background(
                        selected ? accent.opacity(0.16) : BrowserColors.control.opacity(0.62),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .overlay(alignment: .topTrailing) {
                        if item.isHidden { hiddenBadge.padding(4) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay { fileDragArea(for: item) }
                .contextMenu { itemActions(selected ? model.selectedItems : [item]) }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(([!model.isSearching ? item.name : item.url.path] + item.tags).joined(separator: " · "))
            }
        }
        .padding(.horizontal, padding)
        .padding(.bottom, 16)

        return GeometryReader { viewport in
            ScrollView {
                tiles
                    .frame(minHeight: viewport.size.height, alignment: .top)
                    .overlay {
                        GridSelectionArea(items: model.items, columns: columns, tileHeight: tileHeight,
                                          spacing: spacing, inset: padding, accent: accent, model: model) {
                            filesFocused = true
                        }
                        .accessibilityHidden(true)
                    }
            }
            .contentShape(Rectangle())
            .contextMenu { directoryActions }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($filesFocused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
            guard key.modifiers.intersection([.shift, .command, .control, .option]) == .shift,
                  !model.selection.isEmpty else { return .ignored }
            if let target = model.extendGridSelection(rows: key.key == .upArrow ? -1 : 1, columns: columns) {
                proxy.scrollTo(target)
            }
            return .handled
        }
    }

    private var newFileMenu: some View {
        Menu("新建文件") {
            ForEach(NewFileFormat.allCases, id: \.self) { format in
                Button(format.title) {
                    let name = NamePrompt(title: String(localized: "新建文件（.\(format.rawValue)）"),
                                          initialName: "", target: .file(model.directory, format))
                    prompt = BrowserPrompt(content: .name(name))
                }
            }
        }
        .disabled(model.isWorking || model.readError != nil)
    }

    @ViewBuilder
    private var directoryActions: some View {
        newFileMenu
        Button("新建文件夹", action: createFolder)
            .disabled(model.isWorking)
        Button("粘贴文件", action: model.paste)
            .disabled(model.isWorking)
        Button("刷新", action: model.refreshBrowser)
    }

    private func searchLocation(_ item: FileItem) -> some View {
        Text(model.searchLocation(of: item))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var hiddenBadge: some View {
        Text("隐藏")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
            .fixedSize()
    }

    private func shareFiles(_ items: [FileItem]) -> some View {
        ShareLink(items: items.map(\.url)) {
            Label("共享…", systemImage: "square.and.arrow.up")
        }
        .disabled(items.isEmpty)
    }

    private func compressionMenu(_ items: [FileItem]) -> some View {
        Menu("压缩为") {
            ForEach(ArchiveFormat.allCases, id: \.self) { format in
                Button(format.rawValue.uppercased()) {
                    model.perform(.compress(sources: items.map(\.url), in: model.directory, format: format))
                }
            }
        }
        .disabled(items.isEmpty || model.isWorking)
    }

    @ViewBuilder
    private func visibilityActions(_ items: [FileItem]) -> some View {
        let visible = items.filter { !$0.isHidden }
        let hidden = items.filter { $0.isHidden && !$0.name.hasPrefix(".") }
        if !visible.isEmpty {
            Button("隐藏项目") { model.perform(.setHidden(sources: visible.map(\.url), hidden: true)) }
                .disabled(model.isWorking)
        }
        if !hidden.isEmpty {
            Button("取消隐藏") { model.perform(.setHidden(sources: hidden.map(\.url), hidden: false)) }
                .disabled(model.isWorking)
        } else if visible.isEmpty && !items.isEmpty {
            Text("名称以点号开头，移除开头的点号后才能显示。")
        }
    }

    @ViewBuilder
    private func itemActions(_ items: [FileItem]) -> some View {
        newFileMenu
        Divider()
        if items.count == 1, let item = items.first?.checkingEncryption() {
            if !item.isEncrypted {
                Button("打开") { open(item) }
                Button("快速预览") { showPreview(item) }
            }
            Button("重命名…") { rename(item) }
                .disabled(model.isWorking)
            itemTools(item)
            Divider()
        }
        shareFiles(items)
        Button("复制文件") { model.copy(items) }
        Button("复制路径") { model.copyPaths(items.map(\.url)) }
        Button("移到…") { model.chooseDirectory(for: items) }
            .disabled(model.isWorking)
        Button("在访达中显示") { model.reveal(items) }
        compressionMenu(items)
        visibilityActions(items)
        Divider()
        Button("移到废纸篓…", role: .destructive) { trashItems = items }
            .disabled(model.isWorking)
    }

    private var browserDialogPresented: Bool {
        prompt != nil || !trashItems.isEmpty || model.notice != nil
    }

    private var fileCommandsEnabled: Bool {
        !searchFocused && !browserDialogPresented && model.session == nil && model.preview == nil
    }

    private var pathHistory: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("历史路径")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if model.recentPaths.isEmpty {
                Text("通过 ⌘⇧G 前往的文件夹会显示在这里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.recentPaths, id: \.self) { path in
                            HStack(spacing: 6) {
                                Button {
                                    if !model.goToFolder(path) {
                                        model.notice = FileNotice(title: String(localized: "无法前往文件夹"), message: path)
                                    }
                                } label: {
                                    Label(path, systemImage: "folder")
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(path)
                                ToolButton(title: String(localized: "移除历史记录 \(path)"), symbol: "xmark") {
                                    model.removeRecentPath(path)
                                }
                            }
                        }
                    }
                }
                .frame(height: CGFloat(min(model.recentPaths.count, 4)) * 28)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            let count = model.selection.count
            Text(count == 0 ? String(localized: "\(model.items.count) 个项目") : String(localized: "已选中 \(count) 个项目"))
            if model.isWorking {
                ProgressView().controlSize(.mini)
                Text(model.workingMessage)
            } else if model.isLoading && model.isSearching {
                ProgressView().controlSize(.mini)
                Text("正在搜索…")
            } else if let status = model.status {
                Text(status).lineLimit(1)
            }
            Spacer(minLength: 8)
            let archive = count == 1 ? model.selectedItems.first : nil
            ToolButton(title: String(localized: "解压"), symbol: "archivebox") {
                if let archive { model.perform(.extract(archive.url)) }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .help("解压到同一目录（⌘⇧E）")
            .disabled(archive?.isArchive != true || model.isWorking || browserDialogPresented || model.preview != nil)
            ToolButton(title: String(localized: "移到废纸篓…"), symbol: "trash") { trashItems = model.selectedItems }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.selection.isEmpty || model.isWorking ||
                          browserDialogPresented || model.preview != nil)
            Menu {
                if let item = model.selectedItems.first, model.selection.count == 1 {
                    if !item.isEncrypted {
                        Button("打开") { open(item) }
                        Button("快速预览") { showPreview(item) }
                    }
                    itemTools(item)
                }
                shareFiles(model.selectedItems)
                Button("复制文件") { model.copy(model.selectedItems) }
                    .disabled(model.selection.isEmpty)
                Button("复制路径") { model.copyPaths(model.selectedItems.map(\.url)) }
                    .disabled(model.selection.isEmpty)
                Button("粘贴文件", action: model.paste)
                    .disabled(model.isWorking || model.readError != nil)
                Button("移到…") { model.chooseDirectory(for: model.selectedItems) }
                    .disabled(model.selection.isEmpty || model.isWorking)
                compressionMenu(model.selectedItems)
                visibilityActions(model.selectedItems)
                Button("移到废纸篓…", role: .destructive) { trashItems = model.selectedItems }
                    .disabled(model.selection.isEmpty || model.isWorking)
            } label: {
                Label("文件操作", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 15)
        .frame(height: 33)
    }

    private func emptyState<Action: View>(
        symbol: String, title: String, detail: String, @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            action().padding(.top, 5)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func showPreview(_ item: FileItem) { model.preview = item.url }

    @ViewBuilder
    private func itemTools(_ item: FileItem) -> some View {
        if item.canEditTags {
            Button("编辑标签…") { editTags(item) }
                .disabled(model.isWorking)
        }
        if item.isRegularFile {
            Button(item.isEncrypted ? String(localized: "解密文件…") : String(localized: "加密文件…")) { crypt(item) }
                .disabled(model.isWorking)
            if item.isEncrypted {
                Button("修改密码…") { changePassword(item) }
                    .disabled(model.isWorking)
            }
        }
    }

    private func open(_ item: FileItem) {
        let item = item.checkingEncryption()
        if item.isEncrypted {
            crypt(item)
        } else {
            model.open(item)
        }
    }

    private func editTags(_ item: FileItem) {
        guard !model.isWorking else { return }
        prompt = BrowserPrompt(content: .tags(item))
    }

    private func crypt(_ item: FileItem) {
        guard !model.isWorking else { return }
        model.clearSessionError()
        prompt = BrowserPrompt(content: .crypt(item, item.isEncrypted ? .decrypt : .encrypt))
    }

    private func changePassword(_ item: FileItem) {
        guard !model.isWorking else { return }
        model.clearSessionError()
        prompt = BrowserPrompt(content: .changePassword(item))
    }

    private func createFolder() {
        let name = NamePrompt(title: String(localized: "新建文件夹"), initialName: "", target: .folder(model.directory))
        prompt = BrowserPrompt(content: .name(name))
    }

    private func rename(_ item: FileItem) {
        let name = NamePrompt(title: String(localized: "重命名"), initialName: item.name, target: .item(item.url))
        prompt = BrowserPrompt(content: .name(name))
    }
}
