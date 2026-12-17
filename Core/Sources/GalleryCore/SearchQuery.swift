import Foundation

/// A kind of item the search box understands by name.
public enum SearchKind: String, CaseIterable, Sendable {
    case photo
    case video
    case screenshot
    case selfie
    case live
    case panorama
    case animated
    case raw
    case burst
    case slowMotion
    case timeLapse
    case favorite

    /// The narrower kinds of photo. Asking for one of them doesn't ask for every photo as well.
    static let photoKinds: Set<SearchKind> = [.screenshot, .selfie, .live, .panorama, .animated, .raw, .burst]
    static let videoKinds: Set<SearchKind> = [.slowMotion, .timeLapse]
}

/// The date part of a search: a year, a month in any year, a month of one year, or a span up to now.
///
/// Typed years and months are Gregorian, like the month names search knows, whatever calendar the
/// iPhone shows: "2024" means the same year with the Buddhist calendar.
public enum DateMatch: Equatable, Sendable {
    case recent(RecentSpan)
    case year(Int)
    case month(Int)
    case monthOfYear(month: Int, year: Int)

    /// The half-open interval to fetch, when the match is one contiguous span.
    public func interval(in calendar: Calendar, now: Date = Date()) -> DateInterval? {
        let start: DateComponents
        let length: DateComponents
        switch self {
        case .recent(let span):
            return span.interval(now: now, calendar: calendar)
        case .month:
            return nil
        case .year(let year):
            start = DateComponents(year: year, month: 1, day: 1)
            length = DateComponents(year: 1)
        case .monthOfYear(let month, let year):
            start = DateComponents(year: year, month: month, day: 1)
            length = DateComponents(month: 1)
        }
        let gregorian = calendar.gregorian
        guard let from = gregorian.date(from: start),
              let to = gregorian.date(byAdding: length, to: from)
        else { return nil }
        return DateInterval(start: from, end: to)
    }

    public func matches(_ date: Date, in calendar: Calendar, now: Date = Date()) -> Bool {
        let parts = calendar.gregorian.dateComponents([.year, .month], from: date)
        switch self {
        case .recent(let span):
            guard let interval = span.interval(now: now, calendar: calendar) else { return false }
            return date >= interval.start && date < interval.end
        case .year(let year):
            return parts.year == year
        case .month(let month):
            return parts.month == month
        case .monthOfYear(let month, let year):
            return parts.month == month && parts.year == year
        }
    }
}

/// What the owner typed, parsed locally. Search text never leaves the device and is never logged.
///
/// Recognised words become kinds ("videos", "selfie"), dates ("2024", "oct 2023", "this week"),
/// shapes ("squares") and lengths ("short clips"); every other word is a text term matched against
/// album and collection names.
public struct SearchQuery: Equatable, Sendable {
    public var kinds: Set<SearchKind>
    public var date: DateMatch?
    public var shapes: Set<MediaShape>
    public var lengths: Set<ClipLength>
    public var terms: [String]
    /// Everything typed, when it is more than one word and some of them have a meaning of their own.
    /// It finds an album called "Times Square", whose items aren't all square.
    public var phrase: String?

    public init(
        kinds: Set<SearchKind> = [],
        date: DateMatch? = nil,
        shapes: Set<MediaShape> = [],
        lengths: Set<ClipLength> = [],
        terms: [String] = [],
        phrase: String? = nil
    ) {
        self.kinds = kinds
        self.date = date
        self.shapes = shapes
        self.lengths = lengths
        self.terms = terms
        self.phrase = phrase
    }

    public var isEmpty: Bool {
        kinds.isEmpty && date == nil && shapes.isEmpty && lengths.isEmpty && terms.isEmpty
    }

    /// Whether items have to be checked one by one with `accepts`: the photo library can't search by
    /// shape or length, or by a month without a year.
    public var needsItemCheck: Bool {
        if case .month = date { return true }
        return !shapes.isEmpty || !lengths.isEmpty
    }

    /// The part of the search the photo library can't answer itself. Several shapes or lengths widen
    /// the search; a shape and a length together narrow it.
    public func accepts(_ item: MediaFacts, in calendar: Calendar, now: Date = Date()) -> Bool {
        if !shapes.isEmpty {
            guard let shape = item.shape, shapes.contains(shape) else { return false }
        }
        if !lengths.isEmpty {
            guard let length = item.clipLength, lengths.contains(length) else { return false }
        }
        guard let match = date else { return true }
        return item.date.map { match.matches($0, in: calendar, now: now) } ?? false
    }

    static let kindWords: [String: SearchKind] = [
        "photo": .photo, "photos": .photo, "picture": .photo, "pictures": .photo, "image": .photo,
        "images": .photo, "pic": .photo, "pics": .photo,
        "video": .video, "videos": .video, "movie": .video, "movies": .video, "clip": .video,
        "clips": .video,
        "screenshot": .screenshot, "screenshots": .screenshot,
        "selfie": .selfie, "selfies": .selfie,
        "live": .live,
        "panorama": .panorama, "panoramas": .panorama, "pano": .panorama, "panos": .panorama,
        "gif": .animated, "gifs": .animated, "animated": .animated, "raw": .raw,
        "burst": .burst, "bursts": .burst,
        "slomo": .slowMotion, "slowmo": .slowMotion,
        "timelapse": .timeLapse, "timelapses": .timeLapse,
        "favorite": .favorite, "favorites": .favorite, "favourite": .favorite,
        "favourites": .favorite, "fav": .favorite, "favs": .favorite, "loved": .favorite,
    ]

