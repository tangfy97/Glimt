import AppKit
import SwiftUI

/// Strictly neutral greys. A tinted surround shifts how the eye reads a photo's white balance,
/// so a viewer must not have one; the grid uses the system's own content background so it
/// meets the toolbar and status bar materials without a seam.
enum Palette {
    static let gridBackground = NSColor.controlBackgroundColor
    /// The folder columns: one step greyer than the content, so navigation and pictures read
    /// as two surfaces without a heavy rule between them.
    static let navigationBackground = adaptive(light: (0.955, 0.955, 0.955), dark: (0.155, 0.155, 0.155))
    static let viewerBackground = adaptive(light: (0.925, 0.925, 0.925), dark: (0.075, 0.075, 0.075))
    static let fullScreenBackground = NSColor.black
    /// Quieter text that still reads at 4.5:1. In light mode `secondaryLabelColor` is 3.95:1 on
    /// white, too faint for 11–13 pt names, keys and paths; this grey is 5.7:1 on white and 4.8:1
    /// on the palest bar material. Dark mode keeps the system colour (5.9:1), and Increase
    /// Contrast gets full label colour.
    static let secondaryText = NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        if match == .aqua { return NSColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1) }
        if match == .darkAqua { return .secondaryLabelColor }
        return .labelColor
    }

    // MARK: Accent
    //
    // One colour besides the greys: the icon's yellow light, for what is chosen. Yellow is far too
    // pale for text or thin lines on white, so in light mode those are a deep ochre (at least
    // 5.4:1) and yellow stays a fill under near-black text (10.8:1). Someone who has picked an
    // accent colour in System Settings gets that instead.

    private static var usesOwnAccent: Bool { UserDefaults.standard.object(forKey: "AppleAccentColor") == nil }
    private static let yellow = NSColor(srgbRed: 1, green: 0.784, blue: 0, alpha: 1)

    /// Text, ticks and lines. (The same pair as AccentColor in the asset catalog.)
    static var accent: NSColor { usesOwnAccent ? .controlAccentColor : .linkColor }
    /// Behind `onAccentFill`, and the ring round a selected picture.
    static var accentFill: NSColor { usesOwnAccent ? yellow : .controlAccentColor }
    static var onAccentFill: NSColor { usesOwnAccent ? NSColor(white: 0.11, alpha: 1) : .white }

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// `Palette.secondaryText` for SwiftUI, in place of `.secondary`.
    static var secondaryText: Color { Color(nsColor: Palette.secondaryText) }
}

/// Small transient label for zoom level and short confirmations ("Moved to Keepers").
final class HUDView: NSVisualEffectView {
    /// Long enough for a confirmation of a few words.
    static let briefly = 1.1
    private let label = NSTextField(labelWithString: "")
    private var generation = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        alphaValue = 0

        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `text` briefly. Confirmations also go to VoiceOver (`announce`); zoom levels,
    /// which change on every pinch event, don't.
    func flash(_ text: String, for seconds: Double = HUDView.briefly, announce: Bool = false) {
        if label.stringValue != text { label.stringValue = text }
        if announce, let window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
        generation += 1
        let current = generation
        if alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.1; animator().alphaValue = 1 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                NSAnimationContext.runAnimationGroup { $0.duration = 0.3; self.animator().alphaValue = 0 }
            }
        }
    }
}

/// Bottom-left caption with the file's name and facts, toggled with `i`.
final class InfoOverlayView: NSVisualEffectView {
    private let stack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setLines(_ lines: [String]) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        for (index, line) in lines.enumerated() {
            let label = NSTextField(labelWithString: line)
            label.font = index == 0 ? .systemFont(ofSize: 12, weight: .semibold) : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingMiddle
            stack.addArrangedSubview(label)
        }
    }
}

/// The `?` sheet: every shortcut on one panel, closed with `?` or Esc. Three columns where there
/// is room, then two, then one; what still doesn't fit scrolls.
final class ShortcutSheetView: NSView {
    private static let inset = NSSize(width: 22, height: 18)
    private static let spacing: CGFloat = 28

    /// Which groups share a column, widest arrangement first.
    private static let arrangements = [[[0], [1], [2]], [[0], [1, 2]], [[0, 1, 2]]]

