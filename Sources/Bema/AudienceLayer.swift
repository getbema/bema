import AVFoundation
import SwiftUI

/// Everything Bema draws over the slide on the audience display.
struct AudienceLayer: View {
    var body: some View {
        ZStack {
            AnnotationCanvas(audience: true)
            CameraBubble()
            PollOverlay()
            CaptionsBar()
            ScreenBlank()
        }
    }
}

/// Black or white screen, drawn by Bema when the presentation app can't do it itself (Keynote).
struct ScreenBlank: View {
    @EnvironmentObject private var model: PresenterModel

    var body: some View {
        if !model.app.supportsScreenStates && model.audience != .normal {
            Rectangle().fill(model.audience == .black ? Color.black : Color.white)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Camera bubble

@MainActor
final class CameraModel: ObservableObject {
    static let shared = CameraModel()

    enum Corner: String, CaseIterable, Identifiable {
        case bottomRight, bottomLeft, topRight, topLeft
        var id: String { rawValue }
        var label: String {
            switch self {
            case .bottomRight: return "Bottom right"
            case .bottomLeft: return "Bottom left"
            case .topRight: return "Top right"
            case .topLeft: return "Top left"
            }
        }
        var isLeft: Bool { self == .bottomLeft || self == .topLeft }
        var isTop: Bool { self == .topRight || self == .topLeft }
    }

    /// The camera bubble on the audience slide.
    @Published var enabled = false { didSet { update() } }
    /// The self-view window (only you see it; hidden from screen sharing).
    @Published var selfViewOpen = false { didSet { update() } }
    @Published var selfViewRound: Bool = UserDefaults.standard.bool(forKey: "selfViewRound") {
        didSet { UserDefaults.standard.set(selfViewRound, forKey: "selfViewRound") }
    }
    @Published var corner: Corner = Corner(rawValue: UserDefaults.standard.string(forKey: "cameraCorner") ?? "") ?? .bottomRight {
        didSet { UserDefaults.standard.set(corner.rawValue, forKey: "cameraCorner") }
    }
    @Published var size: Double = UserDefaults.standard.object(forKey: "cameraSize") as? Double ?? 0.2 {
        didSet { UserDefaults.standard.set(size, forKey: "cameraSize") }
    }
    /// The bubble's centre on the slide (0...1 across and down) once it's dragged out of a corner.
    @Published private(set) var spot: CGPoint? = CameraModel.savedSpot {
        didSet { UserDefaults.standard.set(spot.map { [Double($0.x), Double($0.y)] }, forKey: "cameraSpot") }
    }
    private static var savedSpot: CGPoint? {
        guard let p = UserDefaults.standard.array(forKey: "cameraSpot") as? [Double], p.count == 2 else { return nil }
        return CGPoint(x: p[0], y: p[1])
    }

    /// The corner the bubble is in; nil when it was dragged somewhere else.
    var cornerChoice: Corner? {
        get { spot == nil ? corner : nil }
        set { if let newValue { corner = newValue; spot = nil } }
    }

    /// Moves the bubble's centre to a point on a slide of this size, into a corner when it's close to one.
    func move(to center: CGPoint, in slide: CGSize) {
        guard slide.width > 0, slide.height > 0 else { return }
        if let near = CameraPlacement.corner(near: center, in: slide, size: size) {
            cornerChoice = near
        } else {
            let f = CameraPlacement.frame(in: slide, size: size, corner: corner,
                                          spot: CGPoint(x: center.x / slide.width, y: center.y / slide.height))
            spot = CGPoint(x: f.midX / slide.width, y: f.midY / slide.height)
        }
    }

    @Published private(set) var error: String?
    /// The camera the person picked (its unique id); nil uses the system default.
    @Published var cameraID: String? = UserDefaults.standard.string(forKey: "cameraID") {
        didSet {
            UserDefaults.standard.set(cameraID, forKey: "cameraID")
            if configured { configureInput() }
        }
    }

    let session = AVCaptureSession()
    private var configured = false
    /// Starting and stopping run here in order, so a quick off-on can't leave the camera in the wrong state.
    private let queue = DispatchQueue(label: "bema.camera")

    /// macOS's own video effects menu (Edge Light, Portrait, Studio Light, reactions). These effects
    /// belong to macOS and apply while Bema uses the camera; Bema can only open the menu.
    static func showVideoEffects() {
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }

    /// The camera runs while the bubble or the self view needs it.
    private func update() {
        if enabled || selfViewOpen { start() } else { stop() }
    }

    private var needed: Bool { enabled || selfViewOpen }

    private func start() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                error = "The camera needs access: System Settings → Privacy & Security → Camera."
                enabled = false
                return
            }
            // Turned off again while macOS was asking.
            guard needed else { return }
            if !configured {
                guard configureInput() else { enabled = false; return }
                configured = true
            }
            error = nil
            let session = self.session
            queue.async { if !session.isRunning { session.startRunning() } }
        }
    }

