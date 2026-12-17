import Foundation

/// Takes the place where a photo was taken out of its file. Nothing in the file moves, so the picture
/// and its HDR data stay as they are and are never compressed again.
///
/// - The camera writes the location into the EXIF data. It has a directory of its own there, which is
///   overwritten with zeros. The capture date and everything else in the EXIF data stays.
/// - Photo editors and drones add notes, and these can name a place too. Such a note is emptied as a
///   whole, because its caption or keywords could name the place as well.
/// - Some Android phones put a short clip behind the picture, which can have a place of its own.
///   Samsung phones add the code of the country they are in.
///
/// This knows the usual ways to write a place down, not all of them, so the caller has to check the
/// result.
public enum PhotoLocation {
    /// How the names of the fields begin that hold a place.
    private static let placeNames = [
        "GPS", "Gps", "Latitude", "Longitude", "City", "State", "Country", "Location", "location",
    ]
    /// The same fields in IPTC data, which has numbers instead of names.
    private static let placeNumbers: [UInt8] = [26, 27, 90, 92, 95, 100, 101]
    private static let iptcSignature = "Photoshop 3.0\0"
    /// The parts of a video that hold a place, by the four letters of their type.
    private static let placeBoxes = [[0xA9] + Array("xyz".utf8), Array("loci".utf8)]
    /// Such a part is a few dozen bytes long. Anything else is picture data that looks like one.
    private static let placeBoxLengths = 9...4096
    /// Samsung's name for the country code. The digits come right after it.
    private static let countryCode = "MCC_Data"
    private static let locationTag = 0x8825
    private static let entryLength = 12
    /// Bytes per value for the TIFF types 1 to 13.
    private static let valueLengths = [1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4]

    /// Erases every location in a photo file. Returns false when some EXIF data is damaged, since a
    /// location may still be in there.
    public static func erase(from photo: inout Data) -> Bool {
        let blocks = exifBlocks(in: photo)
        let notes = notes(in: photo)
        // A photo has a few of these. A file with a thousand is made to keep Gallery busy.
        guard blocks.count + notes.count < 1000 else { return false }
        var isErased = true
        for block in blocks where !eraseLocation(from: &photo, block: block) {
            isErased = false
        }
        for note in notes where namesPlace(photo[note]) {
            photo.replaceSubrange(note, with: repeatElement(UInt8(ascii: " "), count: note.count))
        }
        eraseBehindPicture(from: &photo)
        return isErased
    }

    /// Whether a metadata field with this name holds a place.
    public static func isPlace(_ name: String) -> Bool {
        placeNames.contains { name.hasPrefix($0) }
    }

    /// Every position of a text in the file. `Data` has a search too, but some versions of it copy the
    /// file for every match.
    private static func positions(of text: some Sequence<UInt8>, in photo: Data) -> [Int] {
        let text = Array(text)
        return photo.withUnsafeBytes { file in
            var positions: [Int] = []
            var next = 0
            while let start = file.baseAddress, next <= file.count - text.count,
                  let match = memchr(start + next, Int32(text[0]), file.count - text.count - next + 1) {
                let position = start.distance(to: match)
                if memcmp(match, text, text.count) == 0 { positions.append(photo.startIndex + position) }
                next = position + 1
            }
            return positions
        }
    }

    // MARK: What phones put behind the picture

    private static func eraseBehindPicture(from photo: inout Data) {
        for type in placeBoxes.flatMap({ positions(of: $0, in: photo) }) {
            // The length of a part comes right before its type, and counts from there.
            let digits = photo[..<type].suffix(4)
            let length = digits.reduce(0) { $0 << 8 | Int($1) }
            let end = type - 4 + length
            guard digits.count == 4, placeBoxLengths.contains(length), end <= photo.endIndex else { continue }
            // The type goes too. Players skip a part of unknown type.
            photo.resetBytes(in: type..<end)
        }
        for name in positions(of: countryCode.utf8, in: photo) {
            let digits = photo[(name + countryCode.utf8.count)...].prefix { (0x30...0x39).contains($0) }
            photo.resetBytes(in: digits.startIndex..<digits.endIndex)
        }
    }

    // MARK: Notes

    private static func namesPlace(_ note: Data) -> Bool {
        // Some notes use two bytes per letter. Without the zeros they read like the others.
        let text = note.filter { $0 != 0 }
        if placeNames.contains(where: { !positions(of: ":\($0)".utf8, in: text).isEmpty }) { return true }
        // Only IPTC data has numbers for its fields. In other data, the same bytes are a coincidence.
        return note.starts(with: iptcSignature.utf8)
            && placeNumbers.contains { !positions(of: [0x1C, 2, $0], in: note).isEmpty }
    }

