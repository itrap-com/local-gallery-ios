import XCTest

/// What the iOS evidence workflow set up on the simulator before a run: the photo-access state, the
/// appearance and the text size. It passes them as TEST_RUNNER_LG_* variables, which reach the test
/// runner without the prefix. Without LG_ACCESS_STATE these tests skip, so a plain run of the
/// scheme, as ci.yml does, stays quick.
struct Evidence {
    enum Access: String {
        case full, limited, denied, notdetermined, empty
    }

    let access: Access
    let appearance: String
    let textSize: String

    static func current() throws -> Evidence {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["LG_ACCESS_STATE"], !raw.isEmpty else {
            throw XCTSkip("Runs only in the iOS evidence workflow, which sets LG_ACCESS_STATE.")
        }
        guard let access = Access(rawValue: raw) else {
            throw EvidenceError("Unknown LG_ACCESS_STATE: \(raw)")
        }
        return Evidence(
            access: access,
            appearance: value(environment["LG_APPEARANCE"]),
            textSize: value(environment["LG_TEXT_SIZE"])
        )
    }

    /// The attachment name the workflow exports: <screen>-<access>-<appearance>-<textsize>.
    func name(_ screen: String) -> String {
        "\(screen)-\(access.rawValue)-\(appearance)-\(textSize)"
    }

    private static func value(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "unset" }
        return raw
    }
}

/// A broken precondition: the app does not show the state the workflow set up, so no screenshot
/// is taken under that state's name.
struct EvidenceError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw EvidenceError(message)
    }
}

/// Queries for the app's screens. The app has no test identifiers, so these match what people see
/// and hear: tab titles, button names and the generic tile labels.
@MainActor
enum Gallery {
    /// Grid tiles are one accessibility element each, labelled "Photo" or "Video, N seconds".
    static func tiles(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label == 'Photo' OR label BEGINSWITH 'Photo, ' OR label BEGINSWITH 'Video, '"
        ))
    }

    /// The first button, card or row whose label contains the text.
    static func button(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Scrolls until an element can be tapped. At the largest text size, Albums is several screens
    /// long, and iOS doesn't make the cards that are far below the screen until it gets there.
    static func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<20 {
            if element.exists, element.isHittable { return true }
            if element.exists, element.frame.midY < app.frame.midY {
                app.swipeDown(velocity: .slow)
            } else {
                app.swipeUp(velocity: .slow)
            }
        }
        return element.exists && element.isHittable
    }

    /// The Back button. iOS names it after the screen it returns to, or just "Back".
    static func back(_ app: XCUIApplication, to title: String) -> XCUIElement {
        let buttons = app.navigationBars.buttons
        let named = buttons.matching(NSPredicate(format: "label == %@ OR label == 'Back'", title)).firstMatch
        return named.exists ? named : buttons.firstMatch
    }

    static func tab(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.tabBars.buttons[title]
    }

    /// The system's own UI, such as the photo-access dialog.
    static var springboard: XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    /// Lets animations finish and thumbnails arrive, without blocking the run loop.
    static func settle(_ seconds: TimeInterval = 1.5) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    /// Looks again and again until something is true. Returns false when the time is up.
    static func wait(_ timeout: TimeInterval, every pause: TimeInterval = 0.5, until isTrue: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isTrue() {
            guard Date() < deadline else { return false }
            settle(pause)
        }
        return true
    }
}

/// A question that iOS asks over an app, such as whether it may delete photos. Which process shows it
/// depends on the iOS version.
@MainActor
struct SystemQuestion {
    let app: XCUIApplication

    /// The button with this label, in which `?` stands for any character and `*` for any text.
    private func button(_ label: String) -> XCUIElement? {
        for host in [Gallery.springboard, app] {
            let button = host.alerts.buttons.matching(NSPredicate(format: "label LIKE[c] %@", label)).firstMatch
            if button.exists { return button }
        }
        return nil
    }

    func shows(_ label: String, within timeout: TimeInterval = 30) -> Bool {
        Gallery.wait(timeout) { button(label) != nil }
    }

    /// Says yes, whatever the button for it is called: "Modify" or "Allow" next to "Don't Allow".
    func agree(within timeout: TimeInterval = 30) -> Bool {
        guard shows("Don?t Allow", within: timeout) else { return false }
        for _ in 0..<5 {
            Gallery.settle(1)
            for host in [Gallery.springboard, app] {
                let yes = host.alerts.buttons.matching(NSPredicate(format: "NOT (label LIKE[c] %@)", "Don?t Allow")).firstMatch
                if yes.exists, yes.isHittable {
                    yes.tap()
                    break
                }
            }
            if Gallery.wait(3, until: { button("Don?t Allow") == nil }) { return true }
        }
        return false
    }

    /// Answers the question when it shows. XCUITest can see it before it has finished appearing, and a tap
    /// goes nowhere then, so this taps until the question is gone.
    func answer(_ label: String, within timeout: TimeInterval = 30) -> Bool {
        guard shows(label, within: timeout) else { return false }
        for _ in 0..<5 {
            Gallery.settle(1)
            if let button = button(label), button.isHittable {
                button.tap()
            }
            if Gallery.wait(3, until: { button(label) == nil }) { return true }
        }
        return false
    }
}

extension XCTestCase {
    /// Attaches a screenshot of the whole screen under its export name, kept when tests pass too.
    @MainActor
    func capture(_ name: String) {
        Gallery.settle()
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Attaches what XCUITest sees of an app, as text kept when the test passes or skips too.
    @MainActor
    func attachTree(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Records a note in the result bundle, such as a screen this build does not have. The workflow
    /// copies these "Note:" lines into the job summary.
    @MainActor
    func note(_ text: String) {
        XCTContext.runActivity(named: "Note: \(text)") { _ in }
    }

    /// Allows full photo access the way a person does when the app still asks for it: Continue, then
    /// Allow Full Access in the system dialog. On the iOS 26 simulator `simctl privacy grant photos`
    /// leaves the app asking, so the full and empty jobs get access this way, and a note says so.
    /// Does nothing when the tabs show first.
    @MainActor
    func allowFullAccessIfAsked(_ app: XCUIApplication, _ evidence: Evidence) throws {
        let tabs = app.tabBars.firstMatch
        let ask = app.buttons["Continue"]
        let deadline = Date().addingTimeInterval(30)
        while !tabs.exists, !ask.exists, Date() < deadline {
            Gallery.settle(0.5)
        }
        guard ask.exists else { return }
        ask.tap()
        let allow = Gallery.springboard.buttons.matching(NSPredicate(
            format: "label BEGINSWITH[c] 'Allow Full Access' OR label ==[c] 'Allow Access to All Photos'"
        )).firstMatch
        let shown = allow.waitForExistence(timeout: 20)
        capture(evidence.name("systemdialog"))
        try require(shown, "The system photo-access dialog showed no Allow Full Access button.")
        allow.tap()
        note("access: simctl privacy grant left the app asking, so full access was allowed in the system dialog")
    }
}
