import SwiftUI
import XCTest
@testable import Bema

final class CameraPlacementTests: XCTestCase {
    let slide = CGSize(width: 1600, height: 900)

    func testCornersKeepTheirMargin() {
        XCTAssertEqual(CameraPlacement.frame(in: slide, size: 0.2, corner: .topLeft, spot: nil), CGRect(x: 40, y: 40, width: 320, height: 320))
        XCTAssertEqual(CameraPlacement.frame(in: slide, size: 0.2, corner: .bottomRight, spot: nil), CGRect(x: 1240, y: 540, width: 320, height: 320))
    }

    func testStaysOnTheSlide() {
        let all = CGRect(origin: .zero, size: slide)
        for spot in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)] {
            for size in [0.0, 0.2, 9] {
                XCTAssertTrue(all.contains(CameraPlacement.frame(in: slide, size: size, corner: .topLeft, spot: spot)))
            }
        }
        // A very wide shared window is lower than the largest bubble.
        let strip = CGSize(width: 1600, height: 300)
        XCTAssertTrue(CGRect(origin: .zero, size: strip).contains(CameraPlacement.frame(in: strip, size: 0.5, corner: .bottomLeft, spot: nil)))
    }

    func testSnapsOnlyNearACorner() {
        XCTAssertEqual(CameraPlacement.corner(near: CGPoint(x: 230, y: 180), in: slide, size: 0.2), .topLeft)
        XCTAssertNil(CameraPlacement.corner(near: CGPoint(x: 800, y: 450), in: slide, size: 0.2))
    }

    /// The handle stays under the pointer, whether the bubble grows from a corner or its centre.
    func testHandleFollowsTheDrag() {
        for spot in [nil, CGPoint(x: 0.3, y: 0.4)] {
            let before = CameraPlacement.frame(in: slide, size: 0.2, corner: .bottomLeft, spot: spot)
            let old = CameraPlacement.handle(of: before, in: slide)
            let drag = spot == nil ? CGSize(width: 60, height: -60) : CGSize(width: 40, height: 40)
            let size = CameraPlacement.size(start: before, drag: drag, in: slide, anchored: spot == nil)
            XCTAssertGreaterThan(size, 0.2)
            let new = CameraPlacement.handle(of: CameraPlacement.frame(in: slide, size: size, corner: .bottomLeft, spot: spot), in: slide)
            XCTAssertEqual(new.x, old.x + drag.width, accuracy: 1)
            XCTAssertEqual(new.y, old.y + drag.height, accuracy: 1)
        }
    }
}

/// Real mouse events on the presenter's bubble. The camera itself is never turned on.
@MainActor
final class CameraBubbleEditorTests: XCTestCase {
    private let camera = CameraModel.shared
    private let size = CGSize(width: 800, height: 450)
    private var window: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
        camera.cornerChoice = .bottomLeft
        camera.size = 0.2
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        for key in ["cameraCorner", "cameraSize", "cameraSpot"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func open(editable: Bool = true) async throws {
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CameraBubbleEditor(camera: camera, editable: editable)
            .frame(width: size.width, height: size.height).background(Color(white: 0.85)))
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
    }

    private func drag(from a: CGPoint, by d: CGSize) async throws {
        func send(_ type: NSEvent.EventType, _ p: CGPoint) async throws {
            let e = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: p.x, y: size.height - p.y), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(e)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await send(.leftMouseDown, a)
        for i in 1...8 { try await send(.leftMouseDragged, CGPoint(x: a.x + d.width * Double(i) / 8, y: a.y + d.height * Double(i) / 8)) }
        try await send(.leftMouseUp, CGPoint(x: a.x + d.width, y: a.y + d.height))
    }

    private var frame: CGRect { CameraPlacement.frame(in: size, size: camera.size, corner: camera.corner, spot: camera.spot) }

    func testDragMovesItAndSnapsToACorner() async throws {
        try await open()
        let before = frame
        try await drag(from: CGPoint(x: before.midX, y: before.midY), by: CGSize(width: 240, height: -120))
        XCTAssertNil(camera.cornerChoice)
        XCTAssertEqual(frame.midX, before.midX + 240, accuracy: 3)
        XCTAssertEqual(frame.midY, before.midY - 120, accuracy: 3)
        let top = CameraPlacement.frame(in: size, size: camera.size, corner: .topRight, spot: nil)
        try await drag(from: CGPoint(x: frame.midX, y: frame.midY), by: CGSize(width: top.midX - frame.midX - 12, height: top.midY - frame.midY + 12))
        XCTAssertEqual(camera.cornerChoice, .topRight)
    }

    func testHandleResizesIt() async throws {
        try await open()
        let handle = CameraPlacement.handle(of: frame, in: size)
        try await drag(from: handle, by: CGSize(width: 60, height: -60))
        XCTAssertEqual(camera.size, 0.2 + 60 / 0.8536 / 800, accuracy: 0.01)
        XCTAssertEqual(camera.cornerChoice, .bottomLeft)
    }

    func testLeavesTheMouseToAPointerTool() async throws {
        try await open(editable: false)
        try await drag(from: CGPoint(x: frame.midX, y: frame.midY), by: CGSize(width: 240, height: -120))
        XCTAssertEqual(camera.cornerChoice, .bottomLeft)
    }

    /// The self view's hover controls fit in one row at its smallest size.
    func testSelfViewControlsFit() async throws {
        let host = NSHostingView(rootView: SelfViewWindow().controls)
        XCTAssertLessThanOrEqual(host.fittingSize.width, 192)
        window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 192, height: 144), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SelfViewWindow().controls.frame(width: 192, height: 144).background(Color.gray))
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
        try save("selfview-controls")
    }

    func testRender() async throws {
        try await open()
        try save("camera-bubble")
    }

    private func save(_ name: String) throws {
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("bema-\(name).png"))
    }
}
