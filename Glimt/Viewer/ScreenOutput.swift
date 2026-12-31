import AppKit
import AVFoundation

extension Notification.Name {
    static let screenOutputDidChange = Notification.Name("GlimtScreenOutputDidChange")
}

/// What the viewer shows right now, without its window: a picture and the part of it in view.
struct ViewerPicture {
    /// An IOSurface for decoded stills, a CGImage for animation frames.
    let contents: Any
    let contentsLongestSide: Int
    let sourceSize: CGSize
    let framing: Framing

    /// Zoom and position independent of any view's size, so another screen can show the same part.
    struct Framing: Equatable {
        /// 1 shows the whole picture.
        var zoom: CGFloat = 1
        /// The point of the picture in the middle of the view, from 0 to 1 (origin bottom left).
        var center = CGPoint(x: 0.5, y: 0.5)

        /// Where a picture of `size` goes in `bounds`: centred while it fits, and with no gap at an
        /// edge once it is larger than the screen.
        func frame(for size: CGSize, in bounds: CGRect, enlarging: Bool) -> CGRect {
            guard size.width > 0, size.height > 0 else { return .zero }
            var fit = min(bounds.width / size.width, bounds.height / size.height)
            if !enlarging { fit = min(fit, 1) }
            let scale = fit * max(zoom, 1)
            let width = size.width * scale, height = size.height * scale
            func origin(_ low: CGFloat, _ available: CGFloat, _ length: CGFloat, _ center: CGFloat) -> CGFloat {
                guard length > available else { return low + (available - length) / 2 }
                return min(max(low + available / 2 - center * length, low + available - length), low)
            }
            return CGRect(x: origin(bounds.minX, bounds.width, width, center.x),
                          y: origin(bounds.minY, bounds.height, height, center.y), width: width, height: height)
        }
    }
}

/// Shows one window's picture on another screen, usually an Apple TV that macOS uses as an
/// extended display, while the window itself stays free for browsing. macOS makes the connection;
/// apps can't, so Glimt can only send people to Displays settings and wait for the screen.
@MainActor
final class ScreenOutput {
    static let shared = ScreenOutput()

    /// The window whose picture is on the other screen.
    private(set) weak var source: MainWindowController?
    private(set) var displayID: CGDirectDisplayID?
    private var displayName = ""
    private var outputWindow: NSWindow?
    let pictureView = ScreenPictureView()
    private var activity: NSObjectProtocol?

    /// A window waiting for a screen to connect. It gives up after a while, so that a projector
    /// plugged in the next day doesn't get someone's pictures.
    private weak var waiting: MainWindowController?
    private var waitingSince = Date.distantPast
    private var knownDisplays: Set<CGDirectDisplayID> = []
    private static let patience: TimeInterval = 300

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// The screens a window can show its picture on: all but its own.
    static func screens(besides window: NSWindow?) -> [NSScreen] {
        // A window without a screen (minimised, or while displays change) counts as on the main one:
        // the only screen there is must never be covered.
        let own = (window?.screen ?? NSScreen.main)?.displayID
        return NSScreen.screens.filter { $0.displayID != own }
    }

    /// Where the other screen's window is while it shows (self-test hook).
    var outputFrame: NSRect? { outputWindow?.isVisible == true ? outputWindow?.frame : nil }

    func isShowing(_ controller: MainWindowController) -> Bool {
        displayID != nil && source === controller
    }