    private let scrollView = NSScrollView()
    private let page = FlippedView()
    private let grids = Shortcuts.groups.map { ShortcutSheetView.grid(for: $0) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        grids.forEach(page.addSubview)
        scrollView.documentView = page
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Over a picture the sheet is a card of its own; in the Keyboard Shortcuts panel the window
    /// is the card already.
    var isFloating = false {
        didSet {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 24
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            self.shadow = isFloating ? shadow : nil
            needsDisplay = true
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        // Opaque: small text can't stay legible over whatever picture happens to be behind it.
        // The hairline holds the edge where the picture is as pale or as dark as the sheet.
        layer.backgroundColor = isFloating ? NSColor.windowBackgroundColor.cgColor : nil
        layer.borderColor = NSColor.separatorColor.cgColor
        layer.borderWidth = isFloating ? 1 : 0
        layer.cornerRadius = isFloating ? 10 : 0
        layer.cornerCurve = .continuous
    }

    private static func grid(for group: Shortcuts.Group) -> NSGridView {
        let grid = NSGridView()
        grid.rowSpacing = 5
        grid.columnSpacing = 12
        let title = NSTextField(labelWithString: group.title)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        grid.addRow(with: [title, NSGridCell.emptyContentView])
        grid.cell(atColumnIndex: 0, rowIndex: 0).row?.bottomPadding = 4
        for entry in group.entries {
            let keys = NSTextField(labelWithString: entry.keys)
            // Not monospaced: ⌘ ⌥ ⇧ ⌫ squeezed into one digit's width run together.
            keys.font = .systemFont(ofSize: 12, weight: .medium)
            keys.textColor = .labelColor
            let action = NSTextField(labelWithString: entry.action)
            action.font = .systemFont(ofSize: 12)
            action.textColor = Palette.secondaryText
            grid.addRow(with: [keys, action])
        }
        grid.column(at: 0).xPlacement = .trailing
        return grid
    }

    /// Centres the sheet in `area`, in the widest arrangement that fits.
    func fit(in area: NSRect) {
        let available = area.insetBy(dx: 16, dy: 16).size
        let sizes = grids.map(\.fittingSize)
        func columnWidth(_ column: [Int]) -> CGFloat { column.map { sizes[$0].width }.max() ?? 0 }
        func width(_ columns: [[Int]]) -> CGFloat {
            columns.map(columnWidth).reduce(0, +) + CGFloat(columns.count - 1) * Self.spacing + 2 * Self.inset.width
        }
        let columns = Self.arrangements.first { width($0) <= available.width } ?? Self.arrangements[2]

        var x = Self.inset.width
        var height: CGFloat = 0
        for column in columns {
            var y = Self.inset.height
            for index in column {
                grids[index].frame = NSRect(origin: NSPoint(x: x, y: y), size: sizes[index])
                y += sizes[index].height + Self.inset.height
            }
            height = max(height, y)
            x += columnWidth(column) + Self.spacing
        }
        page.frame = NSRect(x: 0, y: 0, width: width(columns), height: height)
        let size = NSSize(width: min(page.frame.width, available.width), height: min(height, available.height))
        let origin = NSPoint(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded())
        frame = NSRect(origin: origin, size: size)
    }

    /// ↑ ↓ Page Up and Page Down scroll the sheet when it doesn't all fit.
    func handleKey(_ key: Int) -> Bool {
        let clip = scrollView.contentView
        guard page.frame.height > clip.bounds.height + 1 else { return false }
        var bounds = clip.bounds
        switch key {
        case NSUpArrowFunctionKey: bounds.origin.y -= 40
        case NSDownArrowFunctionKey: bounds.origin.y += 40
        case NSPageUpFunctionKey: bounds.origin.y -= bounds.height * 0.9
        case NSPageDownFunctionKey: bounds.origin.y += bounds.height * 0.9
        default: return false
        }
        clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
        return true
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// What the window shows when there is nothing to show: welcome with recent folders, reading,
/// empty folder, no matches, unreadable file, a folder the sandbox keeps out. Left-aligned text,
/// no stock illustrations.
final class PlaceholderView: NSView {
    enum Content {
        case welcome
        case loading(folder: String)
        case noImages(folder: String)
        case noMatches
        case unreadable(file: String)
        case needsAccess(folder: URL)
    }

    /// Clicking a recent folder.
    var onOpen: ((URL) -> Void)?
    /// Clicking Allow Access, with the folder to allow.
    var onAllowAccess: ((URL) -> Void)?
    /// Clicking Clear Search and Filter.
    var onClearFilter: (() -> Void)?
    /// Tab past the last button, or Shift-Tab past the first.
    var onLeave: (() -> Void)?

    private let stack = NSStackView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let recents = NSStackView()
    private let spinner = NSProgressIndicator()
    private let allowButton = PlaceholderButton(title: String(localized: "Allow Access…"), target: nil, action: nil)
    private let clearButton = PlaceholderButton(title: String(localized: "Clear Search and Filter"), target: nil, action: nil)
    private var recentURLs: [URL] = []
    private var accessFolder: URL?
    private var isWelcome = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = Self.serif(size: 26)
        title.textColor = .labelColor
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = Palette.secondaryText
        detail.preferredMaxLayoutWidth = 360
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        recents.orientation = .vertical
        recents.alignment = .leading
        recents.spacing = 2

        let heading = NSStackView(views: [title, spinner])
        heading.spacing = 10
        heading.alignment = .firstBaseline
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.addArrangedSubview(heading)
        stack.addArrangedSubview(detail)
        stack.addArrangedSubview(allowButton)
        stack.addArrangedSubview(clearButton)
        stack.addArrangedSubview(recents)
        stack.setCustomSpacing(22, after: detail)
        stack.setCustomSpacing(22, after: allowButton)
        clearButton.bezelStyle = .push
        clearButton.target = self
        clearButton.action = #selector(clearFilter)
        clearButton.isHidden = true
        allowButton.bezelStyle = .push
        allowButton.target = self
        allowButton.action = #selector(allowAccess)
        allowButton.isHidden = true
        for button in [allowButton, clearButton] {
            button.onMove = { [weak self, unowned button] step in self?.move(from: button, by: step) }
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // Set off-centre, towards the upper left, like a page rather than a dialog.
        NSLayoutConstraint.activate([
            NSLayoutConstraint(item: stack, attribute: .leading, relatedBy: .equal, toItem: self, attribute: .trailing, multiplier: 0.14, constant: 24),
            NSLayoutConstraint(item: stack, attribute: .top, relatedBy: .equal, toItem: self, attribute: .bottom, multiplier: 0.28, constant: 0),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Passes clicks through except on the recent-folder links and Allow Access.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isWelcome, hit.isDescendant(of: recents) { return hit }
        if !allowButton.isHidden, hit.isDescendant(of: allowButton) { return hit }
        if !clearButton.isHidden, hit.isDescendant(of: clearButton) { return hit }
        return nil
    }

    // MARK: - Keyboard

    /// The buttons showing now, top to bottom.
    private var buttons: [PlaceholderButton] {
        guard !isHidden else { return [] }
        return [allowButton, clearButton].filter { !$0.isHidden } + recents.arrangedSubviews.compactMap { $0 as? PlaceholderButton }
    }

    var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    /// Puts the keyboard on the first button. Returns false when there is none.
    @discardableResult
    func focus() -> Bool {
        guard let first = buttons.first else { return false }
        return window?.makeFirstResponder(first) ?? false
    }

    /// Return in the grid or the columns, when there are no pictures to open.
    func performMainAction() {
        guard !isHidden else { return }
        [allowButton, clearButton].first { !$0.isHidden }?.performClick(nil)
    }

    private func move(from button: PlaceholderButton, by step: Int) {
        let buttons = buttons
        guard let index = buttons.firstIndex(of: button) else { return }
        if let next = buttons[safe: index + step] { window?.makeFirstResponder(next) } else { onLeave?() }
    }

    private static func serif(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .regular)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// Most folders are read before anyone could read "Reading the folder…", so that only shows
    /// when a folder takes longer than a moment.
    private static let loadingDelay = 0.2
    private var loadingFolder: String?
    private var generation = 0

    func show(_ content: Content) {
        guard case .loading(let folder) = content else {
            hide()
            display(content)
            return
        }
        guard folder != loadingFolder else { return }
        hide()
        loadingFolder = folder
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, generation == self.generation else { return }
                self.display(content)
            }
        }
    }

    func hide() {
        generation += 1
        loadingFolder = nil
        isHidden = true
    }

    private func display(_ content: Content) {
        isHidden = false
        isWelcome = false
        spinner.stopAnimation(nil)
        for view in recents.arrangedSubviews { view.removeFromSuperview() }
        allowButton.isHidden = true
        clearButton.isHidden = true
        switch content {
        case .welcome:
            isWelcome = true
            title.stringValue = "Glimt"
            detail.stringValue = String(localized: "Open a folder with ⌘O, or drop one here. Number keys then sort what you see into folders.")
            showRecents()
        case .loading(let folder):
            title.stringValue = folder
            detail.stringValue = String(localized: "Reading the folder…")
            spinner.startAnimation(nil)
        case .noImages(let folder):
            title.stringValue = folder
            detail.stringValue = String(localized: "There are no images or videos in this folder.")
        case .noMatches:
            title.stringValue = String(localized: "Nothing matches")
            detail.stringValue = String(localized: "No file here fits the current search and filter.")
            clearButton.isHidden = false
        case .unreadable(let file):
            title.stringValue = file
            detail.stringValue = String(localized: "This file can’t be opened. It may be damaged, or in a format macOS can’t read.")
        case .needsAccess(let folder):
            title.stringValue = folder.lastPathComponent
            detail.stringValue = String(localized: "Glimt needs your permission to open this folder. You only need to allow it once.")
            showAllow(folder)
        }
    }

    private func showAllow(_ folder: URL) {
        accessFolder = folder
        allowButton.isHidden = false
    }

    @objc private func clearFilter() {
        onClearFilter?()
    }

    @objc private func allowAccess() {
        accessFolder.map { onAllowAccess?($0) }
    }

    private func showRecents() {
        var seen: Set<String> = []
        recentURLs = Preferences.recentURLs.compactMap { url -> URL? in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let folder = isDirectory ? url : url.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: folder.path), seen.insert(folder.path).inserted else { return nil }
            return folder
        }
        guard !recentURLs.isEmpty else { return }
        let header = NSTextField(labelWithString: String(localized: "Recent"))
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = Palette.secondaryText
        recents.addArrangedSubview(header)
        recents.setCustomSpacing(6, after: header)
        for (index, url) in recentURLs.prefix(6).enumerated() {
            let button = PlaceholderButton(title: "", target: self, action: #selector(openRecent(_:)))
            button.onMove = { [weak self, unowned button] step in self?.move(from: button, by: step) }
            button.isBordered = false
            button.tag = index
            let parent = FolderAccess.abbreviated(url.deletingLastPathComponent().path)
            let text = NSMutableAttributedString(string: url.lastPathComponent, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Palette.accent,
            ])
            text.append(NSAttributedString(string: "   " + parent, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Palette.secondaryText,
            ]))
            button.attributedTitle = text
            // A truncating cell's intrinsic width is just its ellipsis; ask for the full title.
            let width = button.widthAnchor.constraint(equalToConstant: ceil(button.cell?.cellSize.width ?? 0))
            width.priority = .defaultHigh
            width.isActive = true
            button.toolTip = url.path
            recents.addArrangedSubview(button)
        }
    }

    @objc private func openRecent(_ sender: NSButton) {
        guard recentURLs.indices.contains(sender.tag) else { return }
        onOpen?(recentURLs[sender.tag])
    }
}

/// A button the keyboard reaches whatever the system's Keyboard Navigation setting: Tab or ↑ ↓ to
/// move, Return or Space to press.
private final class PlaceholderButton: NSButton {
    var onMove: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case 0x0D, 0x03, 0x20: performClick(nil) // return, enter, space
        case 0x09, NSDownArrowFunctionKey: onMove?(1) // tab
        case 0x19, NSUpArrowFunctionKey: onMove?(-1) // shift-tab
        default: super.keyDown(with: event)
        }
    }
}

/// Inset outline shown while a folder or image is dragged over the window.
final class DropHighlightView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = 2
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        isHidden = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.borderColor = Palette.accent.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
