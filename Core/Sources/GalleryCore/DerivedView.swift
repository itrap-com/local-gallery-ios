import Foundation

/// The few facts about an item that Gallery's own views and searches look at.
public struct MediaFacts: Equatable, Sendable {
    public let date: Date?
    public let isVideo: Bool
    public let width: Int
    public let height: Int
    /// Length in seconds; 0 for photos.
    public let duration: Double

    public init(date: Date?, isVideo: Bool, width: Int, height: Int, duration: Double) {
        self.date = date
        self.isVideo = isVideo
        self.width = width
        self.height = height
        self.duration = duration
    }
}

/// The shape of a picture or frame, from its reported pixel size only. Same limits as on Android.
public enum MediaShape: Hashable, Sendable {
    case panorama
    case landscape
    case portrait
    case square

    /// 21:9 is about 2.33; 2.35 catches true panoramas without taking in 16:9.
    static let panoramaAspect = 2.35

    /// Returns nil when the size isn't known: it is never guessed.
    public init?(width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        let aspect = Double(width) / Double(height)
        if max(aspect, 1 / aspect) >= Self.panoramaAspect {
            self = .panorama
        } else if aspect > 1.05 {
            self = .landscape
        } else if aspect < 1 / 1.05 {
            self = .portrait
        } else {
            self = .square
        }
    }
}

/// A video's length, where it is worth a name. Same limits as on Android.
public enum ClipLength: Hashable, Sendable {
    /// Under 30 seconds.
    case short
    /// Five minutes or more.
    case long

    /// Returns nil for lengths in between and for an unknown length.
    public init?(seconds: Double) {
        if seconds > 0, seconds < 30 {
            self = .short
        } else if seconds >= 5 * 60 {
            self = .long
        } else {
            return nil
        }
    }
}

extension MediaFacts {
    var shape: MediaShape? { MediaShape(width: width, height: height) }
    var clipLength: ClipLength? { isVideo ? ClipLength(seconds: duration) : nil }
}

/// A calendar span that ends now.
public enum RecentSpan: String, CaseIterable, Sendable {
    case today
    case thisWeek
    case thisMonth
    case thisYear
    case last30Days

    /// The half-open interval to look in. Weeks start on the day the iPhone's calendar says.
    public func interval(now: Date, calendar: Calendar) -> DateInterval? {
        switch self {
        case .today: return calendar.dateInterval(of: .day, for: now)
        case .thisWeek: return calendar.dateInterval(of: .weekOfYear, for: now)
        case .thisMonth: return calendar.dateInterval(of: .month, for: now)
        case .thisYear: return calendar.dateInterval(of: .year, for: now)
        case .last30Days:
            guard let start = calendar.date(byAdding: .day, value: -30, to: now),
                  let end = calendar.date(byAdding: .day, value: 1, to: now)
            else { return nil }
            return DateInterval(start: start, end: end)
        }
    }
}

/// Views Gallery builds from dates, shapes and lengths. Nothing looks at what a picture shows.
public enum DerivedView: String, CaseIterable, Sendable {
    case onThisDay
    case thisWeek
    case thisMonth
    case thisYear
    case last30Days
    case portraits
    case landscapes
    case squares
    case shortClips
    case longVideos

    /// The date span the view covers, when that alone describes it. The photo library can fetch it
    /// directly; the other views check each item with `contains`.
    public var span: RecentSpan? {
        switch self {
        case .thisWeek: .thisWeek
        case .thisMonth: .thisMonth
        case .thisYear: .thisYear
        case .last30Days: .last30Days
        default: nil
        }
    }

    /// Whether an item belongs in the view. Items without a usable date, size or length are left
    /// out rather than guessed at.
    public func contains(_ item: MediaFacts, now: Date, calendar: Calendar) -> Bool {
        if let span {
            guard let date = item.date, let interval = span.interval(now: now, calendar: calendar) else { return false }
            return date >= interval.start && date < interval.end
        }
        switch self {
        case .onThisDay: return item.date.map { Self.isOnThisDay($0, now: now, calendar: calendar) } ?? false
        case .portraits: return item.shape == .portrait
        case .landscapes: return item.shape == .landscape
        case .squares: return item.shape == .square
        case .shortClips: return item.clipLength == .short
        case .longVideos: return item.clipLength == .long
        case .thisWeek, .thisMonth, .thisYear, .last30Days: return false
        }
    }

    /// The same month and day in an earlier year. The years aren't compared by number, because the
    /// Japanese calendar starts again at 1 with every era.
    static func isOnThisDay(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        guard let thisYear = calendar.dateInterval(of: .year, for: now), date < thisYear.start else { return false }
        let then = calendar.dateComponents([.month, .day], from: date)
        let today = calendar.dateComponents([.month, .day], from: now)
        return then.month == today.month && then.day == today.day
    }
}
