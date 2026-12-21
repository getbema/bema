@testable import Bema
import AppKit
import SwiftUI
import XCTest

final class ShareRulesTests: XCTestCase {
    private let browser = ShareSource.window(id: 7, title: "Acme demo", app: "Browser", bundleID: "com.example.browser")
    private let display = ShareSource.display(id: 1, name: "Acme 24")

    func testOffersOrdinaryWindowsButNeverBemasOwn() {
        func offers(layer: Int = 0, _ w: CGFloat = 900, _ h: CGFloat = 600, title: String = "Acme demo", id: String = "com.example.browser") -> Bool {
            ShareRules.offers(layer: layer, size: CGSize(width: w, height: h), title: title, bundleID: id, ownBundleID: "app.bema")
        }
        XCTAssertTrue(offers())
        XCTAssertFalse(offers(id: "app.bema"))
        XCTAssertFalse(offers(layer: 25), "menu bar items and floating panels")
        XCTAssertFalse(offers(120, 40))
        XCTAssertFalse(offers(title: ""))
    }

    func testCaptureKeepsTheShapeAndFitsTheLimit() {
        XCTAssertEqual(ShareRules.captureSize(points: CGSize(width: 1000, height: 500), scale: 2, maxWidth: 3840), CGSize(width: 2000, height: 1000))
        XCTAssertEqual(ShareRules.captureSize(points: CGSize(width: 3840, height: 2160), scale: 2, maxWidth: 2560), CGSize(width: 2560, height: 1440))
        let tiny = ShareRules.captureSize(points: .zero, scale: 1, maxWidth: 100)
        XCTAssertGreaterThanOrEqual(min(tiny.width, tiny.height), 2)
    }

    func testTheStageWindowFitsTheDisplayInTheSourcesShape() {
        let visible = CGRect(x: -1512, y: 0, width: 1512, height: 944)
        for source in [CGSize(width: 3000, height: 1000), CGSize(width: 390, height: 844), CGSize(width: 800, height: 600), CGSize(width: 300, height: 200)] {
            let frame = ShareRules.stageFrame(source: source, in: visible)
            XCTAssertTrue(visible.contains(frame), "\(source)")
            XCTAssertEqual(frame.width / frame.height, source.width / source.height, accuracy: 0.02)
        }
    }

    func testNotesAreRememberedPerAppNotPerWindowTitle() throws {
        let suite = "bema-share-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ShareNotes.save("Welcome, Sam.", for: browser, defaults: defaults)
        let later = ShareSource.window(id: 99, title: "Another page", app: "Browser", bundleID: "com.example.browser")
        XCTAssertEqual(ShareNotes.load(for: later, defaults: defaults), "Welcome, Sam.")
        XCTAssertEqual(ShareNotes.load(for: display, defaults: defaults), "")
        ShareNotes.save("  \n", for: later, defaults: defaults)
        XCTAssertEqual(ShareNotes.load(for: browser, defaults: defaults), "", "clearing the notes forgets them")
    }

    func testNames() {
        XCTAssertEqual(browser.name, "Acme demo")
        XCTAssertEqual(ShareSource.window(id: 1, title: "", app: "Browser", bundleID: "").name, "Browser")
        XCTAssertTrue(display.isDisplay)
        XCTAssertFalse(browser.isDisplay)
    }
}

@MainActor
final class ScreenShareShowTests: XCTestCase {
    private let gone = ShareSource.window(id: CGWindowID.max, title: "Acme demo", app: "Browser", bundleID: "com.example.bema-tests")

    /// A stopped picture (never started, or its window closed) reads as the source having gone.
    func testStatusFollowsTheShowAndTheSource() async throws {
        let controller = ScreenShareController(source: gone, model: PresenterModel())
        let before = try await controller.status()
        XCTAssertEqual(before, .notRunning)
        _ = try await controller.startShow(on: try XCTUnwrap(NSScreen.screens.first), from: 1, fullScreen: false)
        let during = try await controller.status()
        XCTAssertEqual(during, .presentationClosed)
        try await controller.endShow()
        let after = try await controller.status()
        XCTAssertEqual(after, .notRunning)
    }

    func testTheStageCanBeSharedAndNeverTakesTheKeyboard() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let window = StageWindow(on: screen, fullScreen: false, source: CGSize(width: 800, height: 600), title: "Acme demo")
        XCTAssertNotEqual(window.sharingType, .none, "a call app has to see the audience's window")
        XCTAssertEqual(window.title, "Bema · Acme demo")
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertEqual(window.level, .normal)
        let cover = StageWindow(on: screen, fullScreen: true, source: CGSize(width: 800, height: 600), title: "Acme demo")
        XCTAssertEqual(cover.frame, screen.frame)
        XCTAssertTrue(cover.ignoresMouseEvents)
    }

    func testAWindowIsNotADeck() {
        let model = PresenterModel()
        XCTAssertFalse(model.hasContent)
        XCTAssertFalse(model.canStart)
        XCTAssertNil(model.mcpDeckName, "Claude Desktop isn't offered a shared screen")
    }
}

