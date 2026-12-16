import Foundation

/// The owner's choices about how Gallery looks and starts. Kept in Gallery's own container.
public struct GallerySettings: Equatable, Sendable {
    public enum StartTab: String, Codable, CaseIterable, Sendable {
        case library
        case albums
        case search
    }

    public enum Order: String, Codable, CaseIterable, Sendable {
        case newestFirst
        case oldestFirst
        case recentlyChanged
    }

    public static let columnRange = 2...7
    public static let slideshowChoices = [3, 5, 10]

    /// Grid columns, shared by every grid.
    public var columns = 4 {
        didSet { columns = min(max(columns, Self.columnRange.lowerBound), Self.columnRange.upperBound) }
    }
    /// The Library tab's order. Albums stay newest first.
    public var order = Order.newestFirst
    public var showsMonthHeaders = true
    public var showsVideoLength = true
    /// Leaves screenshots out of the Library tab only; they stay in albums and search.
    public var hidesScreenshots = false
    public var startTab = StartTab.library
    /// Opens on the tab that was open last instead of `startTab`.
    public var reopensLastTab = false
    public var lastTab = StartTab.library
    /// Seconds each photo stays up in a slideshow.
    public var slideshowSeconds = 5

    public init() {}

    /// The tab to open on.
    public var openingTab: StartTab { reopensLastTab ? lastTab : startTab }
}

extension GallerySettings: StoredList {
    /// Every field is optional, so a setting added later or a value this version doesn't know falls
    /// back to its default instead of losing the rest.
    private struct Stored: Codable {
        var version: Int
        var columns: Int?
        var order: String?
        var showsMonthHeaders: Bool?
        var showsVideoLength: Bool?
        var hidesScreenshots: Bool?
        var startTab: String?
        var reopensLastTab: Bool?
        var lastTab: String?
        var slideshowSeconds: Int?
    }

    public static let formatVersion = 1

    public func encoded() throws -> Data {
        try JSONEncoder().encode(Stored(
            version: Self.formatVersion,
            columns: columns,
            order: order.rawValue,
            showsMonthHeaders: showsMonthHeaders,
            showsVideoLength: showsVideoLength,
            hidesScreenshots: hidesScreenshots,
            startTab: startTab.rawValue,
            reopensLastTab: reopensLastTab,
            lastTab: lastTab.rawValue,
            slideshowSeconds: slideshowSeconds
        ))
    }

    public static func decode(_ data: Data) throws -> GallerySettings? {
        guard try FormatVersion.read(from: data) <= formatVersion else { return nil }
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        var settings = GallerySettings()
        settings.columns = stored.columns ?? settings.columns
        settings.order = stored.order.flatMap(Order.init) ?? settings.order
        settings.showsMonthHeaders = stored.showsMonthHeaders ?? settings.showsMonthHeaders
        settings.showsVideoLength = stored.showsVideoLength ?? settings.showsVideoLength
        settings.hidesScreenshots = stored.hidesScreenshots ?? settings.hidesScreenshots
        settings.startTab = stored.startTab.flatMap(StartTab.init) ?? settings.startTab
        settings.reopensLastTab = stored.reopensLastTab ?? settings.reopensLastTab
        settings.lastTab = stored.lastTab.flatMap(StartTab.init) ?? settings.lastTab
        if let seconds = stored.slideshowSeconds, slideshowChoices.contains(seconds) {
            settings.slideshowSeconds = seconds
        }
        return settings
    }
}
