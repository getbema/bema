@testable import Bema
import SwiftUI
import XCTest

final class OpenDecksTests: XCTestCase {
    private let plan = URL(fileURLWithPath: "/Users/sam/Decks/Acme plan.pptx")
    private let review = URL(fileURLWithPath: "/Users/sam/Decks/Q3 review.pptx")
    private let talk = URL(fileURLWithPath: "/Users/sam/Decks/Keynote talk.key")

    func testReadsTheAppsListOfDecks() {
        let text = "/Users/sam/Decks/Acme plan.pptx\n/Users/sam/Decks/Q3 review.pptx\nPresentation1\n\n"
        // Unsaved decks have no path and are left out; so are files that are gone.
        XCTAssertEqual(OpenDecks.urls(fromLines: text, keep: { _ in true }), [plan, review])
        XCTAssertEqual(OpenDecks.urls(fromLines: text, keep: { $0.contains("Acme") }), [plan])
        XCTAssertEqual(OpenDecks.urls(fromLines: "", keep: { _ in true }), [])
    }

    func testTheDeckInFrontComesFirstAndEachDeckOnce() {
        XCTAssertEqual(OpenDecks.merge(front: review, [[plan, review], [talk]]), [review, plan, talk])
        XCTAssertEqual(OpenDecks.merge(front: nil, [[plan], []]), [plan])
    }

    func testTheLoadedDeckClosedInPowerPointIsNoticed() {
        XCTAssertTrue(OpenDecks.wasClosed(loaded: plan, open: [review, talk]))
        XCTAssertTrue(OpenDecks.wasClosed(loaded: plan, open: []))          // PowerPoint quit, or its last deck closed
        XCTAssertFalse(OpenDecks.wasClosed(loaded: plan, open: [review, plan]))
        // The same file written another way still counts as open.
        XCTAssertFalse(OpenDecks.wasClosed(loaded: plan, open: [URL(fileURLWithPath: "/Users/sam/Decks/../Decks/Acme plan.pptx")]))
    }

    func testABusyAppNeverClosesTheDeck() {
        XCTAssertFalse(OpenDecks.wasClosed(loaded: plan, open: nil))
        XCTAssertFalse(OpenDecks.wasClosed(loaded: nil, open: []))
    }

    func testTheMenuOffersTheOtherDecks() {
        XCTAssertEqual(OpenDecks.others(open: [plan, review, talk], loaded: plan), [review, talk])
        XCTAssertEqual(OpenDecks.others(open: [plan], loaded: plan), [])
        XCTAssertEqual(OpenDecks.others(open: [plan, review], loaded: nil), [plan, review])
    }

    func testEachDeckNamesItsApp() {
        XCTAssertEqual(SlideshowApps.appName(for: plan), "PowerPoint")
        XCTAssertEqual(SlideshowApps.appName(for: talk), "Keynote")
    }

    @MainActor func testTheDeckNameIsAMenuBeforeTheShow() throws {
        _ = NSApplication.shared
        let model = PresenterModel()
        model.phase = .ready
        model.deckURL = plan
        let view = TopBar().environmentObject(model).frame(width: 1320).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("bema-topbar-deck-menu.png"))
    }
}
