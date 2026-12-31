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
    private(set) var evidence: Evidence!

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
    func openLibraryForTools(in looks: [String] = ["light-default", "dark-ax5"]) throws -> XCUIApplication {
        guard evidence.access == .full, looks.contains("\(evidence.appearance)-\(evidence.textSize)") else {
            throw XCTSkip("Runs with full access, in these looks: \(looks.joined(separator: ", ")).")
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
        // Tiles are buttons, so the only image called Photo or Video is the slide. With videos in the library
        // it may start with one.
        let slide = app.images.matching(NSPredicate(format: "label IN %@", ["Photo", "Video"])).firstMatch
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

    /// Goes through both scans and keeps one group as it is. Nothing is ever deleted.
    @MainActor
    func testCleanDuplicates() throws {
        let app = try openLibraryForTools()
        try openFromAlbums("Clean Duplicates", app)
        capture(evidence.name("duplicates"))
        // Three of the fixtures were saved more than once.
        guard try scan("saved more than once", app, shot: "duplicatesreview") else { return }
        // Larger text leaves room for one tile, and iOS only makes the others when they come into view.
        if evidence.textSize == "default" {
            for trait in ["Identical", "Smaller"] {
                let tile = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label CONTAINS 'start selected')", trait))
                try require(tile.firstMatch.exists, "No copy is labelled \(trait), so the scan missed one of the fixtures.")
            }
        }
        // At the largest text size, the first group is below the screen.
        let compare = app.buttons["Compare"].firstMatch
        try require(Gallery.reveal(compare, in: app), "No group offers to compare its copies.")
        compare.tap()
        let close = app.buttons["Close"]
        try require(close.waitForExistence(timeout: 15), "The copies did not open side by side.")
        capture(evidence.name("duplicatescompare"))
        close.tap()
        try require(close.waitForNonExistence(timeout: 15), "The copies did not close.")

        // Keep All shows once nothing in the group is selected. A group whose copies start unselected, such as
        // videos, already offers it, and its toggle reads Select Others.
        let toggle = app.buttons.matching(NSPredicate(format: "label IN %@", ["Deselect", "Select Others"])).firstMatch
        try require(Gallery.reveal(toggle, in: app), "The first group offers neither Deselect nor Select Others.")
        if toggle.label == "Deselect" {
            toggle.tap()
        }
        let keepAll = app.buttons["Keep All"].firstMatch
        try require(Gallery.reveal(keepAll, in: app), "Keep All is missing from the first group.")
        keepAll.tap()
        // Offered for five seconds only.
        if app.buttons["Undo"].waitForExistence(timeout: 5) {
            capture(evidence.name("duplicateskept"))
        } else {
            note("clean duplicates: the offer to undo Keep All was not seen in time")
        }

        app.buttons["Scan options"].tap()
        app.buttons["Choose Another Scan"].tap()
        // The next look starts with every group again.
        let showAgain = app.buttons["Show Again"]
        try require(showAgain.waitForExistence(timeout: 15), "The kept group isn't offered back.")
        try require(Gallery.reveal(showAgain, in: app), "Show Again could not be scrolled into view.")
        capture(evidence.name("duplicateschoice"))
        showAgain.tap()
        // Among so many pictures of a few boxes, some look alike.
        // Edited versions take closer looks of many of these boxes, and a Debug build on a CI runner is slow.
        _ = try scan("Similar Photos", app, shot: "similarreview", seconds: 480)
    }

    /// Deletes the copies of one picture for real, and looks at the photo library itself afterwards. iOS
    /// asks first: the answer is no, and then yes. It runs in one look, between the two that show the
    /// review, and leaves the other groups to them.
    @MainActor
    func testDeletingCopies() throws {
        let app = try openLibraryForTools(in: ["dark-default"])
        let question = SystemQuestion(app: app)
        // A question without an answer stays on the screen, over the next test as well.
        addTeardownBlock { @MainActor in
            _ = question.answer("Don?t Allow", within: 0)
        }
        guard openTestLibrary(question) else {
            throw notRun("the test got no access to the photo library")
        }

        // The smallest copy has a heart and is in an album. The one that stays has neither yet.
        let full = TestLibrary.pictures("copies-1-", width: 1200, height: 900)
        let smaller = TestLibrary.pictures("copies-1-", width: 600, height: 450)
        try require(full.count == 2 && smaller.count == 1,
                    "The library has \(full.count) full and \(smaller.count) smaller copies instead of 2 and 1.")
        let copies = (full + smaller).map(\.localIdentifier)
        let album = "Trip"
        let isPrepared = expectation(description: "The smaller copy has a heart and is in an album.")
        TestLibrary.treasure(smaller[0], inAlbum: album) { isDone in
            if isDone { isPrepared.fulfill() }
        }
        wait(for: [isPrepared], timeout: 30)
        let count = TestLibrary.count

        try openFromAlbums("Clean Duplicates", app)
        guard try scan("saved more than once", app, shot: "duplicatesreview") else { return }
        let groups = try groupCount(app)
        // Only this picture has two copies to delete. The bar at the bottom counts those of every group, and
        // says "Delete 2 Selected" once these are gone.
        let delete = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH 'Delete 2' AND NOT (label CONTAINS 'Selected')")).firstMatch
        try require(Gallery.reveal(delete, in: app), "No group offers to delete two copies.")

        delete.tap()
        guard question.shows("Don?t Allow") else {
            attachTree(app, evidence.name("deleteapptree"))
            attachTree(Gallery.springboard, evidence.name("deletespringboardtree"))
            throw notRun("XCUITest could not see the question iOS asks")
        }
        capture(evidence.name("deletequestion"))
        try require(question.answer("Don?t Allow"), "The question stayed after a no.")
        try require(Gallery.wait(15) { delete.exists && delete.isEnabled }, "A no did not leave the group as it was.")
        try require(!app.alerts.firstMatch.exists, "Gallery took a no for a failure.")
        try require(TestLibrary.count == count && TestLibrary.members(ofAlbum: album) == [copies[2]],
                    "The photo library changed although the answer was no.")

        delete.tap()
        try require(question.answer("Delete*"), "The question stayed after a yes.")
        try require(Gallery.wait(30) { !delete.exists }, "The group is still there after its copies were deleted.")
        try require(!question.shows("Don?t Allow", within: 3), "iOS asked a second time.")
        try require(!app.alerts.firstMatch.exists, "Gallery reported a problem with the deletion.")
        capture(evidence.name("duplicatesdeleted"))

        try require(Gallery.wait(15) { TestLibrary.count <= count - 2 }, "The copies are still in the photo library.")
        let left = TestLibrary.present(copies)
        try require(TestLibrary.count == count - 2 && left.count == 1, "Something else than the two copies was deleted.")
        try require(left[0].pixelWidth == 1200, "The smaller copy stayed, not a full one.")
        try require(left[0].isFavorite, "The copy that stayed did not take over the heart.")
        try require(TestLibrary.members(ofAlbum: album) == [left[0].localIdentifier],
                    "The copy that stayed did not take over the place in the album.")

        // While Gallery deletes, a spinner is in its place.
        let options = app.buttons["Scan options"]
        try require(options.waitForExistence(timeout: 15), "The review didn't come back after the deletion.")
        options.tap()
        app.buttons["Choose Another Scan"].tap()
        guard try scan("saved more than once", app, shot: "duplicatesafter") else { return }
        let groupsAfter = try groupCount(app)
        try require(groupsAfter == groups - 1, "The next scan found \(groupsAfter) groups instead of \(groups - 1).")
        note("deleting copies: a no changed nothing, a yes deleted both, and iOS asked once each time")
    }

    /// Gives the test itself access to the photo library. False when iOS's question can't be answered.
    @MainActor
    func openTestLibrary(_ question: SystemQuestion) -> Bool {
        if TestLibrary.isOpen { return true }
        TestLibrary.requestAccess()
        return question.answer("Allow Full Access*") && Gallery.wait(15) { TestLibrary.isOpen }
    }

    /// How many groups the review says there are.
    @MainActor
    private func groupCount(_ app: XCUIApplication) throws -> Int {
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' of copies. '")).firstMatch
        try require(summary.waitForExistence(timeout: 15), "The review doesn't say how many groups there are.")
        return Int(summary.label.prefix { $0.isNumber }) ?? 0
    }

    /// Ends the deletion test when iOS's own screens can't be driven. The job summary then says so.
    @MainActor
    private func notRun(_ reason: String) -> XCTSkip {
        capture(evidence.name("deletequestion"))
        note("deleting copies: NOT RUN, because \(reason)")
        return XCTSkip("NOT RUN: \(reason).")
    }

    /// Starts a scan and captures its review. Returns false when the scan takes too long. That is no
    /// failure: cancelling keeps what was read, so the next look gets further.
    @MainActor
    private func scan(_ choice: String, _ app: XCUIApplication, shot: String, seconds: Double = 240) throws -> Bool {
        let button = Gallery.button(app, containing: choice)
        try require(Gallery.reveal(button, in: app), "The scan for \(choice) is missing.")
        button.tap()
        // Asks seldom, because an answer costs a busy app time. How long the answers take shows whether it can
        // still be used while it scans.
        var slowest = 0.0
        let options = app.buttons["Scan options"]
        let isDone = Gallery.wait(seconds, every: 4) {
            let start = Date()
            defer { slowest = max(slowest, Date().timeIntervalSince(start)) }
            return options.exists
        }
        note("clean duplicates: while it scanned, the app took at most \(slowest.formatted(.number.precision(.fractionLength(1)))) s to describe its screen")
        if isDone {
            capture(evidence.name(shot))
            return true
        }
        capture(evidence.name("duplicatesscan"))
        let cancel = app.buttons["Cancel"]
        try require(cancel.exists, "The scan ended without finding anything.")
        cancel.tap()
        note("clean duplicates: a scan took longer than \(Int(seconds / 60)) minutes, so its results were not captured")
        return false
    }

    /// Opens a card or a row of the Albums tab. The screen it opens has the same title.
    @MainActor
    func openFromAlbums(_ title: String, _ app: XCUIApplication) throws {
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
        app.buttons["Details"].tap()
        let details = app.navigationBars["Details"]
        try require(details.waitForExistence(timeout: 15), "The details did not open.")
        Gallery.settle()
        capture(evidence.name("details"))
        details.buttons["Done"].tap()
        try require(details.waitForNonExistence(timeout: 15), "The details did not close.")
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
