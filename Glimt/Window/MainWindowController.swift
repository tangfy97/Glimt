import AppKit
import Carbon.HIToolbox

/// One browsing window: the grid and the viewer over a shared folder model, the sort bar,
/// the toolbar, and every command in the menus.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    enum Mode { case browser, viewer }

    let model = FolderModel()
    let operations = FileOperations()
    private(set) lazy var browser = BrowserController(model: model)
    private(set) lazy var viewer = ViewerController(model: model)
    let inspector = InspectorController()
    let folderColumns = FolderBrowserController()

    let rootView = RootView()
    let sortBar = SortBarView()
    let emptyState = PlaceholderView()
    /// Confirmations over the grid; the viewer has its own.
    let gridHUD = HUDView()
    /// The picture VoiceOver last described, so paging speaks each one once.
    private var describedPicture: URL?
    private(set) var mode = Mode.browser
    var isTransitioning = false
    private var transitionFinisher: (@MainActor () -> Void)?
    /// Folders visited in this window, for Back and Forward (as in Finder; ⌘↑ is "up").
    var history: [URL] = []
    var historyIndex = -1
    var isNavigatingHistory = false
    var enteredFullScreenForSlideshow = false
    var searchItem: NSSearchToolbarItem?
    var filterItem: NSMenuToolbarItem?
    var screenItem: NSMenuToolbarItem?
    var sizeSlider: NSSlider?
    private var preferencesObserver: NSObjectProtocol?
    /// Folders still loading, and where Return or Tab in the columns asked to go once they have.
    private var openingCount = 0
    private var pendingEntry: FolderBrowserController.Entry?

    var onOpenedURL: ((URL) -> Void)?
    var onClose: ((MainWindowController) -> Void)?
    /// ⌘N / ⌘T: asks the app for another window or tab.
    var onNewWindow: ((MainWindowController, _ asTab: Bool) -> Void)?
    /// Benchmark / self-test hook: fires after each folder load.
    var onFolderLoaded: (() -> Void)?

    init(restoresFrame: Bool = true) {
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Glimt"
        window.titlebarSeparatorStyle = .automatic
        window.toolbarStyle = .unified
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "Glimt"
        window.minSize = NSSize(width: 480, height: 320)
        window.isReleasedWhenClosed = false
        window.contentView = rootView
        super.init(window: window)

        window.delegate = self
        window.keyHandler = { [weak self] event in self?.handleWindowKey(event) ?? false }
        if restoresFrame {
            if !window.setFrameUsingName("Main") { window.center() }
            window.setFrameAutosaveName("Main")
        }

        rootView.browserView = browser.scrollView
        rootView.viewerView = viewer.view
        rootView.sortBar = sortBar
        let slider = NSSlider(value: Double(browser.tileSide), minValue: Double(BrowserController.tileRange.lowerBound),
                              maxValue: Double(BrowserController.tileRange.upperBound), target: nil, action: nil)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.toolTip = String(localized: "Thumbnail size (or pinch the grid)")
        slider.setAccessibilityLabel(String(localized: "Thumbnail Size"))
        slider.widthAnchor.constraint(equalToConstant: 96).isActive = true
        sizeSlider = slider
        sortBar.accessory = slider
        rootView.emptyState = emptyState
        gridHUD.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(gridHUD)
        NSLayoutConstraint.activate([
            gridHUD.centerXAnchor.constraint(equalTo: browser.scrollView.centerXAnchor),
            gridHUD.bottomAnchor.constraint(equalTo: browser.scrollView.bottomAnchor, constant: -28),
        ])
        rootView.showsSortBar = Preferences.showSortBar
        rootView.folderColumns = folderColumns.view
        rootView.divider = FolderBrowserDivider()
        rootView.showsFolderColumns = Preferences.showsFolderColumns
        rootView.folderColumnsHeight = CGFloat(Preferences.folderColumnsHeight)
        rootView.onDrop = { [weak self] url in self?.open(url) }
        rootView.onFolderColumnsChanged = { [weak self] in self?.folderColumnsChanged() }
        browser.showsFolderTiles = !Preferences.showsFolderColumns
        folderColumns.onOpen = { [weak self] url in
            guard let self, url.standardizedFileURL.path != self.model.folder?.standardizedFileURL.path else { return }
            // The keyboard stays in the columns, so ↑ and ↓ go on to the next folder.
            self.open(url, focus: .unchanged)
        }
        folderColumns.onEnter = { [weak self] entry in self?.enter(entry) }
        viewer.view.isHidden = true
        emptyState.show(.welcome)
        emptyState.onOpen = { [weak self] url in self?.open(url) }
        emptyState.onClearFilter = { [weak self] in
            guard let self else { return }
            self.searchItem?.searchField.stringValue = ""
            self.model.searchText = ""
            self.model.kindFilter = .all
            self.model.tagFilter = nil
            self.browser.focus()
        }
        // Shift-Tab before the first button, Tab after the last.
        emptyState.onLeave = { [weak self] in
            guard let self else { return }
            if self.rootView.showsFolderColumns { self.folderColumns.focus() } else { self.browser.focus() }
        }
        emptyState.onAllowAccess = { [weak self] folder in
            guard let self else { return }
            Task { _ = await FolderAccess.request(folder, attachedTo: self.window) }
        }

        sizeSlider?.target = self
        sizeSlider?.action = #selector(thumbnailSliderChanged(_:))
        browser.delegate = self
        viewer.delegate = self
        sortBar.delegate = self
        operations.model = model
        operations.onError = { [weak self] message in self?.showAlert(message) }
        operations.onFinished = { [weak self] outcome in self?.operationFinished(outcome) }
        operations.onContentsChanged = { [weak self] url in
            self?.browser.reloadThumbnail(for: url)
            self?.viewer.invalidate(url)
            self?.inspector.refresh()
        }
        model.observe { [weak self] change in self?.modelChanged(change) }

        let toolbar = NSToolbar(identifier: "Main.v2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar

        // Posted on whichever thread changed a default. ImageIO's RAW plugin registers its own
        // defaults on a decode thread the first time it reads a RAW file, so hop to the main thread.
        preferencesObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferencesChanged() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(folderAccessChanged), name: .folderAccessDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateScreenItem), name: .screenOutputDidChange, object: nil)
        updateChrome()
        window.initialFirstResponder = browser.collectionView
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Opening

    /// Where the keyboard goes once a folder has opened.
    enum Focus {
        case grid
        /// Leave it where it is: in the folder columns, when the user picked the folder there.
        case unchanged
    }

    /// Opens a folder in the grid, or an image straight in the viewer with its folder behind it.
    /// `subfolder` is the folder come from, to select when the grid shows folder tiles.
    func open(_ url: URL, focus: Focus = .grid, selecting subfolder: URL? = nil) {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        let folder = isDirectory ? url : url.deletingLastPathComponent()
        FolderAccess.remember(folder)
        onOpenedURL?(url)
        Preferences.noteRecent(url)
        if !isNavigatingHistory, history.indices.contains(historyIndex) ? history[historyIndex].standardizedFileURL != folder.standardizedFileURL : true {
            history = Array(history.prefix(historyIndex + 1)) + [folder]
            historyIndex = history.count - 1
        }
        if mode == .viewer { closeViewer(animated: false) }
        searchItem?.searchField.stringValue = ""
        model.searchText = ""
        window?.representedURL = folder
        openingCount += 1
        Task {
            await model.load(folder)
            openingCount -= 1
            if !isDirectory, let index = model.media.firstIndex(where: { $0.url.lastPathComponent == url.lastPathComponent }) {
                openViewer(at: index, animated: false)
            } else {
                browser.collectionView.scroll(.zero)
                // With the folder columns showing there are no tiles; the columns mark it instead.
                if let subfolder, browser.showsFolderTiles { browser.reveal([subfolder]) }
                if let entry = pendingEntry, openingCount == 0 {
                    pendingEntry = nil
                    perform(entry)
                } else if focus == .grid {
                    browser.focus()
                }
            }
            onFolderLoaded?()
        }
    }

    /// Return or Tab in the folder columns, carried out once the folder the columns show has loaded.
    func enter(_ entry: FolderBrowserController.Entry) {
        guard mode == .browser else { return }
        if openingCount > 0 {
            pendingEntry = entry
        } else {
            perform(entry)
        }
    }

    private func perform(_ entry: FolderBrowserController.Entry) {
        switch entry {
        // The picture last viewed here if it is still selected, else the first.
        case .viewer: browser.openSelection()
        case .grid: if !browser.enter() { emptyState.focus() }
        }
    }

    func modelChanged(_ change: FolderModel.Change) {
        let emptyStateHadFocus = emptyState.hasFocus
        browser.reload(change)
        if !model.isLoading, let folder = model.folder, !model.includesSubfolders {
            folderColumns.reveal(folder, subfolders: model.subfolderURLs)
        }
        if model.isLoading {
            emptyState.show(.loading(folder: model.folder?.lastPathComponent ?? ""))
        } else if model.folder == nil {
            emptyState.show(.welcome)
        } else if (model.folders.isEmpty || !browser.showsFolderTiles) && model.media.isEmpty {
            if let folder = model.folder, !FolderAccess.canRead(folder) {
                emptyState.show(.needsAccess(folder: folder))
            } else {
                emptyState.show(model.isFiltered ? .noMatches : .noImages(folder: model.folder?.lastPathComponent ?? ""))
            }
        } else {
            emptyState.hide()
        }
        // The button that had the keyboard is gone, usually because it did its work.
        if emptyStateHadFocus, !emptyState.hasFocus { browser.focus() }
        if mode == .browser { inspector.update(browser.selectedItems.first) }
        updateChrome()
    }

    /// Reads the open folder again if it was the one waiting for permission.
    @objc private func folderAccessChanged() {
        guard let folder = model.folder, model.media.isEmpty, model.folders.isEmpty, FolderAccess.canRead(folder) else { return }
        Task { await model.load(folder) }
    }

    // MARK: - Mode switching

    func openViewer(at index: Int, animated: Bool) {
        finishTransition()
        guard model.media.indices.contains(index) else { return }
        let item = model.media[index]
        let thumbnail = browser.thumbnail(for: item.url)
        let start = animated ? browser.imageFrame(forMedia: index, in: rootView) : nil
        mode = .viewer
        rootView.isViewerMode = true
        viewer.view.isHidden = false
        viewer.show(index: index, seed: thumbnail)
        updateChrome()
        hintAtOtherScreen()

        guard let start, let thumbnail else {
            browser.scrollView.isHidden = true
            return
        }
        let end = rootView.convert(viewer.view.fitRect(for: thumbnail.image.sourceSize), from: viewer.view)
        runTransition(contents: thumbnail.image.surface, from: start, to: end, appearing: true) { [weak self] in
            self?.browser.scrollView.isHidden = true
        }
    }

    func closeViewer(animated: Bool) {
        finishTransition()
        guard mode == .viewer else { return }
        let index = viewer.index
        let fitted = viewer.view.fittedImage
        mode = .browser
        rootView.isViewerMode = false
        rootView.layoutSubtreeIfNeeded()
        browser.scrollView.isHidden = false
        browser.selectMedia(at: index, scroll: true)
        // Back to the folder columns when they show, so ↓ moves on to the next folder; the grid
        // keeps the picture just viewed selected.
        if rootView.showsFolderColumns { folderColumns.focus() } else { browser.focus() }
        let end = animated ? browser.imageFrame(forMedia: index, in: rootView) : nil
        viewer.deactivate()
        updateChrome()

        guard let fitted, let end else {
            viewer.view.isHidden = true
            return
        }
        let start = rootView.convert(fitted.rect, from: viewer.view)
        runTransition(contents: fitted.contents, from: start, to: end, appearing: false) { [weak self] in
            self?.viewer.view.isHidden = true
        }
    }

    /// The picture flies between its grid tile and its fitted place in the viewer while the
    /// viewer's backdrop fades. The flying layer starts from the bitmap already on screen,
    /// so the first frame is immediate. Closing is quicker than opening, and a key pressed
    /// mid-flight finishes the flight at once (`finishTransition`) instead of being dropped:
    /// in a culling session this runs hundreds of times.
    private func runTransition(contents: Any, from start: NSRect, to end: NSRect, appearing: Bool, completion: @escaping @MainActor () -> Void) {
        guard let rootLayer = rootView.layer else { return completion() }
        isTransitioning = true
        var flyer: CALayer?
        var finished = false
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, !finished else { return }
            finished = true
            self.transitionFinisher = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flyer?.removeAllAnimations()
            flyer?.removeFromSuperlayer()
            self.viewer.view.layer?.removeAllAnimations()
            self.viewer.view.setContentHidden(false)
            self.viewer.view.alphaValue = 1
            CATransaction.commit()
            completion()
            self.isTransitioning = false
        }
        transitionFinisher = finish

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // Reduce Motion: a short cross-fade instead of the flight.
            viewer.view.alphaValue = appearing ? 0 : 1
            NSAnimationContext.runAnimationGroup { context in
                context.duration = appearing ? 0.18 : 0.12
                viewer.view.animator().alphaValue = appearing ? 1 : 0
            } completionHandler: {
                MainActor.assumeIsolated { finish() }
            }
            return
        }
        let layer = CALayer()
        layer.contents = contents
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.zPosition = 1000
        layer.actions = ["contents": NSNull()]
        flyer = layer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = start
        rootLayer.addSublayer(layer)
        viewer.view.setContentHidden(true)
        viewer.view.alphaValue = appearing ? 0 : 1
        CATransaction.commit()

        let duration = appearing ? 0.3 : 0.2
        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = timing
            viewer.view.animator().alphaValue = appearing ? 1 : 0
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(timing)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { finish() }
        }
        layer.frame = end
        CATransaction.commit()
    }

    /// Ends a running grid/viewer transition in its final state.
    func finishTransition() {
        transitionFinisher?()
    }

    /// A short confirmation where the user is looking, also read out by VoiceOver.
    func confirm(_ text: String) {
        if mode == .viewer { viewer.view.flashMessage(text) } else { gridHUD.flash(text, announce: true) }
    }

    /// Says what really happened to the files, and after undo or redo shows them.
    private func operationFinished(_ outcome: FileOperations.Outcome) {
        switch outcome {
        case .moved(let count, let folder):
            let name = folder.lastPathComponent
            confirm(count == 1 ? String(localized: "Moved to \(name)") : String(localized: "\(count) moved to \(name)"))
        case .copied(let count, let folder):
            let name = folder.lastPathComponent
            confirm(count == 1 ? String(localized: "Copied to \(name)") : String(localized: "\(count) copied to \(name)"))
        case .trashed(let count):
            confirm(count == 1 ? String(localized: "Moved to the Trash") : String(localized: "\(count) moved to the Trash"))
        case .alreadyIn(let folder):
            confirm(String(localized: "Already in \(folder.lastPathComponent)"))
        case .undone(let action, let files):
            reveal(files)
            confirm(String(localized: "Undid \(action)"))
        case .redone(let action, let files):
            reveal(files)
            confirm(String(localized: "Redid \(action)"))
        }
    }

    private func reveal(_ files: [URL]) {
        if mode == .viewer {
            files.first.map(viewer.reveal)
        } else {
            browser.reveal(files)
        }
    }

    func updateChrome() {
        guard let window else { return }
        switch mode {
        case .browser:
            describedPicture = nil
            window.title = model.folder?.lastPathComponent ?? "Glimt"
            if model.isLoading {
                window.subtitle = String(localized: "Loading…")
            } else if model.folder != nil {
                var parts = [String(localized: "\(model.media.count) items")]
                if model.isFiltered { parts.append(String(localized: "filtered")) }
                if model.includesSubfolders { parts.append(String(localized: "with subfolders")) }
                let selected = browser.selectedItems.filter(\.isMedia)
                if selected.count > 1 {
                    let bytes = Int64(selected.reduce(0) { $0 + $1.fileSize })
                    parts.append(String(localized: "\(selected.count) selected, \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"))
                }
                window.subtitle = parts.joined(separator: "  ·  ")
            } else {
                window.subtitle = ""
            }
        case .viewer:
            guard let item = viewer.currentItem else { return }
            window.title = item.name
            var subtitle = "\(viewer.index + 1) / \(viewer.items.count)"
            if let shown = viewer.shown, shown.url == item.url {
                subtitle += "  ·  \(Int(shown.sourceSize.width)) × \(Int(shown.sourceSize.height))"
            }
            window.subtitle = subtitle
            let description = "\(item.name), \(viewer.index + 1) / \(viewer.items.count)"
            viewer.view.setPictureDescription(description)
            if describedPicture != item.url {
                describedPicture = item.url
                if NSWorkspace.shared.isVoiceOverEnabled {
                    NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                        .announcement: description, .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
                }
            }
        }
        sizeSlider?.doubleValue = Double(browser.tileSide)
        // The welcome page has no thumbnails to size, and says what the number keys do itself.
        sizeSlider?.isHidden = mode != .browser || model.folder == nil
        sortBar.showsHint = model.folder != nil
        updateFilterItem()
    }

    // MARK: - Keys that bypass the menus

    /// Number keys sort (⇧ copies, ⌥ chooses the folder). Handled before the menus so they
    /// work identically in the grid and the viewer, and never while typing in a text field.
    private func handleWindowKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !(window?.firstResponder is NSText) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !modifiers.contains(.command), !modifiers.contains(.control) else { return false }
        let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        guard let slot = digitKeys.firstIndex(of: Int(event.keyCode)) else { return false }
        if modifiers.contains(.option) {
            if event.isARepeat { return true }
            chooseTarget(slot)
        } else if mode == .browser, folderColumns.hasFocus {
            // In the columns digits are part of a folder's name ("2024"), typed to jump to it.
            return false
        } else if !event.isARepeat {
            sort(to: slot, copy: modifiers.contains(.shift) != Preferences.numberKeysCopy)
        }
        return true
    }

    @objc override func selectAll(_ sender: Any?) {
        if mode == .browser { browser.selectAll() }
    }

    // MARK: - Window delegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        operations.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        preferencesObserver.map(NotificationCenter.default.removeObserver)
        ScreenOutput.shared.forget(self)
        viewer.deactivate()
        onClose?(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        hintAtOtherScreen()
        // Only the top folder is watched; with subfolders included, catch up on return.
        if model.includesSubfolders { model.scheduleRefresh() }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        viewer.view.usesFullScreenBackground = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        viewer.view.usesFullScreenBackground = false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        enteredFullScreenForSlideshow = false
    }

    func windowDidChangeScreen(_ notification: Notification) {
        // Moved onto that screen itself, where the picture would cover it.
        if ScreenOutput.shared.isShowing(self), window?.screen?.displayID == ScreenOutput.shared.displayID { ScreenOutput.shared.stop() }
        if mode == .viewer { viewer.reloadCurrent() }
    }
}
