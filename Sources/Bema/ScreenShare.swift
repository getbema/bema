import AppKit
import CoreImage
import ScreenCaptureKit
import SwiftUI

/// What's presented instead of a deck: a whole display, or one app's window.
enum ShareSource: Hashable {
    case display(id: CGDirectDisplayID, name: String)
    case window(id: CGWindowID, title: String, app: String, bundleID: String)

    var isDisplay: Bool { if case .display = self { return true } else { return false } }

    var name: String {
        switch self {
        case .display(_, let name): return name
        case .window(_, let title, let app, _): return title.isEmpty ? app : title
        }
    }

    /// Notes are remembered per app (window titles change with every page or file), and once for displays.
    var notesKey: String {
        switch self {
        case .display: return "display"
        case .window(_, _, let app, let bundleID): return bundleID.isEmpty ? app : bundleID
        }
    }
}

/// The notes typed for a shared screen or app, kept on this Mac.
enum ShareNotes {
    static let key = "shareNotes"

    static func load(for source: ShareSource, defaults: UserDefaults = .standard) -> String {
        (defaults.dictionary(forKey: key) as? [String: String])?[source.notesKey] ?? ""
    }

    static func save(_ text: String, for source: ShareSource, defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        all[source.notesKey] = empty ? nil : text
        defaults.set(all, forKey: key)
    }
}

/// Rules for sharing, apart from ScreenCaptureKit so they can be tested.
enum ShareRules {
    /// Windows worth offering: ordinary ones, big enough to present, and never Bema's own.
    static func offers(layer: Int, size: CGSize, title: String, bundleID: String, ownBundleID: String) -> Bool {
        layer == 0 && size.width >= 200 && size.height >= 120 && !title.isEmpty && bundleID != ownBundleID
    }

    /// Pixels to capture: the source's own, scaled down to fit `maxWidth`, in even numbers.
    static func captureSize(points: CGSize, scale: CGFloat, maxWidth: CGFloat) -> CGSize {
        let w = max(points.width * scale, 2), h = max(points.height * scale, 2)
        let k = min(1, maxWidth / w)
        return CGSize(width: max(2, (w * k / 2).rounded() * 2), height: max(2, (h * k / 2).rounded() * 2))
    }

    /// The window people share on a call: the source's shape, within the display and not needlessly small.
    static func stageFrame(source: CGSize, in visible: CGRect) -> CGRect {
        let aspect = max(source.width, 1) / max(source.height, 1)
        let k = min(visible.width * 0.7 / max(source.width, 1), visible.height * 0.7 / max(source.height, 1), 1)
        var size = CGSize(width: source.width * k, height: source.height * k)
        if size.width < 480 { size = CGSize(width: 480, height: 480 / aspect) }
        if size.height > visible.height * 0.9 {
            size = CGSize(width: visible.height * 0.9 * aspect, height: visible.height * 0.9)
        }
        return CGRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                      width: size.width.rounded(), height: size.height.rounded())
    }
}

/// macOS's Screen Recording permission, asked for only when the person chooses to present a screen.
enum ScreenRecordingAccess {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    static func request() { _ = CGRequestScreenCaptureAccess() }
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Live picture

/// The live picture of the shared display or window. Pictures only (no sound), held one frame at a time
/// in memory and never written anywhere. Runs from when a source is chosen until it's closed.
@MainActor
final class ShareCapture: NSObject, ObservableObject {
    enum State: Equatable { case idle, live, hidden, gone, failed(String) }

    @Published private(set) var state: State = .idle
    /// The source's size in points; its shape is the picture's shape.
    @Published private(set) var size = CGSize(width: 1600, height: 900)

    private var source: ShareSource?
    private var stream: SCStream?
    private var watch: Timer?
    private var generation = 0
    private var frame: CVPixelBuffer?
    private var frameNumber = 0
    private var snapshotCache: (Int, NSImage)?
    private let views = NSHashTable<LiveLayerView>.weakObjects()
    private lazy var ci = CIContext()

