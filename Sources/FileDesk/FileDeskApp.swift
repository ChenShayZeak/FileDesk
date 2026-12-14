import AppKit
import SwiftUI

@main
@MainActor
struct FileDeskApp: App {
    @NSApplicationDelegateAdaptor(FileDeskAppDelegate.self) private var appDelegate
    @AppStorage("browserTheme") private var theme = BrowserTheme.violet
    @AppStorage("browserCustomColor") private var customColorData = Data()
    @AppStorage("browserAppearance") private var appearance = AppAppearance.system

    var body: some Scene {
        WindowGroup("文件桌", id: "file-desk") {
            BrowserWindow(appDelegate: appDelegate)
                .environment(\.browserAccent, theme.color(customData: customColorData))
                .tint(theme.color(customData: customColorData))
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1120, height: 720)
        .windowStyle(.hiddenTitleBar)
        .onChange(of: appearance, initial: true) { _, appearance in
            NSApp.appearance = appearance.nativeAppearance
        }
        .handlesExternalEvents(matching: ["file:"])
        .commands { BrowserCommands(appDelegate: appDelegate) }

        Settings {
            AppSettings(theme: $theme, customColorData: $customColorData, appearance: $appearance)
                .tint(theme.color(customData: customColorData))
        }
    }
}

private struct BrowserFocusKey: FocusedValueKey {
    typealias Value = BrowserModel
}

private extension FocusedValues {
    var fileBrowser: BrowserModel? {
        get { self[BrowserFocusKey.self] }
        set { self[BrowserFocusKey.self] = newValue }
    }
}

@MainActor
private struct BrowserWindow: View {
    let appDelegate: FileDeskAppDelegate
    @State private var model: BrowserModel
    @Environment(\.openWindow) private var openWindow

    init(appDelegate: FileDeskAppDelegate) {
        self.appDelegate = appDelegate
        _model = State(initialValue: BrowserModel(library: appDelegate.library))
    }

    var body: some View {
        BrowserView(model: model)
            .focusedSceneValue(\.fileBrowser, model)
            .task {
                appDelegate.openBrowser = { [openWindow] in openWindow(id: "file-desk") }
                if !model.isLoading { model.refresh() }
                if let action = appDelegate.pendingCommand {
                    appDelegate.pendingCommand = nil
                    action(model)
                }
                await model.refreshRecentFiles()
            }
    }
}

@MainActor
private struct BrowserCommands: Commands {
    let appDelegate: FileDeskAppDelegate
    @FocusedValue(\.fileBrowser) private var model
    @Environment(\.openWindow) private var openWindow

    private func withBrowser(_ action: @escaping (BrowserModel) -> Void) {
        if let model { action(model) }
        else {
            appDelegate.pendingCommand = action
            openWindow(id: "file-desk")
        }
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("选择文件夹…") {
                withBrowser { $0.chooseDirectory() }
            }
            .keyboardShortcut("o", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            Picker("排序方式", selection: Binding(
                get: { model?.sort.field ?? .name },
                set: { model?.sort = FileSort($0) }
            )) {
                ForEach(model?.sortFields ?? [], id: \.self) { field in
                    Text(LocalizedStringKey(field.rawValue)).tag(field)
                }
            }
            .disabled(model == nil)
            Toggle("显示隐藏文件", isOn: Binding(get: { model?.showHidden ?? false },
                                               set: { model?.showHidden = $0 }))
                .disabled(model == nil)
                .keyboardShortcut(".", modifiers: [.command, .shift])
        }
        CommandGroup(after: .help) {
            Button("检查更新…") {
                withBrowser { model in Task { await model.checkForUpdate() } }
            }
            .disabled(!appDelegate.library.canCheckForUpdate)
        }
    }
}

@MainActor
final class FileDeskAppDelegate: NSObject, NSApplicationDelegate {
    let library = BrowserLibrary(preferences: .standard)
    var models: NSHashTable<BrowserModel> { library.windows }
    var pendingCommand: ((BrowserModel) -> Void)?
    var openBrowser: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if visible { return true }
        openBrowser?()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        Task { await library.checkForUpdateAtLaunch() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await models.allObjects.first?.refreshRecentFiles() }
    }

    @objc(openFolderInFileDesk:userData:error:)
    func openFolderInFileDesk(_ pasteboard: NSPasteboard, userData: String?,
                              error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let folder = Self.selectedFolder(on: pasteboard) else {
            error.pointee = String(localized: "请在访达中选中一个普通文件夹。") as NSString
            return
        }
        NSWorkspace.shared.open([folder], withApplicationAt: Bundle.main.bundleURL,
                                configuration: .init()) { _, error in
            if let error {
                Task { @MainActor in NSAlert(error: error).runModal() }
            }
        }
    }

    static func selectedFolder(on pasteboard: NSPasteboard) -> URL? {
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty, let paths = pasteboard.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            urls = paths.map { URL(fileURLWithPath: $0) }
        }
        guard urls.count == 1, let folder = urls.first, FileSystem.item(at: folder).isFolder else { return nil }
        return folder
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let browsers = models.allObjects
        if browsers.contains(where: { $0.isWorking }) { return .terminateCancel }
        // All windows share the single active decrypted-file session.
        guard let model = browsers.first(where: { $0.session != nil }) else { return .terminateNow }
        if model.isEditingExternally {
            model.explainExternalQuit()
            return .terminateCancel
        }

        Task {
            let didClose = await model.closeSession()
            sender.reply(toApplicationShouldTerminate: didClose)
        }
        return .terminateLater
    }
}
