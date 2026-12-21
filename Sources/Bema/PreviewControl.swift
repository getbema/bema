import AppKit
import SwiftUI

/// Clicking the live picture clicks the shared screen: which clicks are taken, where they land, and when
/// the pointer comes back. macOS is reached only through the closures, so whole clicks can be tested.
///
/// A press on the picture is swallowed and pressed again at the matching spot, which takes the pointer
/// there. It stays while the button is down, so drags are real drags, and comes back on release.
@MainActor
final class PreviewClicks {
    enum Target: Equatable {
        /// Not on the picture: the event goes on as usual.
        case none
        /// On the picture, but something of Bema's or another app covers that spot.
        case covered
        case point(CGPoint)
    }

    /// Marks Bema's own events, so they aren't taken again.
    static let mark: Int64 = 0x42656D61

    /// Where a point on any display lands. Everything is in Core Graphics' global coordinates (y down).
    var target: (CGPoint) -> Target = { _ in .none }
    /// The picture's frame and the shared source's frame, now.
    var picture: () -> CGRect? = { nil }
    var source: () -> CGRect? = { nil }
    var post: (CGEvent) -> Void = { _ in }
    var movePointer: (CGPoint) -> Void = { _ in }
    var covered: () -> Void = {}
    /// Called when the pointer is back from the shared screen.
    var returned: () -> Void = {}

    private(set) var pressed: CGMouseButton?
    private var last = CGPoint.zero
    private var clicks: Int64 = 0
    private var lastDown: (time: TimeInterval, point: CGPoint, button: CGMouseButton)?

    /// The same spot in another rectangle.
    static func map(_ p: CGPoint, from a: CGRect, to b: CGRect) -> CGPoint? {
        guard a.width > 0, a.height > 0, a.contains(p) else { return nil }
        return CGPoint(x: b.minX + (p.x - a.minX) / a.width * b.width, y: b.minY + (p.y - a.minY) / a.height * b.height)
    }

    /// Returns true when the event was taken and must go no further.
    func handle(_ type: CGEventType, _ event: CGEvent, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.mark else { return false }
        switch type {
        case .leftMouseDown, .rightMouseDown:
            guard pressed == nil else { return false }
            switch target(event.location) {
            case .none: return false
            case .covered: covered(); return false
            case .point(let p): press(type == .leftMouseDown ? .left : .right, event, at: p, now); return true
            }
        case .leftMouseDragged, .rightMouseDragged:
            guard pressed != nil else { return false }
            // Queued from before the pointer moved over: its spot on the picture means nothing there.
            if picture()?.contains(event.location) == true { return true }
            last = event.location
            return false
        case .leftMouseUp, .rightMouseUp:
            guard let pressed, (pressed == .left) == (type == .leftMouseUp) else { return false }
            release(event)
            return true
        case .scrollWheel:
            guard pressed == nil, case .point(let p) = target(event.location) else { return false }
            send(event, at: p)
            return true
        default:
            return false
        }
    }

    private func press(_ button: CGMouseButton, _ event: CGEvent, at p: CGPoint, _ now: TimeInterval) {
        // The pointer goes back and forth between clicks, so macOS can't count double-clicks itself.
        if let l = lastDown, l.button == button, now - l.time < NSEvent.doubleClickInterval, hypot(l.point.x - p.x, l.point.y - p.y) < 8 {
            clicks += 1
        } else {
            clicks = 1
        }
        lastDown = (now, p, button)
        pressed = button
        last = p
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) { send(move, at: p) }
        send(event, at: p, clicks: clicks)
    }

    private func release(_ event: CGEvent) {
        send(event, at: last, clicks: clicks)
        pressed = nil
        let end = last
        // After the app has handled the release where the pointer was.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, pressed == nil else { return }
            if let source = source(), let picture = picture(), let back = Self.map(end, from: source, to: picture) { movePointer(back) }
            returned()
        }
    }

    /// Lets go of a button held on the shared screen, when the picture goes away or a release was missed.
    func letGo() {
        guard let button = pressed else { return }
        if let up = CGEvent(mouseEventSource: nil, mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                            mouseCursorPosition: last, mouseButton: button) { send(up, at: last, clicks: clicks) }
        pressed = nil
    }

    private func send(_ event: CGEvent, at p: CGPoint, clicks: Int64? = nil) {
        guard let copy = event.copy() else { return }
        copy.location = p
        copy.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        if let clicks { copy.setIntegerValueField(.mouseEventClickState, value: clicks) }
        post(copy)
    }
}

