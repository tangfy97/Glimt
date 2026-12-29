import AppKit

@MainActor
protocol BrowserControllerDelegate: AnyObject {
    func browser(_ browser: BrowserController, openMediaAt index: Int)
    func browser(_ browser: BrowserController, openFolder url: URL)
    func browserSelectionDidChange(_ browser: BrowserController)
    func browserContextMenu(_ browser: BrowserController) -> NSMenu?
    /// Tab or Shift-Tab: move the keyboard out of the grid. Returns false to let it go its usual way.
    func browserWantsToLeave(_ browser: BrowserController) -> Bool
    /// Return in an empty grid.
    func browserHasNothingToOpen(_ browser: BrowserController)
}

/// The thumbnail grid: subfolders first, then the folder's images and videos.
@MainActor
final class BrowserController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    weak var delegate: BrowserControllerDelegate?

    let scrollView = GridScrollView()
    let collectionView = GridCollectionView()
    private let layout = GridLayout()
    private let model: FolderModel
    private let thumbnails = ThumbnailStore.shared
    private lazy var folderIcon = NSWorkspace.shared.icon(for: .folder)

    private var pinchAnchor: (index: Int, relative: CGPoint, pointInView: CGPoint)?
    /// What the grid lists right now, folder tiles first. A copy, because the model is already in
    /// its next state when it reports a change, and the selection still refers to this one.
    private var items: [Item] = []
    private var folderCount = 0
    /// Files to select once the folder lists them again (see `reveal`).
    private var revealing: Set<String> = []

    init(model: FolderModel) {
        self.model = model
        super.init()
        layout.tileSide = CGFloat(Preferences.thumbnailSize)
        layout.showsNames = Preferences.showFileNames

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.browser = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [Palette.gridBackground]
        collectionView.register(ThumbnailCell.self, forItemWithIdentifier: ThumbnailCell.identifier)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.gridBackground
        scrollView.browser = self
    }

    // MARK: - Data

    /// Folder tiles lead the grid unless the folder columns are showing them already.
    var showsFolderTiles = true {
        didSet { if showsFolderTiles != oldValue { reload() } }
    }

    func item(at index: Int) -> Item? {
        items.indices.contains(index) ? items[index] : nil
    }

    /// Shows the model's current list. The same files stay selected wherever they are now; when
    /// they have all left (sorted away, trashed), the one picture that took their place is.
    func reload(_ change: FolderModel.Change = .reloaded) {
        let before = items
        let origin = scrollView.contentView.bounds.origin
        let moving = offsetsInFlight()
        update(change)
        guard case .reloaded = change, scrollView.contentView.bounds.origin == origin else { return }
        reflow(from: before, moving: moving)
    }

    private func update(_ change: FolderModel.Change) {
        let before = items
        let selection = collectionView.selectionIndexPaths.map(\.item).sorted().filter(before.indices.contains)
        var selected = Set(selection.map { before[$0].url.path })
        if case .renamed(let from, let to) = change, selected.remove(from.path) != nil { selected.insert(to.path) }

        let folders = showsFolderTiles ? model.folders : []
        folderCount = folders.count
        items = folders + model.media
        collectionView.reloadData()

        if select(revealing) {
            revealing = []
            return
        }
        var indices = indices(of: selected)
        if indices.isEmpty, let first = selection.first, let next = successor(of: first, in: before) { indices = [next] }
        collectionView.selectionIndexPaths = Set(indices.map { IndexPath(item: $0, section: 0) })
    }

    // MARK: - Closing the gap

    static let reflowKey = "reflow"

    /// How far each tile still is from its place, when the last change is still under way.
    private func offsetsInFlight() -> [URL: CGSize] {
        var offsets: [URL: CGSize] = [:]
        for case let cell as ThumbnailCell in collectionView.visibleItems() {
            guard let layer = cell.view.layer, layer.animation(forKey: Self.reflowKey) != nil, let url = cell.representedURL,
                  let offset = layer.presentation()?.value(forKeyPath: "transform.translation") as? NSValue else { continue }
            offsets[url] = offset.sizeValue
        }
        return offsets
    }

    /// Slides the visible tiles from where they were, so it shows which picture left (or came
    /// back) and the rest are seen to be the same ones. Only drawing: the grid is already in its
    /// final state, and another key can follow at once.
    private func reflow(from before: [Item], moving: [URL: CGSize]) {
        guard !before.isEmpty, !items.isEmpty, collectionView.window != nil, !collectionView.isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        collectionView.layoutSubtreeIfNeeded()
        let visible = collectionView.indexPathsForVisibleItems().map(\.item).sorted().filter(items.indices.contains)
        // Only the visible ones are looked up, so a huge folder costs no more than a glance.
        let shown = Set(visible.map { items[$0].url })
        var old: [URL: Int] = [:]
        for (index, item) in before.enumerated() where shown.contains(item.url) { old[item.url] = index }
        // A new sort order is a new page; following every picture across it would only be noise.
        let known = visible.compactMap { old[items[$0].url] }
        guard !known.isEmpty, zip(known, known.dropFirst()).allSatisfy(<) else { return }

        for index in visible {
            guard let layer = collectionView.item(at: IndexPath(item: index, section: 0))?.view.layer else { continue }
            let url = items[index].url
            let place = layout.frame(at: index)
            var from = CGSize.zero
            var fades = false
            if let oldIndex = old[url] {
                let origin = layout.frame(at: oldIndex).origin
                from = CGSize(width: origin.x - place.minX, height: origin.y - place.minY)
                if from.width != 0, from.height != 0 {
                    // On to another row: in from the side its neighbours come from, not across the grid.
                    from = CGSize(width: (place.width + GridMetrics.columnGap) * (oldIndex > index ? 1 : -1), height: 0)
                    fades = true
                }
            } else {
                fades = true
            }
            if let offset = moving[url] {
                from.width += offset.width
                from.height += offset.height
            }
            guard fades || from != .zero else { continue }

            let slide = CABasicAnimation(keyPath: "transform.translation")
            slide.fromValue = NSValue(size: from)
            slide.toValue = NSValue(size: .zero)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fades ? 0 : 1
            fade.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [slide, fade]
            group.duration = 0.2
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
            layer.add(group, forKey: Self.reflowKey)
        }
    }

    /// Whether tiles are sliding to new places (self-test hook).
    var isReflowing: Bool {
        collectionView.visibleItems().contains { $0.view.layer?.animation(forKey: Self.reflowKey) != nil }
    }

    private func indices(of paths: Set<String>) -> [Int] {
        paths.isEmpty ? [] : items.indices.filter { paths.contains(items[$0].url.path) }
    }

    /// The item now standing where `before[index]` was, or nil if that one is only filtered out.
    private func successor(of index: Int, in before: [Item]) -> Int? {
        let gone = before[index]
        guard !items.isEmpty, !model.contains(gone.url) else { return nil }
        let positions = Dictionary(items.enumerated().map { ($1.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        func position(_ item: Item) -> Int? { item.isMedia == gone.isMedia ? positions[item.url.path] : nil }
        return before[(index + 1)...].lazy.compactMap(position).first ?? before[..<index].reversed().lazy.compactMap(position).first
    }

    /// Selects files and brings the first into view, now or as soon as the folder lists them:
    /// undo puts files back on disk, and the rescan that finds them comes a moment later.
    func reveal(_ urls: [URL]) {
        revealing = Set(urls.map(FolderModel.path))
        guard select(revealing) else { return }
        revealing = []
        delegate?.browserSelectionDidChange(self)
    }

    /// Returns false, changing nothing, when none of the files is listed.
    private func select(_ paths: Set<String>) -> Bool {
        let indices = indices(of: paths)
        guard let first = indices.first else { return false }
        collectionView.selectionIndexPaths = Set(indices.map { IndexPath(item: $0, section: 0) })
        collectionView.layoutSubtreeIfNeeded()
        scrollToVisible(IndexPath(item: first, section: 0))
        return true
    }

    var selectedItems: [Item] {
        collectionView.selectionIndexPaths.sorted().compactMap { item(at: $0.item) }
    }

    var selectedMediaIndices: [Int] {
        collectionView.selectionIndexPaths.map { $0.item - folderCount }.filter { $0 >= 0 }.sorted()
    }

    func selectMedia(at index: Int, scroll: Bool) {
        let path = IndexPath(item: index + folderCount, section: 0)
        guard path.item < collectionView.numberOfItems(inSection: 0) else { return }
        collectionView.selectionIndexPaths = [path]
        if scroll { scrollToVisible(path) }
    }

    func selectAll() {
        collectionView.selectAll(nil)
    }

    private func scrollToVisible(_ path: IndexPath) {
        let frame = layout.frame(at: path.item)
        let visible = scrollView.contentView.bounds.insetBy(dx: 0, dy: scrollView.contentInsets.top / 2)
        if !visible.contains(frame) {
            collectionView.scrollToItems(at: [path], scrollPosition: .centeredVertically)
        }
    }

    func focus() {
        collectionView.window?.makeFirstResponder(collectionView)
    }

    /// Puts the keyboard in the grid and selects the first picture if nothing is selected.
    /// Returns false, leaving the keyboard where it was, when there is nothing to select.
    @discardableResult
    func enter() -> Bool {
        guard collectionView.numberOfItems(inSection: 0) > 0 else { return false }
        focus()
        if collectionView.selectionIndexPaths.isEmpty {
            let first = IndexPath(item: folderCount < items.count ? folderCount : 0, section: 0)
            collectionView.selectionIndexPaths = [first]
            delegate?.browserSelectionDidChange(self)
            scrollToVisible(first)
        }
        return true
    }

    /// Selection is drawn in the accent colour only while the keyboard is in the grid.
    fileprivate func focusChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let emphasized = self.collectionView.window?.firstResponder === self.collectionView
            for case let cell as ThumbnailCell in self.collectionView.visibleItems() {
                cell.tile.isEmphasized = emphasized
            }
        }
    }

    // MARK: - Transition support

    /// The on-screen rect of the media item's picture, in `view`'s coordinates.
    func imageFrame(forMedia index: Int, in view: NSView) -> NSRect? {
        let path = IndexPath(item: index + folderCount, section: 0)
        collectionView.layoutSubtreeIfNeeded()
        guard let cell = collectionView.item(at: path) as? ThumbnailCell, cell.tile.imageContents != nil else { return nil }
        let rect = view.convert(cell.tile.imageRect, from: cell.tile)
        let visible = view.convert(scrollView.contentView.bounds, from: scrollView.contentView)
        return visible.intersects(rect) ? rect : nil
    }

    func thumbnail(for url: URL) -> Thumbnail? {
        thumbnails.cached(url, pixels: pixelTier)?.thumbnail
    }

    // MARK: - Thumbnail size

    var tileSide: CGFloat {
        get { layout.tileSide }
        set { setTileSide(newValue, anchor: nil) }
    }

    static let tileRange: ClosedRange<CGFloat> = 56...480

    private var pixelTier: Int {
        ThumbnailStore.pixels(forPoints: layout.cellWidth, scale: collectionView.window?.backingScaleFactor ?? 2)
    }

    /// Changes the tile size while keeping the tile under `anchor` (a window point) still.
    func setTileSide(_ side: CGFloat, anchor windowPoint: NSPoint?) {
        let clamped = min(max(side, Self.tileRange.lowerBound), Self.tileRange.upperBound)
        guard clamped != layout.tileSide else { return }
        let tierBefore = pixelTier
        let clip = scrollView.contentView
        let pointInView = windowPoint.map { clip.convert($0, from: nil) } ?? NSPoint(x: clip.bounds.midX, y: clip.bounds.minY + 1)
        let anchor = layout.index(nearest: pointInView).map { index -> (Int, CGPoint) in
            let frame = layout.frame(at: index)
            return (index, CGPoint(x: (pointInView.x - frame.minX) / frame.width, y: (pointInView.y - frame.minY) / frame.height))
        }
        let offsetInClip = NSPoint(x: pointInView.x - clip.bounds.minX, y: pointInView.y - clip.bounds.minY)

        layout.tileSide = clamped
        layout.computeColumns()
        collectionView.setFrameSize(layout.collectionViewContentSize)
        if let (index, relative) = anchor {
            let frame = layout.frame(at: index)
            let target = NSPoint(x: frame.minX + relative.x * frame.width, y: frame.minY + relative.y * frame.height)
            var bounds = clip.bounds
            bounds.origin.y = target.y - offsetInClip.y
            clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
            scrollView.reflectScrolledClipView(clip)
        }
        if pixelTier != tierBefore { refreshVisibleThumbnails() }
    }

    func pinchEnded() {
        Preferences.thumbnailSize = Double(layout.tileSide)
        refreshVisibleThumbnails()
    }

    func applyPreferences() {
        layout.showsNames = Preferences.showFileNames
        for case let cell as ThumbnailCell in collectionView.visibleItems() {
            cell.tile.showsName = layout.showsNames
        }
    }

    func refreshVisibleThumbnails() {
        for path in collectionView.indexPathsForVisibleItems() {
            if let cell = collectionView.item(at: path) as? ThumbnailCell, let item = item(at: path.item) {
                loadThumbnail(for: item, into: cell)
            }
        }
    }

    /// Benchmark: whether every visible media tile has its thumbnail.
    var visibleThumbnailsLoaded: Bool {
        let cells = collectionView.visibleItems().compactMap { $0 as? ThumbnailCell }
        return !cells.isEmpty && cells.allSatisfy { $0.tile.imageContents != nil }
    }

    func reloadThumbnail(for url: URL) {
        thumbnails.invalidate(url)
        refreshVisibleThumbnails()
    }

    // MARK: - Data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: ThumbnailCell.identifier, for: indexPath) as! ThumbnailCell
        guard let item = item(at: indexPath.item) else { return cell }
        cell.representedURL = item.url
        // A recycled cell still shows the selection of the picture it had before.
        cell.isSelected = collectionView.selectionIndexPaths.contains(indexPath)
        cell.tile.showsName = layout.showsNames
        cell.tile.isEmphasized = collectionView.window?.firstResponder === collectionView
        cell.tile.configure(name: item.name, tags: item.tags.compactMap(FinderTags.color(for:)), duration: nil)
        if item.kind == .folder {
            cell.tile.setImage(folderIcon, aspect: 1)
        } else {
            loadThumbnail(for: item, into: cell)
        }
        return cell
    }

    private func loadThumbnail(for item: Item, into cell: ThumbnailCell) {
        guard item.kind != .folder else { return }
        let pixels = pixelTier
        let cached = thumbnails.cached(item.url, pixels: pixels)
        if let cached { show(cached.thumbnail, in: cell) }
        guard cached?.exact != true else { return }
        thumbnails.cancel(cell.token)
        cell.token = thumbnails.request(item, pixels: pixels) { [weak self, weak cell] thumbnail in
            guard let self, let cell, cell.representedURL == item.url else { return }
            cell.token = nil
            if let thumbnail { self.show(thumbnail, in: cell) } else if cached == nil { cell.tile.setUnreadable() }
        }
    }

    private func show(_ thumbnail: Thumbnail, in cell: ThumbnailCell) {
        let size = thumbnail.image.sourceSize
        cell.tile.setImage(thumbnail.image.surface, aspect: size.height > 0 ? size.width / size.height : 1)
        if let duration = thumbnail.duration { cell.tile.setDuration(duration) }
    }

    // MARK: - Delegate

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        revealing = []
        delegate?.browserSelectionDidChange(self)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        revealing = []
        delegate?.browserSelectionDidChange(self)
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        item(at: indexPath.item)?.url as NSURL?
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        guard let cell = item as? ThumbnailCell else { return }
        thumbnails.cancel(cell.token)
        cell.token = nil
    }

    // MARK: - Events from the views

    func open(at index: Int) {
        guard let item = item(at: index) else { return }
        if item.kind == .folder {
            delegate?.browser(self, openFolder: item.url)
        } else {
            delegate?.browser(self, openMediaAt: index - folderCount)
        }
    }

    func openSelection() {
        guard !items.isEmpty else {
            delegate?.browserHasNothingToOpen(self)
            return
        }
        guard let first = collectionView.selectionIndexPaths.min() else {
            if folderCount < items.count { delegate?.browser(self, openMediaAt: 0) }
            return
        }
        open(at: first.item)
    }

    func contextMenu() -> NSMenu? {
        delegate?.browserContextMenu(self)
    }

    func pinch(_ event: NSEvent) {
        setTileSide(layout.tileSide * (1 + event.magnification), anchor: event.locationInWindow)
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinchEnded() }
    }
}