    private static func notes(in photo: Data) -> [Range<Int>] {
        var notes: [Range<Int>] = []
        // A JPEG gives every note a segment of its own. A marker, the length and a signature come first.
        let segments: [(marker: UInt8, signature: String)] = [
            (0xE1, "http://ns.adobe.com/xap/1.0/\0"),
            (0xE1, "http://ns.adobe.com/xmp/extension/\0"),
            (0xED, iptcSignature),
            (0xEB, "JP"), // Content Credentials
        ]
        for segment in segments {
            for start in positions(of: segment.signature.utf8, in: photo) {
                let header = [UInt8](photo[..<start].suffix(4))
                guard header.count == 4, header[0] == 0xFF, header[1] == segment.marker else { continue }
                let end = start - 2 + (Int(header[2]) << 8 | Int(header[3]))
                if end > start { notes.append(start..<min(end, photo.endIndex)) }
            }
        }
        // Other files keep a note as one piece of XML. Its outer tags stay, so it's still valid. A PNG
        // has checksums that would no longer match, so it's left alone.
        guard !photo.starts(with: [0xFF, 0xD8]), !photo.starts(with: [0x89, 0x50, 0x4E, 0x47])
        else { return notes }
        var openings = positions(of: "<rdf:RDF".utf8, in: photo)[...]
        for end in positions(of: "</rdf:RDF>".utf8, in: photo) {
            let before = openings.prefix { $0 < end }
            openings = openings.dropFirst(before.count)
            // Text has no zeros. If there is one, the two tags don't belong together.
            guard let opening = before.last, let bracket = photo[opening..<end].firstIndex(of: UInt8(ascii: ">")),
                  !photo[bracket..<end].contains(0)
            else { continue }
            notes.append(bracket + 1..<end)
        }
        return notes
    }

    // MARK: EXIF data

    /// Where EXIF data starts in the file: at a TIFF header. The word "Exif" and two zeros come right
    /// before it. Some HEIC files leave the word out and have four zeros there. A TIFF or DNG file is
    /// EXIF data from its first byte.
    private static func exifBlocks(in photo: Data) -> [Int] {
        let word = Data("Exif\0\0".utf8)
        let isHEIC = photo.dropFirst(4).starts(with: Data("ftyp".utf8))
        return (positions(of: "II*\0".utf8, in: photo) + positions(of: "MM\0*".utf8, in: photo)).filter { start in
            let before = photo[..<start]
            return before.isEmpty || before.suffix(6) == word || (isHEIC && before.suffix(4) == Data(count: 4))
        }
    }

    /// Positions in here count from the start of the EXIF data, as they do in the data itself.
    private static func eraseLocation(from photo: inout Data, block: Int) -> Bool {
        let length = photo.endIndex - block
        let isLittleEndian = photo[block] == UInt8(ascii: "I")

        func number(at position: Int, bytes: Int) -> Int? {
            guard position <= length - bytes else { return nil }
            let digits = photo[(block + position)..<(block + position + bytes)]
            return (isLittleEndian ? Array(digits.reversed()) : Array(digits)).reduce(0) { $0 << 8 | Int($1) }
        }
        /// The entries of the directory at a position, or nil if it doesn't fit in the file.
        func entries(at directory: Int) -> [Int]? {
            guard let count = number(at: directory, bytes: 2), directory + 2 + count * entryLength <= length
            else { return nil }
            return (0..<count).map { directory + 2 + $0 * entryLength }
        }

        guard let directory = number(at: 4, bytes: 4), let mainEntries = entries(at: directory) else { return false }
        guard let pointer = mainEntries.first(where: { number(at: $0, bytes: 2) == locationTag }) else { return true }
        guard let location = number(at: pointer + 8, bytes: 4), let locationEntries = entries(at: location)
        else { return false }

        var erased = [location..<(location + 2 + locationEntries.count * entryLength)]
        for entry in locationEntries {
            guard let type = number(at: entry + 2, bytes: 2), (1...valueLengths.count).contains(type),
                  let count = number(at: entry + 4, bytes: 4), let position = number(at: entry + 8, bytes: 4)
            else { return false }
            // A value of up to four bytes is in the entry itself.
            let valueLength = count * valueLengths[type - 1]
            if valueLength > 4 {
                guard position + valueLength <= length else { return false }
                erased.append(position..<(position + valueLength))
            }
        }
        for range in erased {
            photo.resetBytes(in: (block + range.lowerBound)..<(block + range.upperBound))
        }

        // The entry that pointed to the location goes too. The entries behind it and the position of
        // the next directory, which follows the last entry, move up.
        let end = min(directory + 2 + mainEntries.count * entryLength + 4, length)
        let behind = Array(photo[(block + pointer + entryLength)..<(block + end)])
        photo.replaceSubrange(
            (block + pointer)..<(block + end),
            with: behind + [UInt8](repeating: 0, count: entryLength)
        )
        let count = UInt16(mainEntries.count - 1)
        let countBytes = [UInt8(count >> 8), UInt8(count & 0xFF)]
        photo.replaceSubrange(
            (block + directory)..<(block + directory + 2),
            with: isLittleEndian ? countBytes.reversed() : countBytes
        )
        return true
    }
}
