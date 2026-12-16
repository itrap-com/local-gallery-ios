import XCTest

/// Captures every screen the app shows in the photo-access state the workflow set up: the access
/// screens, each tab and the viewer, plus the editor and Hidden screens when the build has them. With
/// full access it also opens the tools behind menus, each in a test of its own, so one that fails
/// doesn't hide the others.
/// Each screenshot is named <screen>-<access>-<appearance>-<textsize> and kept with the result.
///
/// A screen that covers the whole display leaves the tabs and the grid below it in the element tree.
/// So a step ends when something of the new screen shows, or when something of the old one is gone.
final class ScreenshotTour: XCTestCase {
    private var evidence: Evidence!

    override func setUpWithError() throws {
        continueAfterFailure = false
        evidence = try Evidence.current()
    }

    @MainActor
    func testTour() throws {
        let app = XCUIApplication()
        app.launch()
        switch evidence.access {
        case .notdetermined:
            try require(app.buttons["Continue"].waitForExistence(timeout: 30),
                        "The first-run explanation screen did not appear.")
            capture(evidence.name("access"))
        case .denied:
            try require(app.buttons["Open Settings"].waitForExistence(timeout: 30),
                        "The access-denied screen did not appear.")
            try require(!app.tabBars.firstMatch.exists, "Tabs are showing although photo access should be denied.")
            capture(evidence.name("access"))
        case .empty:
            try allowFullAccessIfAsked(app, evidence)
            try require(app.tabBars.firstMatch.waitForExistence(timeout: 30), "The tabs did not appear.")
            let emptyNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'has no photos yet'")).firstMatch
            guard emptyNote.waitForExistence(timeout: 30) else {
                let visible = Gallery.tiles(app).count
                throw EvidenceError("The library is not empty (\(visible) items visible), so the empty state was not set up.")
            }
            capture(evidence.name("library"))
            note("viewer: nothing to open in an empty library")
            try tourAlbumsAndSearch(app)
        case .full, .limited:
            if evidence.access == .full {
                try allowFullAccessIfAsked(app, evidence)
            }
            try require(app.tabBars.firstMatch.waitForExistence(timeout: 30), "The tabs did not appear.")
            try require(Gallery.tiles(app).firstMatch.waitForExistence(timeout: 90),
                        "No photo or video appeared in the Library grid.")
            if evidence.access == .limited {
                try require(app.staticTexts["Gallery can only show the photos you selected."].exists,
                            "The limited-access note is missing, so access is not limited.")
            }
            capture(evidence.name("library"))
            try tourViewer(app)
            try tourAlbumsAndSearch(app)
        }
    }

    /// Opens the Library for one of the tools. Two of the four looks show light and dark as well as
    /// the default and the largest text, and spare the job half the time.
    @MainActor
    private func openLibraryForTools() throws -> XCUIApplication {
        guard evidence.access == .full,
              ["light-default", "dark-ax5"].contains("\(evidence.appearance)-\(evidence.textSize)")
        else {
            throw XCTSkip("Runs with full access, in two of the four looks.")
        }
        let app = XCUIApplication()
        app.launch()
        try allowFullAccessIfAsked(app, evidence)
        try require(Gallery.tiles(app).firstMatch.waitForExistence(timeout: 90),
                    "No photo or video appeared in the Library grid.")
        return app
    }

    @MainActor
    func testSlideshow() throws {
        let app = try openLibraryForTools()
        app.navigationBars.buttons["More"].tap()
        app.buttons["Slideshow"].tap()
        // Tiles are buttons, so the only image called Photo is the slide.
        let slide = app.images["Photo"].firstMatch
        try require(slide.waitForExistence(timeout: 15), "The slideshow did not start.")
        // A tap pauses it, which keeps its controls on screen.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try require(app.buttons["Play"].waitForExistence(timeout: 15), "A tap did not pause the slideshow.")
        capture(evidence.name("slideshow"))
        app.buttons["Close"].tap()
        try require(slide.waitForNonExistence(timeout: 15), "The slideshow did not close.")
    }

    @MainActor
    func testCollection() throws {
        let app = try openLibraryForTools()
        // Each look makes a collection of its own.
        let name = evidence.appearance.capitalized
        app.navigationBars.buttons["Select"].tap()
        // A selected tile gets another label, so the first match is a new one each time.
        for _ in 0..<2 {
            Gallery.tiles(app).firstMatch.tap()
        }
        capture(evidence.name("select"))
        app.buttons["More"].firstMatch.tap()
        app.buttons["Add to Collection…"].tap()
        try require(app.navigationBars["Add to Collection"].waitForExistence(timeout: 15),
                    "The collection picker did not open.")
        capture(evidence.name("picker"))
        app.buttons["New Collection…"].tap()
        let field = app.alerts.textFields.firstMatch
        try require(field.waitForExistence(timeout: 15), "Gallery did not ask for the collection's name.")
        field.tap()
        field.typeText(name)
        app.alerts.buttons["Create"].tap()
        // Offered for five seconds only.
        if app.buttons["Undo"].waitForExistence(timeout: 5) {
            capture(evidence.name("undo"))
        } else {
            note("undo: its message was not seen in time")
        }
        try require(app.navigationBars.buttons["Select"].waitForExistence(timeout: 15), "Select mode did not end.")

        try openFromAlbums(name, app)
        capture(evidence.name("collection"))
        Gallery.back(app, to: "Albums").tap()
        try require(app.navigationBars["Albums"].waitForExistence(timeout: 15), "Albums did not come back.")
    }