    /// Puts the chosen camera (or the default one) into the session. Returns false when there's none.
    @discardableResult
    private func configureInput() -> Bool {
        let available = CaptureDevices.cameras()
        let chosen = DeviceChoice.resolve(saved: cameraID, available: available).flatMap { AVCaptureDevice(uniqueID: $0) }
        guard let device = chosen ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            error = "No camera found."
            return false
        }
        let session = self.session
        queue.sync {
            session.beginConfiguration()
            session.sessionPreset = .high
            for old in session.inputs { session.removeInput(old) }
            if session.canAddInput(input) { session.addInput(input) }
            session.commitConfiguration()
        }
        error = nil
        return true
    }

    private func stop() {
        let session = self.session
        queue.async { if session.isRunning { session.stopRunning() } }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    /// Only a picture: the mouse goes to whatever is drawn around it.
    final class PictureView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = PictureView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer = layer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// A round webcam view on the audience slide, for recorded or hybrid talks.
struct CameraBubble: View {
    @ObservedObject private var camera = CameraModel.shared

    var body: some View {
        GeometryReader { geo in
            if camera.enabled {
                let frame = CameraPlacement.frame(in: geo.size, size: camera.size, corner: camera.corner, spot: camera.spot)
                CameraFace(session: camera.session, diameter: frame.width)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Poll on the audience screen

struct PollOverlay: View {
    @ObservedObject private var poll = PollModel.shared
    @ObservedObject private var server = RemoteServer.shared

    var body: some View {
        GeometryReader { geo in
            if poll.onScreen {
                let w = max(260, geo.size.width * 0.32)
                let scale = w / 320
                VStack(alignment: .leading, spacing: 12 * scale) {
                    Text(poll.question)
                        .font(.system(size: 20 * scale, weight: .bold))
                        .foregroundStyle(Color(hex: 0x14161B))
                        .fixedSize(horizontal: false, vertical: true)
                    if poll.showResults {
                        ForEach(Array(poll.options.enumerated()), id: \.offset) { i, option in
                            let count = poll.votes.indices.contains(i) ? poll.votes[i] : 0
                            let share = poll.totalVotes > 0 ? Double(count) / Double(poll.totalVotes) : 0
                            VStack(alignment: .leading, spacing: 4 * scale) {
                                HStack {
                                    Text(option).font(.system(size: 15 * scale, weight: .semibold))
                                    Spacer()
                                    Text("\(Int((share * 100).rounded()))%").font(.system(size: 14 * scale, weight: .bold)).monospacedDigit()
                                }
                                .foregroundStyle(Color(hex: 0x14161B))
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color(hex: 0xE6E8EC))
                                        Capsule().fill(Theme.accent).frame(width: g.size.width * share)
                                    }
                                }
                                .frame(height: 10 * scale)
                                .animation(.easeOut(duration: 0.4), value: share)
                            }
                        }
                    }
                    HStack(spacing: 12 * scale) {
                        if let url = server.pollURL, let qr = RemoteServer.qrCode(for: url.absoluteString) {
                            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 92 * scale, height: 92 * scale)
                        }
                        VStack(alignment: .leading, spacing: 4 * scale) {
                            Text("Scan to vote").font(.system(size: 15 * scale, weight: .bold))
                            Text("\(poll.totalVotes) vote\(poll.totalVotes == 1 ? "" : "s")").font(.system(size: 13 * scale)).monospacedDigit()
                            Text("Same Wi-Fi as the presenter").font(.system(size: 11 * scale)).opacity(0.6)
                        }
                        .foregroundStyle(Color(hex: 0x14161B))
                    }
                }
                .padding(18 * scale)
                .frame(width: w, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16 * scale).fill(.white))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                .padding(geo.size.width * 0.025)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .environment(\.layoutDirection, poll.question.isRightToLeft ? .rightToLeft : .leftToRight)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Self view

/// Your own camera in a small floating window that only you see: it's excluded from screen sharing,
/// recordings and screenshots, floats above the slideshow and your call app, and is mirrored.
struct SelfViewWindow: View {
    @ObservedObject private var camera = CameraModel.shared
    @State private var hovering = false
    /// What the button under the pointer does, shown in the view (tooltips don't appear reliably on a
    /// floating window while another app is active).
    @State private var hint: String?
    @State private var cameras: [DeviceChoice.Device] = []

    var body: some View {
        ZStack {
            // Only the picture takes the round or rounded shape; the controls sit on top unclipped, so
            // in circle mode none of them are cut off at the edges.
            ZStack {
                Color.black
                CameraPreview(session: camera.session)
                if let error = camera.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(.white).multilineTextAlignment(.center).padding(12)
                }
            }
            .clipShape(camera.selfViewRound ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 14)))
            // Drag anywhere to move; controls appear on hover.
            WindowDragArea()
            if hovering { controls }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0; if !$0 { hint = nil } }
        .background(SelfViewConfigurator())
        .frame(minWidth: 192, minHeight: 144)  // the hover controls fit in one row
        .ignoresSafeArea()
        .onAppear { camera.selfViewOpen = true }
        .onDisappear { camera.selfViewOpen = false }
    }

    /// Shown while the pointer is over the self view.
    var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    cameraMenu
                    audienceMenu
                    SelfViewButton(symbol: camera.selfViewRound ? "rectangle" : "circle",
                                   help: camera.selfViewRound ? "Make it a rectangle" : "Make it a circle", hint: $hint) {
                        camera.selfViewRound.toggle()
                    }
                    SelfViewButton(symbol: "web.camera", help: "Move it just under the camera", hint: $hint) { SelfViewWindowRef.placeUnderCamera() }
                    SelfViewButton(symbol: "sun.max", help: "Light and effects: Edge Light, Studio Light, Portrait", hint: $hint) { CameraModel.showVideoEffects() }
                    SelfViewButton(symbol: "xmark", help: "Close the self view", hint: $hint) { SelfViewWindowRef.close() }
                }
                .padding(3)
                .background(Capsule().fill(.black.opacity(0.78)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
            }
            Spacer(minLength: 0)
            Label(hint ?? "Only you see this", systemImage: hint == nil ? "eye.slash" : "info.circle")
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(0.78)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                .foregroundStyle(.white)
        }
        .padding(6)
    }

    private var audienceMenu: some View {
        Menu { CameraBubbleMenu(camera: camera) } label: {
            SelfViewIcon(symbol: camera.enabled ? "person.crop.circle.fill" : "person.crop.circle")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { hint = $0 ? "What the audience sees: show your camera, its corner and size" : nil }
        .help("Your camera on the slides: show it, move it, resize it")
        .accessibilityLabel("Your camera on the slides")
    }

    private var cameraMenu: some View {
        Menu {
            Section("Camera") {
                Button { camera.cameraID = nil } label: {
                    let name = "System default" + (CaptureDevices.defaultCameraName.map { " (\($0))" } ?? "")
                    if DeviceChoice.resolve(saved: camera.cameraID, available: cameras) == nil { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
                ForEach(cameras) { device in
                    Button { camera.cameraID = device.id } label: {
                        if DeviceChoice.resolve(saved: camera.cameraID, available: cameras) == device.id { Label(device.name, systemImage: "checkmark") } else { Text(device.name) }
                    }
                }
            }
        } label: {
            SelfViewIcon(symbol: "video")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .onHover { inside in
            if inside { cameras = CaptureDevices.cameras() }
            hint = inside ? "Camera: \(DeviceChoice.label(saved: camera.cameraID, available: cameras, defaultName: CaptureDevices.defaultCameraName)). Click to switch" : nil
        }
        .help("Choose the camera")
    }
}

private struct SelfViewIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(.white.opacity(0.14)))
            .contentShape(Circle())
    }
}