final class GridScrollView: NSScrollView {
    weak var browser: BrowserController?

    override func magnify(with event: NSEvent) {
        browser?.pinch(event)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let browser {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.08
            browser.setTileSide(browser.tileSide * exp(delta), anchor: event.locationInWindow)
            return
        }
        super.scrollWheel(with: event)
    }
}

final class GridCollectionView: NSCollectionView {
    weak var browser: BrowserController?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map { Int($0.value) } ?? 0
        let opens = modifiers.isEmpty ? [0x0D, 0x03, 0x20].contains(key) // return, enter, space
            : modifiers == .command && key == NSDownArrowFunctionKey
        if opens {
            browser?.openSelection()
        } else if [0x09, 0x19].contains(key), let browser, browser.delegate?.browserWantsToLeave(browser) == true {
            return // tab, shift-tab
        } else {
            super.keyDown(with: event)
        }
    }

    override func becomeFirstResponder() -> Bool {
        defer { browser?.focusChanged() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { browser?.focusChanged() }
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            browser?.open(at: path.item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let path = indexPathForItem(at: point), !selectionIndexPaths.contains(path) {
            selectionIndexPaths = [path]
            delegate?.collectionView?(self, didSelectItemsAt: [path])
        }
        return browser?.contextMenu()
    }
}
