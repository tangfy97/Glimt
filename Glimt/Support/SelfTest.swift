import AppKit
import ImageIO
import UniformTypeIdentifiers

/// End-to-end check of every file operation and its undo/redo, against real files in a
/// temporary folder. Run with `GLIMT_SELFTEST=1`; prints PASS/FAIL lines and quits with
/// a non-zero status on failure.
@MainActor
final class SelfTest {
    private let window: MainWindowController
    private var failures = 0
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("GlimtSelfTest-\(UUID().uuidString)")
    private var photos: URL { root.appendingPathComponent("photos") }
    private var keep: URL { root.appendingPathComponent("keep") }

    init?(window: MainWindowController) {
        guard ProcessInfo.processInfo.environment["GLIMT_SELFTEST"] != nil else { return nil }
        self.window = window
    }

    func start() {
        Task {
            await run()
            try? FileManager.default.removeItem(at: root)
            print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILED (\(failures))")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private func run() async {
        let operations = window.operations
        let undo = operations.undoManager
        undo.groupsByEvent = false
        func step(_ work: () -> Void) {
            undo.beginUndoGrouping()
            work()
            undo.endUndoGrouping()
        }

        do {
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            for name in ["a.jpg", "b.jpg", "c.jpg"] {
                // b.jpg is large enough to pan in both directions once zoomed in.
                try writeImage(photos.appendingPathComponent(name), scale: name == "b.jpg" ? 10 : 1)
            }
        } catch {
            check("set up fixtures", false)
            return
        }

        window.open(photos)
        await until("folder loads with 3 images") { self.window.model.media.count == 3 }

        // ImageIO's RAW plugin registers defaults on a decode thread; that must not crash the window.
        await Task.detached { UserDefaults.standard.register(defaults: ["GlimtSelfTestBackgroundDefault": true]) }.value
        await until("a default registered off the main thread is handled") { UserDefaults.standard.bool(forKey: "GlimtSelfTestBackgroundDefault") }

        let a = photos.appendingPathComponent("a.jpg")
        let b = photos.appendingPathComponent("b.jpg")
        let c = photos.appendingPathComponent("c.jpg")
        let keptA = keep.appendingPathComponent("a.jpg")

        step { operations.move([a], into: keep) }
        check("move updates the model immediately", window.model.media.count == 2)
        await until("move puts the file in the target") { self.exists(keptA) && !self.exists(a) }
        undo.undo()
        await until("undo move brings it back") { self.exists(a) && !self.exists(keptA) }
        undo.redo()
        await until("redo move sends it again") { self.exists(keptA) && !self.exists(a) }
        undo.undo()
        await until("undo again") { self.exists(a) }

        step { operations.copy([a], into: keep) }
        await until("copy leaves the original") { self.exists(keptA) && self.exists(a) }
        undo.undo()
        await until("undo copy removes the copy") { !self.exists(keptA) && self.exists(a) }

        step { operations.trash([b]) }
        await until("trash removes the file") { !self.exists(b) }
        undo.undo()
        await until("undo trash restores it") { self.exists(b) }

        step { operations.rename(c, to: "renamed.jpg") }
        let renamed = photos.appendingPathComponent("renamed.jpg")
        await until("rename") { self.exists(renamed) && !self.exists(c) }
        check("rename keeps the item in the model", window.model.media.contains { $0.url == renamed })
        undo.undo()
        await until("undo rename") { self.exists(c) && !self.exists(renamed) }

        step { operations.transform([a], .rotateRight) }
        await until("rotate right sets EXIF orientation 6") { self.orientation(a) == 6 }
        check("rotation keeps the pixels untouched (same size)", pixelSize(a) == CGSize(width: 64, height: 48))
        undo.undo()
        await until("undo rotate restores orientation 1") { self.orientation(a) == 1 }
        step { operations.transform([a], .flipHorizontal) }
        await until("flip horizontal sets orientation 2") { self.orientation(a) == 2 }
        step { operations.transform([a], .rotateRight) }
        await until("then rotate right gives orientation 7") { self.orientation(a) == 7 }
        undo.undo()
        undo.undo()
        await until("undo both restores orientation 1") { self.orientation(a) == 1 }
        check("orientation math: 180° from 6 is 8", ImageRotator.orientation(after: .rotate180, from: 6) == 8)
        check("orientation math: flip vertical from 1 is 4", ImageRotator.orientation(after: .flipVertical, from: 1) == 4)

        await until("model has settled") { self.window.model.item(for: a) != nil }
        let red = FinderTags.all.first?.name ?? "Red"
        step { operations.toggleTag(red, on: [a]) }
        check("tag is written", tags(a).contains(red))
        undo.undo()
        check("undo tag removes it", !tags(a).contains(red))

        window.model.searchText = "b"
        check("search filters by name", window.model.media.map(\.name) == ["b.jpg"])
        window.model.searchText = ""
        check("clearing search shows all", window.model.media.count == 3)

        // RAW+JPEG pairs and sidecars travel together.
        let pairJPEG = photos.appendingPathComponent("pair.jpg")
        let pairPNG = photos.appendingPathComponent("pair.png")
        let sidecar = photos.appendingPathComponent("pair.xmp")
        try? writeImage(pairJPEG)
        try? writeImage(pairPNG)
        try? Data("<x:xmpmeta/>".utf8).write(to: sidecar)
        window.model.scheduleRefresh()
        await until("pair appears in the model") { self.window.model.item(for: pairPNG) != nil }
        step { operations.move([pairJPEG], into: keep) }
        await until("moving one file of a pair moves its partner and sidecar") {
            self.exists(self.keep.appendingPathComponent("pair.jpg")) && self.exists(self.keep.appendingPathComponent("pair.png"))
                && self.exists(self.keep.appendingPathComponent("pair.xmp")) && !self.exists(pairPNG)
        }
        undo.undo()
        await until("undo brings the whole pair back") { self.exists(pairJPEG) && self.exists(pairPNG) && self.exists(sidecar) }

        // Subfolders.
        let nested = photos.appendingPathComponent("nested/deeper")
        try? FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try? writeImage(nested.appendingPathComponent("deep.jpg"))
        window.model.includesSubfolders = true
        await until("include subfolders finds nested images") { self.window.model.media.contains { $0.name == "deep.jpg" } }
        check("include subfolders hides folder tiles", window.model.folders.isEmpty)
        window.model.includesSubfolders = false
        await until("turning it off goes back to this folder only") { !self.window.model.media.contains { $0.name == "deep.jpg" } && !self.window.model.folders.isEmpty }

        // Folder columns follow whatever folder is open, and the grid drops its folder tiles.
        await until("folder columns show the open folder") { self.samePath(self.window.folderColumns.selectedURL, self.photos) }
        check("grid hides folder tiles while columns show", !window.browser.showsFolderTiles || !Preferences.showsFolderColumns)
        window.open(photos.appendingPathComponent("nested"))
        await until("opening a subfolder moves the columns") { self.samePath(self.window.folderColumns.selectedURL, self.photos.appendingPathComponent("nested")) }
        window.openEnclosingFolder(nil)
        await until("enclosing folder moves them back") { self.samePath(self.window.folderColumns.selectedURL, self.photos) }
        window.folderColumns.onOpen?(photos.appendingPathComponent("nested"))
        await until("picking a folder in the columns opens it in the grid") { self.samePath(self.window.model.folder, self.photos.appendingPathComponent("nested")) }
        // Keyboard: ← goes to the parent folder, → into its first subfolder.
        await until("columns reach the subfolder before keys") { self.samePath(self.window.folderColumns.selectedURL, self.photos.appendingPathComponent("nested")) }
        if let table = window.folderColumns.currentTable {
            window.window?.makeFirstResponder(table)
            table.keyDown(with: key(NSLeftArrowFunctionKey))
            await until("← in the columns opens the parent folder") { self.samePath(self.window.model.folder, self.photos) }
            window.folderColumns.currentTable?.keyDown(with: key(NSRightArrowFunctionKey))
            await until("→ opens its first subfolder") { self.samePath(self.window.model.folder, self.photos.appendingPathComponent("nested")) }
        } else {
            check("columns have a current table", false)
        }

        window.goBack(nil)
        await until("Back returns to the previous folder") { self.samePath(self.window.model.folder, self.photos) }
        window.goForward(nil)
        await until("Forward goes to the subfolder again") { self.samePath(self.window.model.folder, self.photos.appendingPathComponent("nested")) }

        // The keyboard stays in the columns while the grid follows, so ↑ and ↓ reach the next folder.
        await until("columns follow Forward") { self.samePath(self.window.folderColumns.selectedURL, self.photos.appendingPathComponent("nested")) }
        window.folderColumns.focus()
        window.folderColumns.currentTable?.keyDown(with: key(NSLeftArrowFunctionKey))
        await until("← opens the parent folder") { self.samePath(self.window.model.folder, self.photos) }
        check("the columns keep the keyboard once the folder opens", window.folderColumns.hasFocus)
        window.folderColumns.currentTable?.keyDown(with: key(NSUpArrowFunctionKey))
        await until("↑ opens the folder above") { self.samePath(self.window.model.folder, self.keep) }
        check("…and the keyboard is still in the columns", window.folderColumns.hasFocus)
        window.folderColumns.currentTable?.keyDown(with: key(NSDownArrowFunctionKey))
        await until("↓ opens the folder below") { self.samePath(self.window.model.folder, self.photos) }
        // The culling loop: Return views the folder, Esc comes back to the columns, ↑ moves on.
        window.folderColumns.currentTable?.keyDown(with: key(0x0D))
        await until("Return in the columns views the first picture") {
            self.window.mode == .viewer && !self.window.isTransitioning && self.window.viewer.index == 0
        }
        window.viewer.view.keyDown(with: key(0x1B))
        await until("Esc gives the keyboard back to the columns") {
            self.window.mode == .browser && !self.window.isTransitioning && self.window.folderColumns.hasFocus
        }
        window.folderColumns.currentTable?.keyDown(with: key(NSUpArrowFunctionKey))
        await until("…so ↑ goes straight on to the next folder") { self.samePath(self.window.model.folder, self.keep) }
        window.folderColumns.currentTable?.keyDown(with: key(NSDownArrowFunctionKey))
        await until("and ↓ back") { self.samePath(self.window.model.folder, self.photos) }
        window.folderColumns.currentTable?.keyDown(with: key(0x09))
        await until("Tab moves the keyboard into the grid") {
            self.window.window?.firstResponder === self.window.browser.collectionView && !self.window.browser.collectionView.selectionIndexPaths.isEmpty
        }
        window.browser.collectionView.keyDown(with: key(0x09))
        await until("Tab moves it back to the columns") { self.window.folderColumns.hasFocus }
        window.open(photos)
        await until("back in photos") { self.samePath(self.window.model.folder, self.photos) && self.window.model.media.count >= 3 }

        await runInteraction(step: step)

        window.model.sortKey = .kind
        check("sort by kind puts JPEG before PNG", window.model.media.map(\.name).firstIndex(of: "a.jpg")! < window.model.media.map(\.name).firstIndex(of: "pair.png")!)
        window.model.sortKey = .name
    }

    /// Selection, confirmations' facts and the viewer's keys and mouse, on the window itself.
    private func runInteraction(step: (() -> Void) -> Void) async {
        let operations = window.operations
        let undo = operations.undoManager
        let grid = window.browser
        func selected() -> [String] { grid.selectedItems.map(\.name) }
        func select(_ names: String...) {
            let paths = names.compactMap { name in window.model.media.firstIndex { $0.name == name } }
            grid.collectionView.selectionIndexPaths = Set(paths.map { IndexPath(item: $0, section: 0) })
        }
        var outcomes: [FileOperations.Outcome] = []
        let handler = operations.onFinished
        operations.onFinished = { outcomes.append($0); handler?($0) }
        let (sortKey, ascending) = (window.model.sortKey, window.model.ascending)
        window.model.sortKey = .name
        window.model.ascending = true
        defer {
            operations.onFinished = handler
            window.model.sortKey = sortKey
            window.model.ascending = ascending
        }

        // ⌘↑ with the columns showing: the folder come from is marked there, not as a grid index.
        let nested = photos.appendingPathComponent("nested")
        select("a.jpg", "b.jpg", "c.jpg")
        grid.collectionView.layoutSubtreeIfNeeded()
        window.open(nested)
        await until("nested opens") { self.samePath(self.window.model.folder, nested) && !self.window.model.isLoading }
        window.openEnclosingFolder(nil)
        await until("⌘↑ opens the parent") { self.samePath(self.window.model.folder, self.photos) && self.window.model.media.count >= 3 }
        try? await Task.sleep(for: .milliseconds(150))
        check("⌘↑ selects no unrelated picture", selected().isEmpty)
        check("…and none looks selected", !grid.collectionView.visibleItems().contains { $0.isSelected })

        select("b.jpg", "c.jpg")
        window.model.ascending.toggle()
        check("reversing the order keeps the same pictures selected", Set(selected()) == ["b.jpg", "c.jpg"])
        window.model.ascending.toggle()

        select("a.jpg", "b.jpg")
        step { operations.move(window.targetURLs(), into: keep) }
        check("after moving two, only the next picture is selected", selected() == ["c.jpg"])
        check("the rest slide into place", grid.isReflowing || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        await until("the move reports both files") { outcomes.last == .moved(2, to: self.keep) }
        undo.undo()
        await until("undo selects the two that came back") { Set(selected()) == ["a.jpg", "b.jpg"] }
        await until("tiles come to rest") { !grid.isReflowing }

        let broken = photos.appendingPathComponent("broken.jpg")
        try? Data("not a picture".utf8).write(to: broken)
        func brokenTile() -> ThumbnailTileView? {
            grid.collectionView.visibleItems().lazy.compactMap { $0 as? ThumbnailCell }.first { $0.representedURL?.lastPathComponent == "broken.jpg" }?.tile
        }
        await until("a file that can’t be read says so in the grid") { brokenTile()?.isUnreadable == true }
        try? FileManager.default.removeItem(at: broken)
        await until("…and leaves with the file") { !self.window.model.media.contains { $0.name == "broken.jpg" } }

        window.model.kindFilter = .videos
        let filtered = window.filterItem?.image
        window.model.kindFilter = .all
        check("the toolbar shows that a filter is on", filtered != nil && filtered !== window.filterItem?.image)
        select("a.jpg")
        operations.move(window.targetURLs(), into: photos)
        check("moving a file to its own folder says so", outcomes.last == .alreadyIn(photos))

        // Digits in the columns are typing, not sorting.
        // Nothing is selected here, so a digit that did sort would only beep.
        grid.collectionView.deselectAll(nil)
        let count = window.model.media.count
        let keyHandler = (window.window as? MainWindow)?.keyHandler
        window.folderColumns.focus()
        check("a digit in the folder columns is left to them", keyHandler?(digit(2)) == false)

        // Viewer: undo comes back to the picture, Esc closes the shortcuts first, mouse zoom and pan.
        select("b.jpg")
        window.openViewer(at: window.model.media.firstIndex { $0.name == "b.jpg" } ?? 0, animated: false)
        step { operations.move(window.targetURLs(), into: keep) }
        check("sorting in the viewer goes on to the next picture", window.viewer.currentItem?.name == "c.jpg")
        undo.undo()
        await until("undo in the viewer goes back to the picture") { self.window.viewer.currentItem?.name == "b.jpg" }

        let view = window.viewer.view
        await until("the picture shows") { view.hasImage }
        view.keyDown(with: key(0x3F))
        view.keyDown(with: key(0x1B))
        check("Esc closes the shortcuts and stays in the viewer", !view.isShowingShortcuts && window.mode == .viewer)
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        view.zoom(by: 400, animated: false)
        check("zoomed in", !view.isFitMode)
        let before = view.visibleImageRect
        check("a zoomed picture can be dragged", view.beginDrag(at: center))
        view.drag(to: NSPoint(x: center.x + 40, y: center.y - 30))
        let after = view.visibleImageRect
        check("…and follows the pointer", after.minX < before.minX && after.minY > before.minY)
        view.toggleCloseUp(at: center)
        await until("double-click goes back to the whole picture") { view.isFitMode }
        check("nothing to drag then", !view.beginDrag(at: center))
        view.toggleCloseUp(at: center)
        await until("double-click zooms in") { !view.isFitMode }
        check("the viewer has a context menu", window.viewerControllerContextMenu(window.viewer)?.items.isEmpty == false)
        window.closeViewer(animated: false)

        await runOtherScreen()

        // An empty state's button answers Return.
        window.model.searchText = "no such picture"
        grid.focus()
        grid.collectionView.keyDown(with: key(0x0D))
        check("Return on “Nothing matches” clears the search", window.model.searchText.isEmpty && window.model.media.count == count)
    }

    /// Show on Another Screen: on a second screen if there is one, else briefly over this one.
    private func runOtherScreen() async {
        let output = ScreenOutput.shared
        let others = ScreenOutput.screens(besides: window.window)
        check("the window’s own screen is not offered", !others.contains { $0.displayID == window.window?.screen?.displayID })
        let menu = MainMenu.screenMenu()
        DynamicMenus.shared.menuNeedsUpdate(menu)
        let listed = menu.items.compactMap { $0.representedObject as? CGDirectDisplayID }
        check("…nor in the menu", !listed.contains { $0 == window.window?.screen?.displayID })
        guard let screen = others.first ?? window.window?.screen else { return check("there is a screen", false) }
        window.show(screen)
        check("Show on Another Screen opens the viewer from the grid", window.mode == .viewer)
        check("…and covers the other screen", output.isShowing(window) && output.outputFrame == screen.frame)
        let view = window.viewer.view
        window.viewer.navigate(.first)
        await until("the other screen shows the picture") { view.hasImage && output.pictureView.pictureFrame != nil }
        while window.viewer.currentItem?.name != "b.jpg", window.viewer.index + 1 < window.viewer.items.count { window.viewer.navigate(.next) }
        await until("the other screen follows a page turn") {
            self.window.viewer.shown?.url.lastPathComponent == "b.jpg" && output.pictureView.pictureFrame.map { abs($0.width / $0.height - 640.0 / 480) < 0.01 } == true
        }
        let whole = output.pictureView.pictureFrame ?? .zero
        view.zoom(by: 4, animated: false)
        check("the other screen follows the zoom", (output.pictureView.pictureFrame?.width ?? 0) > whole.width * 1.5)
        view.zoomToFit(animated: false)
        check("…and back", output.pictureView.pictureFrame.map { abs($0.width - whole.width) < 1 } == true)
        output.stop()
        let hinted = Preferences.hintedScreens
        Preferences.hintedScreens = []
        window.window?.makeKeyAndOrderFront(nil)
        window.hintAtOtherScreen()
        check("a connected screen is mentioned once", Preferences.hintedScreens == (others.first.map { [$0.localizedName] } ?? []))
        Preferences.hintedScreens = hinted
        window.show(screen)
        window.closeViewer(animated: false)
        check("the picture stays on the other screen in the grid", output.pictureView.pictureFrame != nil)
        window.stopShowing(nil)
        check("Stop Showing clears the screen", !output.isShowing(window) && output.outputFrame == nil)
    }

    // MARK: - Helpers

    private func digit(_ number: Int) -> NSEvent {
        let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                windowNumber: window.window?.windowNumber ?? 0, context: nil, characters: "\(number)",
                                charactersIgnoringModifiers: "\(number)", isARepeat: false, keyCode: codes[number - 1])!
    }

    private func check(_ name: String, _ passed: Bool) {
        if !passed { failures += 1 }
        print((passed ? "PASS  " : "FAIL  ") + name)
    }

    private func until(_ name: String, timeout: Double = 4, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(name, condition())
    }

    private func key(_ functionKey: Int) -> NSEvent {
        let character = String(Character(UnicodeScalar(UInt16(functionKey))!))
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                                windowNumber: window.window?.windowNumber ?? 0, context: nil, characters: character,
                                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)!
    }

    private func samePath(_ a: URL?, _ b: URL) -> Bool {
        guard let a else { return false }
        return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func orientation(_ url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return -1 }
        return (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    }

    private func pixelSize(_ url: URL) -> CGSize {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return .zero }
        return CGSize(width: width, height: height)
    }

    private func tags(_ url: URL) -> [String] {
        // A fresh URL: resource values are cached per URL object.
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    private func writeImage(_ url: URL, scale: Int = 1) throws {
        let context = CGContext(data: nil, width: 64 * scale, height: 48 * scale, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.3, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64 * scale, height: 48 * scale))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
