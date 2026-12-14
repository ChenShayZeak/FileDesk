import SwiftUI
import UniformTypeIdentifiers

// Keep the file URL for file managers. Some editors request the image bytes directly.
private final class ImageDragWriter: NSObject, NSPasteboardWriting {
    private let url: NSURL
    private let imageType: NSPasteboard.PasteboardType

    init?(file: URL) {
        guard let type = UTType(filenameExtension: file.pathExtension),
              type == .png || type == .jpeg,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        url = file as NSURL
        imageType = .init(type.identifier)
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        url.writableTypes(for: pasteboard) + [imageType]
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == imageType ? .promised : url.writingOptions(forType: type, pasteboard: pasteboard)
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == imageType { return try? Data(contentsOf: url as URL, options: .mappedIfSafe) }
        return url.pasteboardPropertyList(forType: type)
    }
}

extension FileItem {
    var dragProvider: NSItemProvider {
        let provider = NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
        provider.suggestedName = name
        return provider
    }
}

// Take the initiating event directly from AppKit so a SwiftUI update cannot lose the drag.
struct FileDragArea: NSViewRepresentable {
    var urls: () -> [URL]
    var mouseDown: () -> Void
    var click: (NSEvent) -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.urls = urls
        view.onMouseDown = mouseDown
        view.click = click
    }

    final class DragView: NSView, NSDraggingSource {
        var urls: () -> [URL] = { [] }
        var onMouseDown: () -> Void = {}
        var click: (NSEvent) -> Void = { _ in }
        private var start: NSPoint?

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Leave context menus and accessibility to the SwiftUI button underneath.
            if let event = NSApp.currentEvent,
               event.type == .rightMouseDown || event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
                return nil
            }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            onMouseDown()
            start = event.locationInWindow
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { click(event) }
        }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let start, hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
            self.start = nil
            let items = Self.draggingItems(for: urls(), at: convert(point, from: nil))
            guard !items.isEmpty else { return }
            beginDraggingSession(with: items, event: event, source: self).draggingFormation = .stack
        }

        static func draggingItems(for urls: [URL], at location: NSPoint) -> [NSDraggingItem] {
            let frame = NSRect(x: location.x - 16, y: location.y - 16, width: 32, height: 32)
            return urls.map { url in
                let writer: NSPasteboardWriting
                if urls.count == 1, let image = ImageDragWriter(file: url) {
                    writer = image
                } else {
                    writer = url as NSURL
                }
                let item = NSDraggingItem(pasteboardWriter: writer)
                item.draggingFrame = frame
                item.imageComponentsProvider = {
                    let icon = NSDraggingImageComponent(key: .icon)
                    icon.contents = NSWorkspace.shared.icon(forFile: url.path)
                    icon.frame = NSRect(origin: .zero, size: frame.size)
                    return [icon]
                }
                return item
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            [.move, .copy, .link, .generic]
        }
    }
}

@MainActor
struct FolderMoveDrop: DropDelegate {
    let folder: URL
    let model: BrowserModel
    @Binding var target: URL?

    func validateDrop(info: DropInfo) -> Bool {
        !model.isWorking && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) { target = folder }
    func dropExited(info: DropInfo) {
        if target == folder { target = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: model.isWorking ? .forbidden : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        target = nil
        return model.moveDroppedFiles(info.itemProviders(for: [.fileURL]), to: folder)
    }
}
