import SwiftUI
import XCTest
@testable import Bema

/// Whole clicks, with made-up displays: nothing is posted to macOS and the real pointer never moves.
@MainActor
final class PreviewClicksTests: XCTestCase {
    private let picture = CGRect(x: 100, y: 100, width: 800, height: 450)
    private let display = CGRect(x: -1600, y: 0, width: 1600, height: 900)
    private var clicks: PreviewClicks!
    private var sent: [(type: CGEventType, at: CGPoint, clicks: Int64)] = []
    private var pointer: CGPoint?
    private var covered = false

    override func setUp() async throws {
        sent = []; pointer = nil; covered = false
        let c = PreviewClicks()
        let picture = picture, display = display
        c.picture = { picture }
        c.source = { display }
        c.target = { PreviewClicks.map($0, from: picture, to: display).map { .point($0) } ?? .none }
        c.post = { [weak self] in
            XCTAssertEqual($0.getIntegerValueField(.eventSourceUserData), PreviewClicks.mark)
            self?.sent.append(($0.type, $0.location, $0.getIntegerValueField(.mouseEventClickState)))
        }
        c.movePointer = { [weak self] in self?.pointer = $0 }
        c.covered = { [weak self] in self?.covered = true }
        clicks = c
    }

    private func event(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat) throws -> CGEvent {
        let right = [.rightMouseDown, .rightMouseUp, .rightMouseDragged].contains(type)
        return try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: right ? .right : .left))
    }
    private func send(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat, now: TimeInterval = 0) throws -> Bool {
        clicks.handle(type, try event(type, x, y), now: now)
    }

    func testMapsToTheSameSpot() {
        XCTAssertEqual(PreviewClicks.map(CGPoint(x: 500, y: 325), from: picture, to: display), CGPoint(x: -800, y: 450))
        XCTAssertEqual(PreviewClicks.map(CGPoint(x: -800, y: 450), from: display, to: picture), CGPoint(x: 500, y: 325))
        XCTAssertNil(PreviewClicks.map(CGPoint(x: 99, y: 325), from: picture, to: display))
    }

    func testAClickLandsOnTheSharedScreenAndThePointerComesBack() async throws {
        XCTAssertTrue(try send(.leftMouseDown, 500, 325))
        XCTAssertTrue(try send(.leftMouseUp, -800, 450))
        XCTAssertEqual(sent.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp])
        XCTAssertTrue(sent.allSatisfy { $0.at == CGPoint(x: -800, y: 450) })
        XCTAssertNil(pointer, "not before the app has seen the release")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(pointer, CGPoint(x: 500, y: 325))
    }

    func testDoubleClicksAreCounted() throws {
        for (time, x) in [(0.0, 500.0), (0.1, 501.0), (5.0, 500.0)] {
            _ = try send(.leftMouseDown, x, 325, now: time)
            _ = try send(.leftMouseUp, -800, 450)
        }
        XCTAssertEqual(sent.filter { $0.type == .leftMouseDown }.map(\.clicks), [1, 2, 1])
        XCTAssertEqual(sent.filter { $0.type == .leftMouseUp }.map(\.clicks), [1, 2, 1])
    }

    func testADragIsARealDragAndThePointerComesBackToItsEnd() async throws {
        _ = try send(.leftMouseDown, 500, 325)
        XCTAssertTrue(try send(.leftMouseDragged, 503, 325), "left over from before the pointer moved over")
        XCTAssertFalse(try send(.leftMouseDragged, -600, 450), "the app gets the real drag")
        XCTAssertTrue(try send(.leftMouseUp, -600, 450))
        XCTAssertEqual(sent.last?.at, CGPoint(x: -600, y: 450))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(pointer, CGPoint(x: 600, y: 325))
    }

    func testRightClicksAndScrollingGoThrough() throws {
        _ = try send(.rightMouseDown, 500, 325)
        XCTAssertFalse(try send(.leftMouseUp, -800, 450), "another button's release")
        _ = try send(.rightMouseUp, -800, 450)
        XCTAssertEqual(sent.map(\.type), [.mouseMoved, .rightMouseDown, .rightMouseUp])
        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -30, wheel2: 0, wheel3: 0))
        scroll.location = CGPoint(x: 500, y: 325)
        XCTAssertTrue(clicks.handle(.scrollWheel, scroll))
        XCTAssertEqual(sent.last?.type, .scrollWheel)
        XCTAssertEqual(sent.last?.at, CGPoint(x: -800, y: 450))
    }

    func testLeavesEverythingElseAlone() throws {
        XCTAssertFalse(try send(.leftMouseDown, 50, 50))
        XCTAssertFalse(try send(.leftMouseUp, 50, 50))
        let own = try event(.leftMouseDown, 500, 325)
        own.setIntegerValueField(.eventSourceUserData, value: PreviewClicks.mark)
        XCTAssertFalse(clicks.handle(.leftMouseDown, own))
        clicks.target = { _ in .covered }
        XCTAssertFalse(try send(.leftMouseDown, 500, 325))
        XCTAssertTrue(covered)
        XCTAssertTrue(sent.isEmpty)
    }

    func testNeverLeavesAButtonHeld() throws {
        _ = try send(.leftMouseDown, 500, 325)
        clicks.letGo()
        clicks.letGo()
        XCTAssertEqual(sent.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp])
        XCTAssertNil(clicks.pressed)
    }

    func testBemasOwnWindowsAreNeverClicked() {
        let display = ShareSource.display(id: 1, name: "Acme 24")
        XCTAssertTrue(display.takesClicks(on: 12, ownWindow: false))
        XCTAssertFalse(display.takesClicks(on: 12, ownWindow: true))
        let window = ShareSource.window(id: 12, title: "Acme demo", app: "Browser", bundleID: "com.example.bema-tests")
        XCTAssertTrue(window.takesClicks(on: 12, ownWindow: false))
        XCTAssertFalse(window.takesClicks(on: Int(CGWindowID.max), ownWindow: false))
    }

    func testTheCameraBubbleKeepsItsMouse() {
        let camera = CameraModel.shared, slide = CGSize(width: 800, height: 450)
        defer { for key in ["cameraCorner", "cameraSize", "cameraSpot"] { UserDefaults.standard.removeObject(forKey: key) } }
        camera.cornerChoice = .bottomLeft
        camera.size = 0.2
        let f = CameraPlacement.frame(in: slide, size: camera.size, corner: camera.corner, spot: camera.spot)
        XCTAssertTrue(PreviewControl.bubble(camera, takes: CGPoint(x: f.midX, y: f.midY), in: slide))
        XCTAssertTrue(PreviewControl.bubble(camera, takes: CameraPlacement.handle(of: f, in: slide), in: slide))
        XCTAssertFalse(PreviewControl.bubble(camera, takes: CGPoint(x: f.minX + 2, y: f.minY + 2), in: slide))
    }

    /// Writes $TMPDIR/bema-preview-control.png and, at a narrow column's width, bema-preview-control-column.png.
    func testRender() async throws {
        _ = NSApplication.shared
        defer { UserDefaults.standard.removeObject(forKey: PreviewControlToggle.key) }
        let source = ShareSource.display(id: 1, name: "Acme 24")
        let view = HStack { PreviewControlToggle(source: source, allowed: true); PreviewControlToggle(source: source, allowed: false) }
            .padding().background(Theme.ground).environment(\.colorScheme, .dark)
        try write(view, "preview-control")

        let model = PresenterModel()
        model.share(.window(id: CGWindowID.max, title: "Acme demo", app: "Browser", bundleID: "com.example.bema-tests"))
        for _ in 0..<100 where model.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        model.phase = .presenting
        let capture = try XCTUnwrap(model.shareController?.capture)
        try write(LiveColumn(capture: capture).environmentObject(model).frame(width: 460, height: 330)
            .background(Theme.ground).environment(\.colorScheme, .dark), "preview-control-column")
        model.phase = .ready
        model.closeDeck()
    }

    private func write(_ view: some View, _ name: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let rep = try XCTUnwrap(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("bema-\(name).png"))
    }
}

