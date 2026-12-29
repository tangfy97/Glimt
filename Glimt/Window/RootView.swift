import AppKit

/// Lets the window controller see key events before the menus and the first responder.
final class MainWindow: NSWindow {
    var keyHandler: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        keyHandler?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Folder columns on top (under the toolbar), the grid below them, the viewer covering both
/// when open, and the sort bar along the bottom.
final class RootView: NSView {
    var browserView: NSView? { didSet { install(browserView, below: viewerView) } }
    var viewerView: NSView? { didSet { install(viewerView, below: emptyState) } }
    var emptyState: NSView? { didSet { install(emptyState, below: nil) } }
    var sortBar: NSView? { didSet { install(sortBar, below: nil) } }
    var folderColumns: NSView? { didSet { install(folderColumns, below: viewerView) } }
    var divider: FolderBrowserDivider? {
        didSet {
            install(divider, below: viewerView)
            divider?.onDrag = { [weak self] y in self?.dragDivider(toWindowY: y) }
            divider?.onDragEnded = { [weak self] in self?.onFolderColumnsChanged?() }
            divider?.onDoubleClick = { [weak self] in
                guard let self else { return }
                self.showsFolderColumns.toggle()
                self.onFolderColumnsChanged?()
            }
        }
    }
    var showsSortBar = true { didSet { needsLayout = true } }
    var showsFolderColumns = true { didSet { needsLayout = true } }
    var folderColumnsHeight: CGFloat = 170 { didSet { needsLayout = true } }
    /// The viewer covers everything, so the columns step aside while it is open.
    var isViewerMode = false { didSet { needsLayout = true } }
    /// The divider was dragged or double-clicked: persist `showsFolderColumns` and the height.
    var onFolderColumnsChanged: (() -> Void)?

    /// A folder, image or video was dropped anywhere but on the sort bar's folders.
    var onDrop: ((URL) -> Void)?
    private let dropHighlight = DropHighlightView()

    static let minimumColumnsHeight: CGFloat = 90

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func install(_ view: NSView?, below other: NSView?) {
        guard let view else { return }
        if let other, other.superview === self {
            addSubview(view, positioned: .below, relativeTo: other)
        } else {
            addSubview(view)
        }
        needsLayout = true
    }

    private var contentRect: NSRect {
        let barHeight: CGFloat = showsSortBar ? SortBarView.height : 0
        return NSRect(x: 0, y: barHeight, width: bounds.width, height: bounds.height - barHeight)
    }

    /// Where the columns start: just below the toolbar (which overlaps the content view).
    private var columnsTop: CGFloat {
        let content = contentRect
        guard let window else { return content.maxY }
        let layoutTop = convert(window.contentLayoutRect, from: nil).maxY
        return min(content.maxY, layoutTop)
    }

    private var maximumColumnsHeight: CGFloat {
        max(Self.minimumColumnsHeight, (columnsTop - contentRect.minY) * 0.65)
    }

    private func dragDivider(toWindowY y: CGFloat) {
        let height = columnsTop - convert(NSPoint(x: 0, y: y), from: nil).y
        if height < 48 {
            showsFolderColumns = false
        } else {
            showsFolderColumns = true
            folderColumnsHeight = min(max(height, Self.minimumColumnsHeight), maximumColumnsHeight)
        }
    }

    override func layout() {
        super.layout()
        let barHeight: CGFloat = showsSortBar ? SortBarView.height : 0
        sortBar?.isHidden = !showsSortBar
        sortBar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        let content = contentRect
        dropHighlight.frame = dropArea.insetBy(dx: 6, dy: 6)
        viewerView?.frame = content

        guard let folderColumns, let divider, !isViewerMode else {
            folderColumns?.isHidden = true
            divider?.isHidden = true
            browserView?.frame = content
            emptyState?.frame = content
            return
        }
        let top = columnsTop
        divider.isHidden = false
        var gridTop = content.maxY
        if showsFolderColumns {
            let height = min(max(folderColumnsHeight, Self.minimumColumnsHeight), maximumColumnsHeight)
            folderColumns.isHidden = false
            folderColumns.frame = NSRect(x: 0, y: top - height, width: bounds.width, height: height)
            divider.frame = NSRect(x: 0, y: top - height - 4, width: bounds.width, height: 7)
            gridTop = top - height
        } else {
            // Collapsed: an invisible strip under the toolbar to drag the columns back down.
            folderColumns.isHidden = true
            divider.frame = NSRect(x: 0, y: top - 5, width: bounds.width, height: 5)
        }
        let grid = NSRect(x: 0, y: content.minY, width: bounds.width, height: max(0, gridTop - content.minY))
        browserView?.frame = grid
        emptyState?.frame = grid
    }

    // MARK: - Drop

    /// Everything between the toolbar and the sort bar.
    private var dropArea: NSRect {
        var area = contentRect
        area.size.height = columnsTop - area.minY
        return area
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepts = dropArea.contains(convert(sender.draggingLocation, from: nil)) && url(from: sender) != nil
        showDropHighlight(accepts)
        // Opening changes nothing about the file, so no "copy" badge where the source allows none.
        return !accepts ? [] : sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { showDropHighlight(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { showDropHighlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        showDropHighlight(false)
        guard let url = url(from: sender) else { return false }
        onDrop?(url)
        return true
    }

    private func showDropHighlight(_ shows: Bool) {
        if shows, dropHighlight.superview == nil { addSubview(dropHighlight) }
        if !shows { dropHighlight.removeFromSuperview() }
    }

    /// The first file Glimt can show. Pictures dragged out of this window's own grid don't count.
    private func url(from info: NSDraggingInfo) -> URL? {
        if let source = info.draggingSource as? NSView, source.window === window { return nil }
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objects as? [URL])?.first(where: FolderScanner.canShow)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
