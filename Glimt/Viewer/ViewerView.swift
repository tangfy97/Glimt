import AppKit
import AVKit

enum Navigation {
    case next, previous, first, last
    /// Page Up / Page Down: ten at a time, as in Phoenix Slides.
    case jump(Int)
}

@MainActor
protocol ViewerViewDelegate: AnyObject {
    func viewer(_ viewer: ViewerView, navigate: Navigation)
    /// The user is zooming in; a sharper decode will probably be needed.
    func viewerWantsDetail(_ viewer: ViewerView)
    /// A pinch, smart zoom or zoom command has come to rest.
    func viewerDidSettleZoom(_ viewer: ViewerView)
    func viewerContextMenu(_ viewer: ViewerView) -> NSMenu?
    func viewerPressedSpace(_ viewer: ViewerView, shift: Bool)
    /// Return false to let Escape fall through (e.g. to leave full screen).
    func viewerPressedEscape(_ viewer: ViewerView) -> Bool
    /// `i`: off → name and basics → with camera details.
    func viewerCycleInfo(_ viewer: ViewerView)
    /// `[` / `]` during a slideshow.
    func viewer(_ viewer: ViewerView, adjustSlideshowFaster faster: Bool)
}

/// Zoomable image (or video), overlays, keyboard and mouse handling. It knows nothing about
/// folders or decoding; the viewer controller feeds it bitmaps.
final class ViewerView: NSView {
    weak var delegate: ViewerViewDelegate?
    /// The picture, its zoom or its position changed; the other screen follows.
    var onPictureChange: (() -> Void)?

    private let scrollView = ZoomScrollView()
    private let canvas = ImageCanvasView()
    private let placeholder = PlaceholderView()
    private let hud = HUDView()
    private let info = InfoOverlayView()
    private let shortcuts = ShortcutSheetView()
    /// Hold Z for a 100% look at the pointer, release to come back; a quick tap stays zoomed.
    private var loupeStarted: CFTimeInterval?
    /// The point of the picture under the pointer when a drag began.
    private var dragAnchor = NSPoint.zero

    private var sourceSize: CGSize = .zero
    private var contentsLongestSide = 0
    private var zoomAnimation: MagnificationAnimation?
    private var playerView: AVPlayerView?

    var usesFullScreenBackground = false {
        didSet {
            needsDisplay = true
            scrollView.scrollerKnobStyle = usesFullScreenBackground ? .light : .default
        }
    }

    /// Whether the whole picture shows. Zoomed in, there is something to drag and scrollers show where.
    private(set) var isFitMode = true {
        didSet {
            guard isFitMode != oldValue else { return }
            scrollView.hasHorizontalScroller = !isFitMode
            scrollView.hasVerticalScroller = !isFitMode
            scrollView.documentCursor = isFitMode ? nil : .openHand
        }
    }
    private(set) var isLiveMagnifying = false

    var hasImage: Bool { sourceSize != .zero }

    /// True while the layer holds fewer pixels than a full decode would give.
    var isShowingReducedResolution: Bool {
        hasImage && contentsLongestSide < ImageDecoder.fullLongestSide(for: sourceSize)
    }