/// A real click, drag and scroll through macOS, between two windows this test opens. It moves the pointer
/// for a few seconds, so it runs only with BEMA_LIVE_MOUSE=1: never during a show, and hands off the mouse.
@MainActor
final class PreviewControlLiveTests: XCTestCase {
    private final class Receiver: NSView {
        var got: [(NSEvent.EventType, CGPoint, Int)] = []
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private func note(_ e: NSEvent) { got.append((e.type, convert(e.locationInWindow, from: nil), e.type == .scrollWheel ? 0 : e.clickCount)) }
        override func mouseDown(with e: NSEvent) { note(e) }
        override func mouseDragged(with e: NSEvent) { note(e) }
        override func mouseUp(with e: NSEvent) { note(e) }
        override func scrollWheel(with e: NSEvent) { note(e) }
    }

    /// Tests don't run the app's event loop, so windows get their events only while this does.
    private func pump(_ ms: Int) {
        let end = Date().addingTimeInterval(Double(ms) / 1000)
        while Date() < end {
            if let e = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        }
    }

    func testARealClickDragAndScroll() throws {
        guard ProcessInfo.processInfo.environment["BEMA_LIVE_MOUSE"] == "1" else { throw XCTSkip("set BEMA_LIVE_MOUSE=1") }
        guard AXIsProcessTrusted() else { throw XCTSkip("no Accessibility permission") }
        _ = NSApplication.shared
        for _ in 0..<60 where CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) < 1.5 { pump(500) }
        func window(_ x: CGFloat, _ size: CGSize, _ view: NSView) -> NSWindow {
            let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: x, y: 200), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.contentView = view
            w.orderFrontRegardless()
            return w
        }
        let receiver = Receiver(), layer = PreviewControlView(frame: .zero)
        let shared = window(700, CGSize(width: 800, height: 450), receiver)
        let preview = window(200, CGSize(width: 400, height: 225), layer)
        let start = try XCTUnwrap(CGEvent(source: nil)).location
        defer { layer.stop(); shared.close(); preview.close(); CGWarpMouseCursorPosition(start) }
        let source = ShareSource.window(id: CGWindowID(shared.windowNumber), title: "Bema test", app: "Tests", bundleID: "com.example.bema-tests")
        layer.source = source
        // Both windows are this process's, which the real rule refuses, so map without it.
        let height = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        let picture = CGRect(x: 200, y: height - 425, width: 400, height: 225)
        layer.clicks.target = { p in source.globalFrame.flatMap { PreviewClicks.map(p, from: picture, to: $0) }.map { .point($0) } ?? .none }
        pump(300)

        // As the mouse would: unmarked, from the hardware's side.
        func mouse(_ type: CGEventType, _ p: CGPoint) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            pump(80)
        }
        func pointer() throws -> CGPoint { try XCTUnwrap(CGEvent(source: nil)).location }
        let spot = CGPoint(x: picture.minX + 100, y: picture.minY + 50)
        mouse(.mouseMoved, spot)
        layer.enabled = true
        pump(100)

        mouse(.leftMouseDown, spot)
        let there = try pointer()
        mouse(.leftMouseDragged, CGPoint(x: there.x + 60, y: there.y))
        mouse(.leftMouseUp, CGPoint(x: there.x + 60, y: there.y))
        pump(200)
        XCTAssertEqual(receiver.got.map(\.0), [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
        XCTAssertEqual(receiver.got.first?.1.x ?? 0, 200, accuracy: 2)
        XCTAssertEqual(receiver.got.first?.1.y ?? 0, 100, accuracy: 2)
        let back = try pointer()
        XCTAssertEqual(back.x, spot.x + 30, accuracy: 2)
        XCTAssertEqual(back.y, spot.y, accuracy: 2)

        receiver.got = []
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -30, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        pump(300)
        XCTAssertEqual(receiver.got.map(\.0), [.scrollWheel])
    }
}