private struct SelfViewButton: View {
    let symbol: String
    let help: String
    @Binding var hint: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) { SelfViewIcon(symbol: symbol) }
            .buttonStyle(.plain)
            .help(help)
            .onHover { hint = $0 ? help : nil }
            .accessibilityLabel(help)
    }
}

/// Opens and closes the self view. The window is looked up by its scene id every time: SwiftUI can
/// reuse the same window when it reopens, so a reference kept from the first opening went stale and
/// the X, the toolbar button and the menu stopped closing it.
@MainActor
enum SelfViewWindowRef {
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("selfview") == true }
    }

    static var isVisible: Bool { window?.isVisible ?? false }

    /// SwiftUI's window opener, kept from the first Bema view that appears, so the self view can
    /// open even after the main window was closed (from the menu bar, ⌥⌘V or a bema:// link).
    static var opener: OpenWindowAction?

    static func open() {
        if let window, !window.isVisible { window.makeKeyAndOrderFront(nil) }
        if let opener { opener(id: "selfview") }
        else { NotificationCenter.default.post(name: .openSelfView, object: nil) }
        CameraModel.shared.selfViewOpen = true
    }

    static func close() {
        window?.close()
        closed()
    }

    static func toggle() {
        switch SelfViewToggle.action(windowVisible: isVisible) {
        case .close: close()
        case .open: open()
        }
    }

    static func closed() {
        CameraModel.shared.selfViewOpen = false
    }

    /// Top centre of the display with the built-in camera, just below the menu bar.
    static func placeUnderCamera() {
        guard let w = window else { return }
        let screen = NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("built-in") } ?? NSScreen.main ?? w.screen
        guard let vf = screen?.visibleFrame else { return }
        let size = w.frame.size
        w.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 8, width: size.width, height: size.height),
                   display: true, animate: true)
    }
}

/// Borderless look, floating, on every Space, and never captured by screen sharing.
private struct SelfViewConfigurator: NSViewRepresentable {
    final class Probe: NSView {
        private var closeObserver: NSObjectProtocol?
        deinit { if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) } }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            CameraModel.shared.selfViewOpen = true
            // SwiftUI's onDisappear doesn't always run when a Window scene closes; without this the
            // camera kept running and Bema thought the self view was still open.
            if closeObserver == nil {
                closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                    MainActor.assumeIsolated { SelfViewWindowRef.closed() }
                }
            }
            w.sharingType = .none
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.standardWindowButton(.closeButton)?.isHidden = true
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = true
            w.hidesOnDeactivate = false
            w.isMovableByWindowBackground = true
            w.aspectRatio = NSSize(width: 4, height: 3)
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