    private var clipView: NSClipView { scrollView.contentView }
    private var visibleCenter: NSPoint { NSPoint(x: clipView.bounds.midX, y: clipView.bounds.midY) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let clip = CenteringClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.documentView = canvas
        scrollView.viewer = self
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.usesPredominantAxisScrolling = false
        addSubview(scrollView)

        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        hud.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hud)
        info.translatesAutoresizingMaskIntoConstraints = false
        info.isHidden = true
        addSubview(info)
        shortcuts.isHidden = true
        shortcuts.isFloating = true
        addSubview(shortcuts)

        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: bottomAnchor),
            hud.centerXAnchor.constraint(equalTo: centerXAnchor),
            hud.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
            info.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            info.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            info.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(liveMagnifyWillStart(_:)), name: NSScrollView.willStartLiveMagnifyNotification, object: scrollView)
        center.addObserver(self, selector: #selector(liveMagnifyDidEnd(_:)), name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
        clip.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(visiblePartChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        placeholder.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (usesFullScreenBackground ? Palette.fullScreenBackground : Palette.viewerBackground).cgColor
    }

    func focus() {
        window?.makeFirstResponder(scrollView)
    }

    /// Hides the picture (not the backdrop) while a transition layer stands in for it.
    func setContentHidden(_ hidden: Bool) {
        scrollView.isHidden = hidden
        playerView?.alphaValue = hidden ? 0 : 1
    }

    /// The image area: below the toolbar in a window, the whole screen in full screen.
    private var contentArea: NSRect {
        guard let window else { return bounds }
        let area = convert(window.contentLayoutRect, from: nil).intersection(bounds)
        return area.isEmpty ? bounds : area
    }

    override func layout() {
        super.layout()
        let area = contentArea
        if scrollView.frame != area { scrollView.frame = area }
        playerView?.frame = area
        updateMagnificationLimits(refit: isFitMode)
        if !shortcuts.isHidden { shortcuts.fit(in: area) }
    }

    // MARK: - Content

    /// Layer-backed view layers have implicit animations off, so no explicit transaction is
    /// needed; an explicit outermost one would also force a synchronous commit right here.
    func display(_ image: DecodedImage, resetZoom: Bool) {
        placeholder.isHidden = true
        hideVideo()
        let sourceSize = image.sourceSize
        if resetZoom || sourceSize != self.sourceSize {
            // Zoom lock: carry the zoom and the relative position over to the next image, so a
            // burst can be checked for focus at the same spot.
            let carried = resetZoom && Preferences.keepsZoomWhenPaging && hasImage && !isFitMode ? zoomState : nil
            zoomAnimation?.stop()
            zoomAnimation = nil
            loupeStarted = nil
            self.sourceSize = sourceSize
            canvas.frame = CGRect(origin: .zero, size: sourceSize)
            isFitMode = true
            updateMagnificationLimits(refit: true)
            clipView.setBoundsOrigin(clipView.constrainBoundsRect(clipView.bounds).origin)
            if let carried {
                apply(carried)
            } else if Preferences.showsLargeImagesAtActualSize, fitMagnification < 1 {
                apply((relative: 1 / fitMagnification, center: CGPoint(x: 0.5, y: 0.5)))
            }
            if !isFitMode {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { if let self { self.delegate?.viewerWantsDetail(self) } }
                }
            }
        }
        canvas.setContents(image.surface)
        contentsLongestSide = image.longestSide
        updateFilter()
        onPictureChange?()
    }

    /// One frame of an animated image, same geometry as the decoded first frame.
    func displayAnimationFrame(_ frame: CGImage) {
        guard hasImage else { return }
        canvas.setContents(frame)
        contentsLongestSide = max(frame.width, frame.height)
        onPictureChange?()
    }

    // MARK: - Video

    func showVideo(_ url: URL) {
        clearImage()
        placeholder.isHidden = true
        let playerView = self.playerView ?? {
            let view = AVPlayerView()
            view.controlsStyle = .floating
            view.showsFullScreenToggleButton = false
            view.videoGravity = .resizeAspect
            addSubview(view, positioned: .above, relativeTo: scrollView)
            self.playerView = view
            return view
        }()
        playerView.frame = contentArea
        playerView.isHidden = false
        let player = AVPlayer(url: url)
        playerView.player = player
        player.play()
        focus()
        onPictureChange?()
    }

    func hideVideo() {
        guard let playerView, !playerView.isHidden else { return }
        playerView.player?.pause()
        playerView.player = nil
        playerView.isHidden = true
        onPictureChange?()
    }

    /// The video on screen, if there is one.
    var player: AVPlayer? { playerView?.player }

    var isShowingVideo: Bool { playerView?.isHidden == false }

    func toggleVideoPlayback() {
        guard let player = playerView?.player else { return }
        if player.rate == 0 { player.play() } else { player.pause() }
    }

    // MARK: - Transition geometry

    /// Where an image of `size` sits when fitted, in this view's coordinates.
    func fitRect(for size: CGSize) -> NSRect {
        let area = contentArea
        guard size.width > 0, size.height > 0 else { return area }
        var scale = min(area.width / size.width, area.height / size.height)
        if !Preferences.upscaleSmallImages { scale = min(scale, 1) }
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    /// The displayed picture's rect and contents, when it is shown whole (not zoomed in).
    var fittedImage: (rect: NSRect, contents: Any)? {
        guard hasImage, isFitMode, !isShowingVideo, let contents = canvas.layer?.contents else { return nil }
        return (fitRect(for: sourceSize), contents)
    }

    func showPlaceholder(_ content: PlaceholderView.Content) {
        zoomAnimation?.stop()
        zoomAnimation = nil
        canvas.setContents(nil)
        sourceSize = .zero
        contentsLongestSide = 0
        placeholder.show(content)
        onPictureChange?()
    }

    var isShowingPlaceholder: Bool { !placeholder.isHidden }

    /// What is on screen, for showing the same on the other screen.
    var picture: ViewerPicture? {
        guard hasImage, let contents = canvas.layer?.contents else { return nil }
        let state = zoomState
        return ViewerPicture(contents: contents, contentsLongestSide: contentsLongestSide, sourceSize: sourceSize,
                             framing: .init(zoom: state.relative, center: state.center))
    }

    /// Blank frame while paging faster than decodes arrive: better than a stale image
    /// under the new file's name.
    func clearImage() {
        guard hasImage else { return }
        zoomAnimation?.stop()
        zoomAnimation = nil
        canvas.setContents(nil)
        sourceSize = .zero
        contentsLongestSide = 0
    }

    func flashMessage(_ text: String, for seconds: Double = HUDView.briefly) {
        hud.flash(text, for: seconds, announce: true)
    }

    /// What VoiceOver calls the picture: its name and place, as in the window title.
    func setPictureDescription(_ text: String) {
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(text)
    }

    /// The `i` overlay; nil hides it.
    func setInfo(_ lines: [String]?) {
        guard let lines, !lines.isEmpty else {
            info.isHidden = true
            return
        }
        info.setLines(lines)
        info.isHidden = false
    }

    func toggleShortcuts() {
        shortcuts.isHidden.toggle()
        needsLayout = true
    }

    var isShowingShortcuts: Bool { !shortcuts.isHidden }

    /// The part of the picture in view, in its own pixels (self-test hook).
    var visibleImageRect: NSRect { clipView.bounds }

    func hideShortcuts() {
        shortcuts.isHidden = true
    }

    private var zoomState: (relative: CGFloat, center: CGPoint) {
        let center = visibleCenter
        return (scrollView.magnification / fitMagnification,
                CGPoint(x: center.x / sourceSize.width, y: center.y / sourceSize.height))
    }

    private func apply(_ state: (relative: CGFloat, center: CGPoint)) {
        let fit = fitMagnification
        let magnification = min(max(state.relative * fit, scrollView.minMagnification), scrollView.maxMagnification)
        scrollView.magnification = magnification
        var bounds = clipView.bounds
        bounds.origin = CGPoint(x: state.center.x * sourceSize.width - bounds.width / 2,
                                y: state.center.y * sourceSize.height - bounds.height / 2)
        clipView.setBoundsOrigin(clipView.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clipView)
        isFitMode = abs(magnification - fit) <= fit * 0.001
        updateFilter()
    }

    // MARK: - Zoom

    var fitMagnification: CGFloat {
        let available = scrollView.contentSize
        guard hasImage, available.width > 0, available.height > 0 else { return 1 }
        let fit = min(available.width / sourceSize.width, available.height / sourceSize.height)
        // Small images stay at 100% unless the user asked to enlarge them.
        return Preferences.upscaleSmallImages ? fit : min(fit, 1)
    }

    func zoomToFit(animated: Bool = true) {
        setMagnification(fitMagnification, around: visibleCenter, animated: animated)
    }

    func zoomToActualSize() {
        delegate?.viewerWantsDetail(self)
        setMagnification(1, around: visibleCenter, animated: true)
    }

    func zoom(by factor: CGFloat, around windowPoint: NSPoint? = nil, animated: Bool = true) {
        guard hasImage else { return }
        if factor > 1 { delegate?.viewerWantsDetail(self) }
        let point = windowPoint.map { clipView.convert($0, from: nil) } ?? visibleCenter
        let base = zoomAnimation == nil ? scrollView.magnification : targetMagnification
        setMagnification(base * factor, around: point, animated: animated)
    }

    func smartMagnify(at windowPoint: NSPoint) {
        guard hasImage else { return }
        if isFitMode {
            let fit = fitMagnification
            let target = fit < 1 ? min(1, fit * 4) : fit * 2
            delegate?.viewerWantsDetail(self)
            setMagnification(target, around: clipView.convert(windowPoint, from: nil), animated: true)
        } else {
            zoomToFit()
        }
    }

    // MARK: - Mouse

    /// Double-click: close up around the pointer, or back to the whole picture.
    func toggleCloseUp(at windowPoint: NSPoint) {
        guard hasImage else { return }
        guard isFitMode else { return zoomToFit() }
        delegate?.viewerWantsDetail(self)
        setMagnification(closeUpMagnification, around: clipView.convert(windowPoint, from: nil), animated: true)
    }

    /// 100%, or twice the size for a picture that already shows all its pixels.
    private var closeUpMagnification: CGFloat {
        fitMagnification >= 1 ? fitMagnification * 2 : 1
    }

    /// Takes hold of a zoomed picture. Returns false when there is nothing to move.
    func beginDrag(at windowPoint: NSPoint) -> Bool {
        guard hasImage, !isFitMode, zoomAnimation == nil else { return false }
        dragAnchor = clipView.convert(windowPoint, from: nil)
        return true
    }

    /// Keeps the point that was taken hold of under the pointer.
    func drag(to windowPoint: NSPoint) {
        let point = clipView.convert(windowPoint, from: nil)
        var bounds = clipView.bounds
        bounds.origin.x += dragAnchor.x - point.x
        bounds.origin.y += dragAnchor.y - point.y
        clipView.setBoundsOrigin(clipView.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    func liveMagnificationChanged() {
        updateFilter()
        hud.flash(percentText(scrollView.magnification))
    }

    private var targetMagnification: CGFloat = 1

    private func setMagnification(_ magnification: CGFloat, around point: NSPoint, animated: Bool) {
        guard hasImage else { return }
        zoomAnimation?.stop()
        zoomAnimation = nil
        let target = min(max(magnification, scrollView.minMagnification), scrollView.maxMagnification)
        targetMagnification = target
        hud.flash(percentText(target))
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate, abs(target - scrollView.magnification) > 0.0001 {
            zoomAnimation = MagnificationAnimation(scrollView: scrollView, to: target, around: point) { [weak self] in
                self?.magnificationSettled()
            }
            updateFilter(for: max(target, scrollView.magnification))
        } else {
            scrollView.setMagnification(target, centeredAt: point)
            magnificationSettled()
        }
    }

    private func magnificationSettled() {
        zoomAnimation = nil
        let fit = fitMagnification
        isFitMode = abs(scrollView.magnification - fit) <= fit * 0.001
        if !isFitMode { scrollView.flashScrollers() }
        updateFilter()
        delegate?.viewerDidSettleZoom(self)
    }

    private func updateMagnificationLimits(refit: Bool) {
        guard hasImage else { return }
        let fit = fitMagnification
        scrollView.minMagnification = fit
        scrollView.maxMagnification = max(fit, 16)
        if refit || scrollView.magnification < fit {
            scrollView.magnification = fit
            isFitMode = true
        }
    }

    private func updateFilter(for magnification: CGFloat? = nil) {
        guard contentsLongestSide > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        let sourceLongest = max(sourceSize.width, sourceSize.height)
        let screenPixelsPerContentPixel = (magnification ?? scrollView.magnification) * scale * sourceLongest / CGFloat(contentsLongestSide)
        canvas.setPixelated(screenPixelsPerContentPixel >= 4)
    }

    private func percentText(_ magnification: CGFloat) -> String {
        "\(Int((magnification * 100).rounded()))%"
    }

    @objc private func visiblePartChanged(_ notification: Notification) {
        onPictureChange?()
    }

    @objc private func liveMagnifyWillStart(_ notification: Notification) {
        zoomAnimation?.stop()
        zoomAnimation = nil
        isLiveMagnifying = true
        // Start the full decode as the fingers land, not when they lift.
        delegate?.viewerWantsDetail(self)
    }

    @objc private func liveMagnifyDidEnd(_ notification: Notification) {
        isLiveMagnifying = false
        magnificationSettled()
    }

    // MARK: - Keyboard

    func navigate(_ navigation: Navigation) {
        delegate?.viewer(self, navigate: navigation)
    }

    // Window views see key events before the main menu does, so bare keys like the arrows
    // are handled here and never flash the menu bar on every page turn.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Only while the viewer is on screen; otherwise the grid owns the arrow keys.
        guard !isHiddenOrHasHiddenAncestor else { return false }
        return handleKey(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        let shift = event.modifierFlags.contains(.shift)
        if !shortcuts.isHidden, shortcuts.handleKey(Int(scalar.value)) { return true }
        switch Int(scalar.value) {
        case NSRightArrowFunctionKey:
            navigate(.next)
        case NSLeftArrowFunctionKey:
            navigate(.previous)
        case NSPageDownFunctionKey:
            navigate(.jump(10))
        case NSPageUpFunctionKey:
            navigate(.jump(-10))
        case NSDownArrowFunctionKey:
            if isFitMode { navigate(.next) } else { pan(byFractionOfHeight: -0.2) }
        case NSUpArrowFunctionKey:
            if isFitMode { navigate(.previous) } else { pan(byFractionOfHeight: 0.2) }
        case NSHomeFunctionKey:
            navigate(.first)
        case NSEndFunctionKey:
            navigate(.last)
        case 0x20:
            delegate?.viewerPressedSpace(self, shift: shift)
        case 0x1B where !shortcuts.isHidden:
            hideShortcuts()
        case 0x1B:
            if delegate?.viewerPressedEscape(self) != true {
                guard window?.styleMask.contains(.fullScreen) == true else { return false }
                window?.toggleFullScreen(nil)
            }
        case 0x66 where !shift: // f
            window?.toggleFullScreen(nil)
        case 0x69 where !shift: // i
            delegate?.viewerCycleInfo(self)
        case 0x3F, 0x68: // ? h
            toggleShortcuts()
        case 0x5B, 0x5D: // [ ]
            delegate?.viewer(self, adjustSlideshowFaster: scalar == "]")
        case 0x7A where !shift: // z
            if !event.isARepeat { beginLoupe() }
        default:
            return false
        }
        return true
    }

    private func beginLoupe() {
        guard hasImage, loupeStarted == nil else { return }
        if !isFitMode {
            // A tap while zoomed in goes back to the whole picture.
            zoomToFit()
            return
        }
        loupeStarted = CACurrentMediaTime()
        delegate?.viewerWantsDetail(self)
        var point = visibleCenter
        if let window {
            let mouse = window.mouseLocationOutsideOfEventStream
            if scrollView.frame.contains(convert(mouse, from: nil)) { point = clipView.convert(mouse, from: nil) }
        }
        setMagnification(closeUpMagnification, around: point, animated: true)
    }

    override func keyUp(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == "z", let started = loupeStarted else {
            return super.keyUp(with: event)
        }
        loupeStarted = nil
        // Held: it was a peek, so return. Tapped: stay zoomed until the next tap.
        if CACurrentMediaTime() - started > 0.3 { zoomToFit() }
    }

    private func pan(byFractionOfHeight fraction: CGFloat) {
        var bounds = clipView.bounds
        bounds.origin.y += bounds.height * fraction
        let origin = clipView.constrainBoundsRect(bounds).origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            clipView.animator().setBoundsOrigin(origin)
        }
        scrollView.reflectScrolledClipView(clipView)
    }
}
