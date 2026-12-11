import AppKit
import Quartz
import SwiftUI

struct EncryptedSessionSheet: View {
    let session: EncryptedFileSession
    @Binding var draft: String?
    let isWorking: Bool
    let isEditingExternally: Bool
    let error: String?
    let openExternally: () -> Void
    let close: (Bool) -> Void

    @State private var findRequest = 0
    @State private var confirmSave = false
    @State private var confirmDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(session.title, systemImage: "lock.open")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)

            if let originalText = session.text, !isEditingExternally {
                SearchableTextEditor(
                    text: Binding(get: { draft ?? originalText }, set: { draft = $0 }),
                    isEditable: !isWorking,
                    findRequest: findRequest
                )
            } else {
                DocumentPreview(file: session.file)
            }

            Divider()

            if isEditingExternally {
                Text("请在默认应用中保存并关闭文件，再回到这里点「保存并关闭」。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack(spacing: 10) {
                Button("用默认应用打开", action: openExternally)
                    .disabled(isWorking)
                if session.text != nil && !isEditingExternally {
                    Button("查找") { findRequest += 1 }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(isWorking)
                } else if error != nil {
                    Button("放弃修改…", role: .destructive) { confirmDiscard = true }
                        .disabled(isWorking)
                }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                if session.text != nil && !isEditingExternally {
                    Button("关闭", action: requestClose)
                        .keyboardShortcut("w", modifiers: .command)
                        .disabled(isWorking)
                } else {
                    Button("保存并关闭") { close(false) }
                        .keyboardShortcut("w", modifiers: .command)
                        .disabled(isWorking)
                }
            }
        }
        .padding(16)
        .frame(width: 710, height: 480)
        .onExitCommand {
            if session.text != nil && !isEditingExternally { requestClose() }
        }
        .alert("是否保存对文本的修改？", isPresented: $confirmSave) {
            Button("不保存并关闭", role: .cancel) { close(true) }
            Button("保存并关闭") { close(false) }
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog(
            "放弃对临时副本的修改？", isPresented: $confirmDiscard, titleVisibility: .visible
        ) {
            Button("放弃并删除临时副本", role: .destructive) { close(true) }
        }
    }

    private func requestClose() {
        guard !isWorking else { return }
        if session.modifiedDraft(draft) != nil {
            confirmSave = true
        } else {
            close(true)
        }
    }
}

private struct SearchableTextEditor: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let findRequest: Int

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var lastFindRequest: Int

        init(_ editor: SearchableTextEditor) {
            text = editor.$text
            lastFindRequest = editor.findRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let editor = scrollView.documentView as? NSTextView else { return scrollView }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        editor.setAccessibilityLabel(String(localized: "临时解密文件内容"))
        editor.string = text
        editor.delegate = context.coordinator
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let editor = scrollView.documentView as? NSTextView else { return }
        context.coordinator.text = $text
        editor.isEditable = isEditable
        if !editor.string.utf8.elementsEqual(text.utf8) { editor.string = text }
        if context.coordinator.lastFindRequest != findRequest {
            context.coordinator.lastFindRequest = findRequest
            scrollView.window?.makeFirstResponder(editor)
            let action = NSMenuItem()
            action.tag = NSTextFinder.Action.showFindInterface.rawValue
            editor.performTextFinderAction(action)
        }
    }
}

private struct DocumentPreview: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> NSView {
        let preview: QLPreviewView? = QLPreviewView(frame: .zero, style: .normal)
        guard let preview else {
            return NSTextField(labelWithString: String(localized: "无法预览此文件。可用默认应用打开。"))
        }
        preview.previewItem = file as NSURL
        return preview
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.previewItem = nil
    }
}