    func start(_ source: ShareSource) async {
        stop()
        generation += 1
        let mine = generation
        self.source = source
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard mine == generation else { return }
            let filter: SCContentFilter
            switch source {
            case .display(let id, _):
                guard let display = content.displays.first(where: { $0.displayID == id }) else { state = .gone; return }
                size = display.frame.size
                // Without Bema's own windows: its drawings are already on the preview, and a preview of
                // itself would repeat forever.
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            case .window(let id, _, _, _):
                guard let window = content.windows.first(where: { $0.windowID == id }) else { state = .gone; return }
                size = window.frame.size
                filter = SCContentFilter(desktopIndependentWindow: window)
            }
            let new = SCStream(filter: filter, configuration: configuration(), delegate: self)
            try new.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
            try await new.startCapture()
            guard mine == generation else { try? await new.stopCapture(); return }
            stream = new
            state = .live
            watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            }
        } catch {
            guard mine == generation else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        generation += 1
        watch?.invalidate(); watch = nil
        if let old = stream { Task { try? await old.stopCapture() } }
        stream = nil
        source = nil
        frame = nil
        snapshotCache = nil
        state = .idle
        for view in views.allObjects { view.show(nil) }
    }

    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        // A display is only previewed (people see the real one); a window is what the audience sees.
        let pixels = ShareRules.captureSize(points: size, scale: scale, maxWidth: source?.isDisplay == true ? 2560 : 3840)
        c.width = Int(pixels.width)
        c.height = Int(pixels.height)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.queueDepth = 5
        c.showsCursor = true
        c.capturesAudio = false
        return c
    }

    /// Follows the source while it's shared: resized, minimised, closed or unplugged.
    private func follow() {
        guard stream != nil, let source else { return }
        switch source {
        case .display(let id, _):
            if NSScreen.screens.contains(where: { $0.displayID == id }) == false { lost(.gone) }
        case .window(let id, _, _, _):
            let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
            guard let info, let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return lost(.gone) }
            let onScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
            let next: State = onScreen ? .live : .hidden
            if state != next { state = next }
            let now = CGSize(width: b["Width"] ?? size.width, height: b["Height"] ?? size.height)
            if onScreen, now != size, now.width > 0, now.height > 0 {
                size = now
                let config = configuration()
                Task { [stream] in try? await stream?.updateConfiguration(config) }
            }
        }
    }

    private func lost(_ why: State) {
        watch?.invalidate(); watch = nil
        if let old = stream { Task { try? await old.stopCapture() } }
        stream = nil
        state = why
    }

    // MARK: Pictures

    func attach(_ view: LiveLayerView) {
        views.add(view)
        view.show(frame)
    }

    private func received(_ buffer: CVPixelBuffer) {
        guard source != nil else { return }
        frame = buffer
        frameNumber += 1
        for view in views.allObjects { view.show(buffer) }
    }

    /// The latest picture, for the magnifier.
    func snapshot() -> NSImage? {
        if let snapshotCache, snapshotCache.0 == frameNumber { return snapshotCache.1 }
        guard let frame else { return nil }
        let image = CIImage(cvPixelBuffer: frame)
        guard let cg = ci.createCGImage(image, from: image.extent) else { return nil }
        let result = NSImage(cgImage: cg, size: image.extent.size)
        snapshotCache = (frameNumber, result)
        return result
    }
}

extension ShareCapture: SCStreamOutput, SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        // Delivered on the main queue.
        MainActor.assumeIsolated { if stream === self.stream || self.stream == nil { received(buffer) } }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard stream === self.stream else { return }
            // Stopped from macOS's own screen-recording menu, or the source went away.
            self.lost((error as? SCStreamError)?.code == .userStopped ? .failed("Screen sharing was stopped from the macOS menu bar.") : .gone)
        }
    }
}

/// Draws the captured frames directly from their surfaces, without copying.
final class LiveLayerView: NSView {
    private var held: CVPixelBuffer?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ buffer: CVPixelBuffer?) {
        held = buffer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = buffer.flatMap { CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() }
        CATransaction.commit()
    }
}

struct LivePicture: NSViewRepresentable {
    let capture: ShareCapture
    func makeNSView(context: Context) -> LiveLayerView {
        let view = LiveLayerView(frame: .zero)
        capture.attach(view)
        return view
    }
    func updateNSView(_ nsView: LiveLayerView, context: Context) {}
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

// MARK: - The show

/// Presents a display or a window the way the other controllers present a deck, as a show with one slide.
/// A display is shown as it is, with Bema's layer over it. A window is shown live in Bema's stage window,
/// with the layer inside it, so sharing that window on a call carries the drawings too.
@MainActor
final class ScreenShareController: SlideshowController {
    nonisolated let appName = "Bema"
    nonisolated let bundleID = Bundle.main.bundleIdentifier ?? ""
    nonisolated let supportsScreenStates = false