/// Writes $TMPDIR/bema-share-picker.png, bema-share-card.png and bema-share-topbar.png from made-up data.
final class ScreenShareRenderTests: XCTestCase {
    @MainActor private func write(_ view: some View, _ name: String) throws {
        _ = NSApplication.shared
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("bema-share-\(name).png"))
    }

    @MainActor func testPickerCardsAndWelcomeCard() throws {
        let model = PresenterModel()
        let window = ShareOption(source: .window(id: 7, title: "Acme demo dashboard with a long name", app: "Browser", bundleID: "b"), detail: "Browser")
        let display = ShareOption(source: .display(id: 1, name: "Acme 24"), detail: "Whole display")
        try write(HStack { ShareCard(option: display, selected: false); ShareCard(option: window, selected: true) }
            .frame(width: 460).padding().background(Theme.panel).foregroundStyle(Theme.text), "picker")
        try write(PresentScreenCard().environmentObject(model).frame(width: 640).padding().background(Theme.ground), "card")
    }

    /// macOS's "Quit & Reopen" after granting Screen Recording must work with the picker open.
    @MainActor func testPickerSheetLetsBemaQuit() async throws {
        _ = NSApplication.shared
        struct Host: View {
            var body: some View {
                Color.clear.frame(width: 300, height: 200)
                    .sheet(isPresented: .constant(true)) { Text("Picker").frame(width: 100, height: 100).background(SheetAllowsQuit()) }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host())
        window.orderFront(nil)
        defer { window.attachedSheet.map(window.endSheet); window.orderOut(nil) }
        for _ in 0..<200 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(try XCTUnwrap(window.attachedSheet).preventsApplicationTerminationWhenModal)
    }

    @MainActor func testTopBarFitsWhileSharing() async throws {
        let model = PresenterModel()
        model.share(.window(id: CGWindowID.max, title: "Acme demo dashboard", app: "Browser", bundleID: "com.example.bema-tests"))
        for _ in 0..<100 where model.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.canStart)
        XCTAssertNil(model.deckURL)
        XCTAssertEqual(model.slides.count, 1)
        let bar = TopBar().environmentObject(model).frame(width: 1320)
        try write(bar, "topbar")
        model.phase = .presenting
        try write(bar, "topbar-live")
        model.phase = .ready
        model.closeDeck()
        for _ in 0..<100 where model.phase != .empty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(model.share)
        XCTAssertFalse(model.canStart)
    }
}

/// Captures a window this test opens, for real. Needs Screen Recording permission, so it runs only with BEMA_LIVE=1.
@MainActor
final class ScreenShareLiveTests: XCTestCase {
    func testPresentsARealWindowLive() async throws {
        guard ProcessInfo.processInfo.environment["BEMA_LIVE"] == "1" else { throw XCTSkip("set BEMA_LIVE=1") }
        guard ScreenRecordingAccess.allowed else { throw XCTSkip("no Screen Recording permission") }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Bema test"
        window.contentView = NSHostingView(rootView: Color(red: 0, green: 0.6, blue: 0.2))
        window.orderFrontRegardless()
        func wait(_ what: String, _ ok: () -> Bool) async throws {
            for _ in 0..<80 where !ok() { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(ok(), what)
        }
        try await Task.sleep(for: .milliseconds(400))
        let model = PresenterModel()
        model.share(.window(id: CGWindowID(window.windowNumber), title: "Bema test", app: "Tests", bundleID: "com.example.bema-tests"))
        try await wait("a live picture") { model.shareController?.capture.snapshot() != nil }
        let picture = try XCTUnwrap(model.shareController?.capture.snapshot())
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(picture.tiffRepresentation)))
        let middle = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        XCTAssertGreaterThan(middle.greenComponent, middle.redComponent + 0.2)

        window.setContentSize(NSSize(width: 800, height: 300))
        try await wait("follows the resize") { model.slideAspect > 2 }

        model.shareFullScreen = false
        model.startShow()
        try await wait("presenting") { model.phase == .presenting }
        XCTAssertNotNil(model.timerStartedAt)
        let stage = try XCTUnwrap(NSApp.windows.first { $0 is StageWindow && $0.isVisible })

        // What a call app gets when it shares the stage: the live picture, with Bema's drawing on it.
        func centre(_ capture: ShareCapture) -> NSColor? {
            guard let rep = capture.snapshot()?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) else { return nil }
            return rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh * 55 / 100)
        }
        let call = ShareCapture()
        await call.start(.window(id: CGWindowID(stage.windowNumber), title: stage.title, app: "Tests", bundleID: ""))
        try await wait("the call sees the window") { (centre(call).map { $0.greenComponent - $0.redComponent } ?? 0) > 0.2 }
        model.strokes = [Stroke(tool: .highlighter, points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)])]
        try await wait("the call sees the drawing") { (centre(call)?.redComponent ?? 0) > 0.35 }
        call.stop()

        window.close()
        try await wait("ends when the window closes") { model.phase == .ready }
        XCTAssertNil(model.timerStartedAt)
        XCTAssertFalse(NSApp.windows.contains { $0 is StageWindow && $0.isVisible }, "the stage goes away with the show")
        model.closeDeck()
    }
}