extension ShareSource {
    /// Where the source is, in Core Graphics' global coordinates.
    var globalFrame: CGRect? {
        switch self {
        case .display(let id, _):
            let frame = CGDisplayBounds(id)
            return frame.isEmpty ? nil : frame
        case .window(let id, _, _, _):
            guard let info = Self.info(id), info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// Whether a click that would land on this window number reaches the source. On a display that's any
    /// window but Bema's own; for a shared window it's that window or its app's menus and dialogs.
    func takesClicks(on window: Int, ownWindow: Bool) -> Bool {
        if ownWindow { return false }
        guard case .window(let id, _, _, _) = self else { return true }
        if window == Int(id) { return true }
        guard let owner = Self.info(id)?[kCGWindowOwnerPID as String] as? Int else { return false }
        return Self.info(CGWindowID(clamping: window))?[kCGWindowOwnerPID as String] as? Int == owner
    }

    private static func info(_ id: CGWindowID) -> [String: Any]? {
        (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
    }
}

/// Lies over the live picture and passes clicks on it to the shared screen. The clicks are taken before
/// they reach Bema: a click Bema received would bring it forward and close menus open on the shared screen.
/// Listens only while the pointer is over the picture, and only to buttons and scrolling, never to keys.
final class PreviewControlView: NSView {
    let clicks = PreviewClicks()
    var source: ShareSource?
    var enabled = false { didSet { if enabled != oldValue { update() } } }
    /// Parts of the picture that keep their own mouse handling (the camera bubble), in this view's space.
    var keeps: (CGPoint, CGSize) -> Bool = { _, _ in false }

    private var tap: CFMachPort?
    private var loop: CFRunLoopSource?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clicks.target = { [weak self] in self?.target(at: $0) ?? .none }
        clicks.picture = { [weak self] in self?.globalFrame }
        clicks.source = { [weak self] in self?.source?.globalFrame }
        // By default macOS ignores the real mouse for a moment after a posted event, which could lose a release.
        let from = CGEventSource(stateID: .hidSystemState)
        from?.localEventsSuppressionInterval = 0
        from?.userData = PreviewClicks.mark
        clicks.post = { event in
            let flags = event.flags
            event.setSource(from)
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
        clicks.movePointer = {
            CGWarpMouseCursorPosition($0)
            // Without this macOS ignores the mouse for a moment after moving the pointer.
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        clicks.returned = { [weak self] in self?.update() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { update() }
    override func mouseExited(with event: NSEvent) { update() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { update() }
    }

    // MARK: Where things are

    private static var mainHeight: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private var globalFrame: CGRect? {
        guard let window else { return nil }
        let r = window.convertToScreen(convert(bounds, to: nil))
        return CGRect(x: r.minX, y: Self.mainHeight - r.maxY, width: r.width, height: r.height)
    }

    private func target(at p: CGPoint) -> PreviewClicks.Target {
        guard enabled, let window, window.attachedSheet == nil, let source, let picture = globalFrame, picture.contains(p),
              Self.window(at: p) == window.windowNumber,
              !keeps(CGPoint(x: p.x - picture.minX, y: p.y - picture.minY), picture.size) else { return .none }
        guard let frame = source.globalFrame, let spot = PreviewClicks.map(p, from: picture, to: frame) else { return .covered }
        let hit = Self.window(at: spot)
        return source.takesClicks(on: hit, ownWindow: NSApp.window(withWindowNumber: hit) != nil) ? .point(spot) : .covered
    }

    /// The window a click there would reach (macOS skips click-through ones, such as Bema's layer).
    private static func window(at p: CGPoint) -> Int {
        NSWindow.windowNumber(at: NSPoint(x: p.x, y: mainHeight - p.y), belowWindowWithWindowNumber: 0)
    }

    // MARK: Listening

    private func update() {
        if !enabled || window == nil { return stop() }
        if clicks.pressed != nil { return }  // the pointer is over on the shared screen
        let inside = CGEvent(source: nil).map { globalFrame?.contains($0.location) == true } ?? false
        inside ? listen() : stop()
    }

    private func listen() {
        if let tap { return CGEvent.tapEnable(tap: tap, enable: true) }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            nonisolated(unsafe) let event = event
            let view = Unmanaged<PreviewControlView>.fromOpaque(info).takeUnretainedValue()
            // The tap runs on the main run loop.
            let taken = MainActor.assumeIsolated { view.received(type, event) }
            return taken ? nil : Unmanaged.passUnretained(event)
        }
        // Nil without the Accessibility permission.
        guard let new = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = new
        loop = CFMachPortCreateRunLoopSource(nil, new, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
    }

    private func received(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // A release may have gone by meanwhile.
            if let button = clicks.pressed, !CGEventSource.buttonState(.hidSystemState, button: button) { clicks.letGo() }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        return clicks.handle(type, event)
    }

    func stop() {
        clicks.letGo()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopRemoveSource(CFRunLoopGetMain(), loop, .commonModes) }
        tap = nil
        loop = nil
    }
}

struct PreviewControlLayer: NSViewRepresentable {
    let source: ShareSource
    let enabled: Bool
    let keeps: (CGPoint, CGSize) -> Bool
    let covered: () -> Void

    func makeNSView(context: Context) -> PreviewControlView { PreviewControlView(frame: .zero) }
    func updateNSView(_ view: PreviewControlView, context: Context) {
        view.source = source
        view.keeps = keeps
        view.clicks.covered = covered
        view.enabled = enabled
    }
    static func dismantleNSView(_ view: PreviewControlView, coordinator: ()) { view.stop() }
}

/// The live picture's click layer: on with the plain pointer, off while a pointer tool uses the mouse.
struct PreviewControl: View {
    @EnvironmentObject private var model: PresenterModel
    @ObservedObject private var camera = CameraModel.shared
    @ObservedObject var capture: ShareCapture
    @AppStorage(PreviewControlToggle.key) private var on = true

    var body: some View {
        if let source = model.share {
            PreviewControlLayer(source: source, enabled: on && model.accessibilityGranted && model.tool == .none && capture.state == .live,
                                keeps: { [camera] in camera.enabled && Self.bubble(camera, takes: $0, in: $1) },
                                covered: { [model] in model.notice = Self.coveredNotice(source) })
        }
    }

    /// The camera bubble and its handle keep the mouse, to be moved and resized.
    static func bubble(_ camera: CameraModel, takes p: CGPoint, in slide: CGSize) -> Bool {
        let frame = CameraPlacement.frame(in: slide, size: camera.size, corner: camera.corner, spot: camera.spot)
        let handle = CameraPlacement.handle(of: frame, in: slide)
        return hypot(p.x - frame.midX, p.y - frame.midY) <= frame.width / 2 || hypot(p.x - handle.x, p.y - handle.y) <= 13
    }

    static func coveredNotice(_ source: ShareSource) -> String {
        source.isDisplay ? "Bema's own window covers that spot on the shared screen. Move Bema to another display to click there from here."
                         : "Another window covers that spot of the shared window. Move it aside to click there from here."
    }
}

/// Turns clicking through the live picture on and off, or asks for the permission it needs.
struct PreviewControlToggle: View {
    static let key = "previewControl"
    let source: ShareSource
    let allowed: Bool
    @AppStorage(key) private var on = true

    var body: some View {
        Button {
            if allowed { on.toggle() } else { on = true; PowerPointController.requestAccessibility() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "cursorarrow.click.2" : "cursorarrow.slash")
                Text(label)
            }
            .font(.system(size: 12, weight: .medium)).fixedSize()
            .foregroundStyle(active ? Theme.accent : Theme.muted)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(active ? Theme.selected : Theme.raised))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("Click through to the shared \(thing)").accessibilityValue(active ? "On" : "Off")
    }

    private var active: Bool { on && allowed }
    private var thing: String { source.isDisplay ? "screen" : "window" }
    private var label: String { !allowed ? "Allow clicks…" : on ? "Clicks go through" : "Clicks off" }
    private var help: String {
        if !allowed { return "Bema needs macOS's Accessibility permission to click the shared \(thing) for you" }
        return on ? "Click, drag and scroll on this picture to use the shared \(thing). Click here to turn that off."
                  : "Turn on to use the shared \(thing) by clicking, dragging and scrolling on this picture"
    }
}