    let source: ShareSource
    let capture = ShareCapture()
    private weak var model: PresenterModel?
    private var stage: StageWindow?
    private var running = false

    init(source: ShareSource, model: PresenterModel) {
        self.source = source
        self.model = model
    }

    func startShow(on screen: NSScreen, from slide: Int, fullScreen: Bool) async throws -> Bool {
        if !source.isDisplay, let model {
            stage?.orderOut(nil)
            let window = StageWindow(on: screen, fullScreen: fullScreen, source: capture.size, title: source.name)
            window.contentView = NSHostingView(rootView: StageView(capture: capture).environmentObject(model))
            window.orderFrontRegardless()
            stage = window
        }
        running = true
        return true
    }

    func endShow() async throws { hideStage() }

    /// However the show ended, the audience's window goes with it.
    func hideStage() {
        running = false
        stage?.orderOut(nil)
        stage = nil
    }

    func status() async throws -> ShowStatus {
        guard running else { return .notRunning }
        switch capture.state {
        case .gone, .failed, .idle: return .presentationClosed
        case .live, .hidden: break
        }
        let frame: CGRect?
        switch source {
        case .display(let id, _):
            frame = NSScreen.screens.first { $0.displayID == id }?.frame
        case .window:
            // The person closed the stage window: that ends the show.
            guard let stage, stage.isVisible || stage.isMiniaturized else { return .notRunning }
            stage.follow(source: capture.size)
            frame = stage.frame
        }
        return .running(slide: 1, black: false, white: false, done: false, frame: frame)
    }

    // One "slide", and no deck behind it.
    func open(_ url: URL) async throws {}
    func readSlides() async throws -> [SlideInfo]? { nil }
    func exportPDF(to pdfURL: URL) async throws {}
    func writeNotes(_ notes: [Int: String]) async throws -> Set<Int> { [] }
    func next() async throws {}
    func previous() async throws {}
    func goTo(_ slide: Int) async throws {}
    func setScreen(_ state: PowerPointController.ScreenState) async throws {}
    func activePresentationURL() async -> URL? { nil }
    func openPresentationURLs() async -> [URL]? { [] }
}

/// What the audience sees of a shared window: the live picture with Bema's layer over it.
struct StageView: View {
    @ObservedObject var capture: ShareCapture

    var body: some View {
        ZStack {
            Color.black
            ZStack {
                LivePicture(capture: capture)
                AudienceLayer()
            }
            .aspectRatio(capture.size.width / max(capture.size.height, 1), contentMode: .fit)
        }
        .ignoresSafeArea()
    }
}

/// The window holding `StageView`: an ordinary window to share on a call, or a cover over a whole display.
final class StageWindow: NSPanel {
    private let covers: Bool

    init(on screen: NSScreen, fullScreen: Bool, source: CGSize, title: String) {
        covers = fullScreen
        super.init(contentRect: fullScreen ? screen.frame : ShareRules.stageFrame(source: source, in: screen.visibleFrame),
                   styleMask: fullScreen ? [.borderless, .nonactivatingPanel] : [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        self.title = "Bema · \(title)"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = .black
        // This is the audience's window: sharing apps must be able to see it.
        sharingType = .readOnly
        if fullScreen {
            setFrame(screen.frame, display: true)
            level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            hasShadow = false
            // Clicks reach whatever is underneath.
            ignoresMouseEvents = true
        } else {
            isFloatingPanel = false
            level = .normal
            follow(source: source)
        }
    }

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    /// The covering window goes over the menu bar too.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        covers ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    /// Keeps the source's shape when it's resized.
    func follow(source: CGSize) {
        guard !covers, source.width > 0, source.height > 0, contentAspectRatio != source else { return }
        contentAspectRatio = source
        let content = contentRect(forFrameRect: frame)
        let height = (content.width * source.height / source.width).rounded()
        guard abs(height - content.height) > 1 else { return }
        setContentSize(NSSize(width: content.width, height: height))
    }
}