    @MainActor
    func testSettings() throws {
        let app = try openLibraryForTools()
        try openFromAlbums("Settings", app)
        capture(evidence.name("settings"))
        app.buttons["Done"].tap()
        try require(app.navigationBars["Settings"].waitForNonExistence(timeout: 15), "Settings did not close.")
    }

    /// Goes through a scan for similar photos. Nothing is ever deleted.
    @MainActor
    func testCleanDuplicates() throws {
        let app = try openLibraryForTools()
        try openFromAlbums("Clean Duplicates", app)
        capture(evidence.name("duplicates"))
        // The fixtures are plain colors, so many of them look alike.
        Gallery.button(app, containing: "Similar Photos").tap()
        guard app.buttons["Scan options"].waitForExistence(timeout: 120) else {
            capture(evidence.name("duplicatesscan"))
            let cancel = app.buttons["Cancel"]
            try require(cancel.exists, "The scan ended without finding any similar photos.")
            // Cancelling keeps what was read, so the next look gets further.
            cancel.tap()
            note("clean duplicates: the scan took longer than two minutes, so its results were not captured")
            return
        }
        capture(evidence.name("duplicatesreview"))
        app.buttons["Compare"].firstMatch.tap()
        let close = app.buttons["Close"]
        try require(close.waitForExistence(timeout: 15), "The copies did not open side by side.")
        capture(evidence.name("duplicatescompare"))
        close.tap()
        try require(close.waitForNonExistence(timeout: 15), "The copies did not close.")
    }

    /// Opens a card or a row of the Albums tab. The screen it opens has the same title.
    @MainActor
    private func openFromAlbums(_ title: String, _ app: XCUIApplication) throws {
        Gallery.tab(app, "Albums").tap()
        try require(Gallery.button(app, containing: "Favorites, ").waitForExistence(timeout: 30), "Albums did not load.")
        let entry = Gallery.button(app, containing: "\(title), ")
        try require(Gallery.reveal(entry, in: app), "\(title) is missing from Albums.")
        entry.tap()
        try require(app.navigationBars[title].waitForExistence(timeout: 15), "\(title) did not open.")
    }

    @MainActor
    private func tourViewer(_ app: XCUIApplication) throws {
        Gallery.tiles(app).firstMatch.tap()
        let close = app.buttons["Close"]
        try require(close.waitForExistence(timeout: 15), "The viewer did not open.")
        capture(evidence.name("viewer"))
        let edit = app.buttons["Edit"]
        if edit.waitForExistence(timeout: 2) {
            edit.tap()
            let cancel = app.buttons["Cancel"]
            try require(cancel.waitForExistence(timeout: 15), "The editor did not open.")
            capture(evidence.name("editor"))
            cancel.tap()
            let discard = app.buttons["Discard Edits"]
            if discard.waitForExistence(timeout: 2) {
                discard.tap()
            }
            try require(close.waitForExistence(timeout: 15), "The viewer did not come back from the editor.")
        } else {
            note("editor: not in this build")
        }
        close.tap()
        try require(close.waitForNonExistence(timeout: 15), "The viewer did not close.")
    }

    @MainActor
    private func tourAlbumsAndSearch(_ app: XCUIApplication) throws {
        // Capture Search before Hidden can display system authentication.
        // The tour does not dismiss or bypass Face ID or passcode prompts.
        Gallery.tab(app, "Search").tap()
        try require(app.navigationBars["Search"].waitForExistence(timeout: 15),
                    "The Search tab did not open.")
        capture(evidence.name("search"))

        Gallery.tab(app, "Albums").tap()
        try require(app.navigationBars["Albums"].waitForExistence(timeout: 15),
                    "The Albums tab did not open.")
        capture(evidence.name("albums"))

        // Hidden is the final stop because opening it can present the
        // system authentication sheet on an otherwise fresh simulator.
        let hidden = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Hidden from Gallery views'")).firstMatch

        if hidden.waitForExistence(timeout: 2) {
            try require(Gallery.reveal(hidden, in: app), "The Hidden row could not be scrolled into view.")
            capture(evidence.name("albumsend"))
            hidden.tap()
            let bar = app.navigationBars["Hidden"]
            if bar.waitForExistence(timeout: 15) {
                capture(evidence.name("hidden"))
            } else {
                capture(evidence.name("hidden"))
                note("hidden: opened, but its screen did not settle")
            }
        } else {
            note("hidden: not in this build")
        }
    }
}