    static let shapeWords: [String: MediaShape] = [
        "portrait": .portrait, "portraits": .portrait, "vertical": .portrait,
        "landscape": .landscape, "landscapes": .landscape, "horizontal": .landscape,
        "square": .square, "squares": .square,
    ]

    /// Words typed apart, joined before they are looked up. Android's one-word spellings
    /// ("shortclip", "thisweek") work too.
    private static let phrases: [[String]: String] = {
        var phrases: [[String]: String] = [
            ["slo", "mo"]: "slomo", ["slow", "motion"]: "slomo", ["slow", "mo"]: "slomo",
            ["time", "lapse"]: "timelapse", ["time", "lapses"]: "timelapse",
            ["this", "week"]: "thisweek", ["this", "month"]: "thismonth", ["this", "year"]: "thisyear",
            ["last", "30", "days"]: "last30days",
        ]
        for noun in ["clip", "clips", "video", "videos"] {
            phrases[["short", noun]] = "shortclip"
            phrases[["long", noun]] = "longvideo"
        }
        return phrases
    }()

    private static let lengthWords: [String: ClipLength] = [
        "shortclip": .short, "shortclips": .short, "longvideo": .long, "longvideos": .long,
    ]

    private static let recentWords: [String: RecentSpan] = [
        "today": .today, "thisweek": .thisWeek, "thismonth": .thisMonth, "thisyear": .thisYear,
        "last30days": .last30Days,
    ]

    private static func joinPhrases(_ words: [String]) -> [String] {
        var joined: [String] = []
        var index = 0
        while index < words.count {
            let match = [3, 2].lazy
                .filter { index + $0 <= words.count }
                .compactMap { count in phrases[Array(words[index..<(index + count)])].map { (count, $0) } }
                .first
            joined.append(match?.1 ?? words[index])
            index += match?.0 ?? 1
        }
        return joined
    }

    static let monthWords: [String: Int] = {
        let names = ["january", "february", "march", "april", "may", "june", "july", "august",
                     "september", "october", "november", "december"]
        var words: [String: Int] = [:]
        for (index, name) in names.enumerated() {
            words[name] = index + 1
            words[String(name.prefix(3))] = index + 1
        }
        words["sept"] = 9
        return words
    }()

    /// Words that only glue a query together ("videos from 2024").
    static let fillerWords: Set<String> = ["in", "from", "of", "the", "and", "on", "at", "my"]

    /// Splits text into lowercase words. Punctuation only separates them, and an apostrophe, straight
    /// or curly, is left out: "Mum’s" is "mums".
    static func words(in text: String) -> [String] {
        text.lowercased()
            .filter { $0 != "'" && $0 != "’" }
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Whether the name of an album or collection contains every one of the terms. Names are split
    /// the way typed text is, so "mum & dad 2024" finds "Mum & Dad 2024".
    public static func name(_ name: String, contains terms: [String]) -> Bool {
        let name = words(in: name).joined(separator: " ")
        return terms.allSatisfy(name.contains)
    }

    public static func parse(_ text: String) -> SearchQuery {
        var query = SearchQuery()
        var month: Int?
        var year: Int?
        var recent: RecentSpan?
        let typed = words(in: text)
        for word in joinPhrases(typed) {
            if let kind = kindWords[word] {
                query.kinds.insert(kind)
            } else if let shape = shapeWords[word] {
                query.shapes.insert(shape)
            } else if let length = lengthWords[word] {
                query.lengths.insert(length)
            } else if let span = recentWords[word], recent == nil {
                recent = span
            } else if let number = Int(word), word.count == 4, (1900...2100).contains(number), year == nil {
                year = number
            } else if let value = monthWords[word], month == nil {
                month = value
            } else if fillerWords.contains(word) {
                continue
            } else {
                query.terms.append(word)
            }
        }
        switch (month, year) {
        case let (month?, year?): query.date = .monthOfYear(month: month, year: year)
        case let (month?, nil): query.date = .month(month)
        case let (nil, year?): query.date = .year(year)
        case (nil, nil): query.date = recent.map(DateMatch.recent)
        }
        // "live photos" asks for Live Photos, not every photo; "slo-mo videos" not every video.
        if !query.kinds.isDisjoint(with: SearchKind.photoKinds) {
            query.kinds.remove(.photo)
        }
        if !query.kinds.isDisjoint(with: SearchKind.videoKinds) {
            query.kinds.remove(.video)
        }
        if typed.count > 1, query.terms.count < typed.count {
            query.phrase = typed.joined(separator: " ")
        }
        return query
    }
}