    func start(_ controller: MainWindowController, on screen: NSScreen) {
        guard let id = screen.displayID else { return }
        if source !== controller { detach() }
        waiting = nil
        source = controller
        displayID = id
        displayName = screen.localizedName
        controller.viewer.view.onPictureChange = { [weak self] in self?.refresh() }
        controller.viewer.otherScreenPixels = screen.pixelSize

        let window = outputWindow ?? makeWindow()
        outputWindow = window
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        // Nobody touches the Mac while looking at the other screen.
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Showing pictures on another screen")
        }
        refresh()
        NotificationCenter.default.post(name: .screenOutputDidChange, object: nil)
    }

    func stop() {
        guard displayID != nil else { return }
        detach()
        displayID = nil
        outputWindow?.orderOut(nil)
        pictureView.clear()
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
        NotificationCenter.default.post(name: .screenOutputDidChange, object: nil)
    }

    /// A window is closing.
    func forget(_ controller: MainWindowController) {
        if waiting === controller { waiting = nil }
        if isShowing(controller) { stop() }
    }

    func waitForScreen(_ controller: MainWindowController) {
        waiting = controller
        waitingSince = Date()
        knownDisplays = Set(Self.onlineDisplays())
    }

    /// Whether macOS already mirrors the Mac to some display, as Screen Mirroring does by default.
    static var isMirroring: Bool { onlineDisplays().contains { CGDisplayMirrorsDisplay($0) != kCGNullDirectDisplay } }

    /// Turns the mirrored display into an extended one and shows the picture there.
    func extendMirroredDisplay(for controller: MainWindowController) {
        waitForScreen(controller)
        knownDisplays = []
        extendNewDisplays()
    }

    private static func onlineDisplays() -> [CGDirectDisplayID] {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displays, &count) == .success else { return [] }
        return Array(displays.prefix(Int(count)))
    }

    /// macOS mirrors the Mac to an Apple TV unless told otherwise. A mirror can't show the picture
    /// alone, so displays that joined since the wait began are separated, for this login session
    /// only. Returns whether there was one; the screens then change again.
    @discardableResult
    private func extendNewDisplays() -> Bool {
        // Either side can be the master: over AirPlay it is usually the other screen.
        let mirrors = Self.onlineDisplays().filter { display in
            let master = CGDisplayMirrorsDisplay(display)
            return master != kCGNullDirectDisplay && !(knownDisplays.contains(display) && knownDisplays.contains(master))
        }
        var configuration: CGDisplayConfigRef?
        guard !mirrors.isEmpty, CGBeginDisplayConfiguration(&configuration) == .success else { return false }
        for display in mirrors { CGConfigureDisplayMirrorOfDisplay(configuration, display, kCGNullDirectDisplay) }
        return CGCompleteDisplayConfiguration(configuration, .forSession) == .success
    }

    private func detach() {
        source?.viewer.view.onPictureChange = nil
        source?.viewer.otherScreenPixels = nil
        source = nil
    }

    /// Back in the grid the last picture stays up: a black screen between two pictures looks broken.
    private func refresh() {
        guard let view = source?.viewer.view else { return }
        if let player = view.player {
            pictureView.show(player)
        } else if let picture = view.picture {
            pictureView.show(picture)
        } else if view.isShowingPlaceholder {
            pictureView.clear()
        } else {
            pictureView.hideVideo()
        }
    }

    @objc private func screensChanged() {
        if let displayID {
            // Alone, it is a mirror of the Mac now, and the picture would cover everything.
            if NSScreen.screens.count > 1, let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) {
                outputWindow?.setFrame(screen.frame, display: true)
                source?.viewer.otherScreenPixels = screen.pixelSize
            } else {
                let (controller, name) = (source, displayName)
                stop()
                controller?.confirm(String(localized: "\(name) disconnected"))
            }
        }
        guard let controller = waiting else { return }
        guard Date().timeIntervalSince(waitingSince) < Self.patience else {
            waiting = nil
            return
        }
        if extendNewDisplays() { return }
        // Opening the lid brings back the Mac's own screen, which is not one to show on.
        if let screen = Self.screens(besides: controller.window).first(where: { screen in
            screen.displayID.map { !knownDisplays.contains($0) && CGDisplayIsBuiltin($0) == 0 } ?? false
        }) {
            controller.show(screen)
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.animationBehavior = .none
        window.isExcludedFromWindowsMenu = true
        // Above that screen's menu bar and Dock, and there whichever space or full-screen app is.
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.contentView = pictureView
        return window
    }
}

/// The other screen's side: the picture on black and nothing else, no names or messages.
final class ScreenPictureView: NSView {
    private let pictureLayer = CALayer()
    private let videoLayer = AVPlayerLayer()
    private var picture: ViewerPicture?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.backgroundColor = Palette.fullScreenBackground.cgColor
        layer = root
        wantsLayer = true
        pictureLayer.contentsGravity = .resize
        pictureLayer.minificationFilter = .trilinear
        videoLayer.videoGravity = .resizeAspect
        videoLayer.isHidden = true
        for sublayer in [pictureLayer, videoLayer] {
            sublayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "magnificationFilter": NSNull()]
            root.addSublayer(sublayer)
        }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Self-test hook.
    var pictureFrame: CGRect? { pictureLayer.contents == nil ? nil : pictureLayer.frame }

    override func layout() {
        super.layout()
        videoLayer.frame = bounds
        place()
    }

    func show(_ picture: ViewerPicture) {
        hideVideo()
        self.picture = picture
        pictureLayer.contents = picture.contents
        place()
    }

    /// The viewer's own player, so both screens are always at the same frame.
    func show(_ player: AVPlayer) {
        guard videoLayer.player !== player else { return }
        picture = nil
        pictureLayer.contents = nil
        videoLayer.player = player
        videoLayer.isHidden = false
    }

    func hideVideo() {
        guard videoLayer.player != nil else { return }
        videoLayer.player = nil
        videoLayer.isHidden = true
    }

    func clear() {
        hideVideo()
        picture = nil
        pictureLayer.contents = nil
    }

    private func place() {
        guard let picture else { return }
        let frame = picture.framing.frame(for: picture.sourceSize, in: bounds, enlarging: Preferences.upscaleSmallImages)
        pictureLayer.frame = frame
        let scale = max(frame.width, frame.height) * (window?.backingScaleFactor ?? 1) / CGFloat(max(picture.contentsLongestSide, 1))
        pictureLayer.magnificationFilter = scale >= 4 ? .nearest : .linear
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    var pixelSize: CGSize {
        CGSize(width: frame.width * backingScaleFactor, height: frame.height * backingScaleFactor)
    }
}
