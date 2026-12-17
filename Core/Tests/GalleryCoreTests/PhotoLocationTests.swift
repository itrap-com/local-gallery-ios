import Foundation
import XCTest
@testable import GalleryCore

final class PhotoLocationTests: XCTestCase {
    func testOnlyTheLocationChanges() {
        for order in ByteOrder.allCases {
            var photo = jpeg(exif(order, hasLocation: true))
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, jpeg(exif(order, hasLocation: false)), "\(order)")
        }
    }

    func testEveryPictureInTheFileIsCleaned() {
        // Some cameras attach a second picture, with EXIF data of its own, to the first one.
        var photo = jpeg(exif(.little, hasLocation: true)) + jpeg(exif(.big, hasLocation: true))
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(photo, jpeg(exif(.little, hasLocation: false)) + jpeg(exif(.big, hasLocation: false)))
    }

    func testHEICFilesWithAndWithoutTheWordExif() {
        for word in ["Exif\0\0", "\0\0\0\0"] {
            func heic(hasLocation: Bool) -> Data {
                Data("\0\0\0\u{18}ftypheic".utf8) + Data(word.utf8) + exif(.big, hasLocation: hasLocation) + picture
            }
            var photo = heic(hasLocation: true)
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, heic(hasLocation: false))
        }
    }

    func testATIFFFileIsEXIFDataFromItsFirstByte() {
        var photo = exif(.little, hasLocation: true) + picture
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(photo, exif(.little, hasLocation: false) + picture)
    }

    func testPartOfALargerFile() {
        // A slice keeps the positions of the data it was cut from.
        let file = picture + jpeg(exif(.big, hasLocation: true))
        var photo = file.dropFirst(picture.count)
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(Data(photo), jpeg(exif(.big, hasLocation: false)))
    }

    func testNothingToErase() {
        for file in [jpeg(exif(.big, hasLocation: false)), picture, Data("II*\0".utf8) + picture.prefix(0), Data()] {
            var photo = file
            let isReadable = PhotoLocation.erase(from: &photo)
            XCTAssertEqual(photo, file)
            XCTAssertEqual(isReadable, file.count != 4, "a header with nothing behind it is damaged")
        }
    }

    func testDamagedEXIFIsReportedAndLeftAlone() {
        let order = ByteOrder.big
        let damages: [(String, Int, [UInt8])] = [
            ("the first directory is outside the file", 4, order.bytes(0xFFFF_FFF0, 4)),
            ("more entries than fit", 8, order.bytes(0xFFFF, 2)),
            ("the location is outside the file", Layout.pointer + 8, order.bytes(0xFFFF_FFF0, 4)),
            ("more location entries than fit", Layout.location, order.bytes(0xFFFF, 2)),
            ("a value of unknown type", Layout.latitude + 2, order.bytes(99, 2)),
            ("a value outside the file", Layout.latitude + 8, order.bytes(0xFFFF_FFF0, 4)),
            ("a value longer than the file", Layout.latitude + 4, order.bytes(0xFFFF_FFFF, 4)),
        ]
        for (name, position, bytes) in damages {
            var block = exif(order, hasLocation: true)
            block.replaceSubrange(position..<(position + bytes.count), with: bytes)
            let file = jpeg(block)
            var photo = file
            XCTAssertFalse(PhotoLocation.erase(from: &photo), name)
            XCTAssertEqual(photo, file, name)
        }
    }

    func testANoteThatNamesAPlaceIsEmptied() {
        let notes = [
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml(#"photoshop:City="Somewhere" dc:title="At home""#)),
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml("", "<exif:GPSLatitude>12,30N</exif:GPSLatitude>")),
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml(#"drone-dji:Latitude="+12.5""#)),
            Note(0xE1, "http://ns.adobe.com/xmp/extension/\0", "<Iptc4xmpExt:LocationShown>"),
            Note(0xED, "Photoshop 3.0\0", "8BIM\u{1C}\u{02}\u{5A}\0\u{09}Somewhere"),
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml(#"photoshop:City="Somewhere""#).map { "\0\($0)" }.joined()),
            Note(0xEB, "JP\0\u{01}\0\0\0\u{01}", #"jumb{"exif:GPSLatitude": "39,21.102N"}"#),
        ]
        for note in notes {
            var photo = jpeg(exif(.big, hasLocation: true), note)
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, jpeg(exif(.big, hasLocation: false), note.emptied), note.text)
        }
    }

    func testANoteWithoutAPlaceStays() {
        let notes = [
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml(#"dc:title="Location: at home" exifEX:ISOSpeedLatitudeyyy="3""#)),
            Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", xml("", "<Iptc4xmpCore:CiAdrCity>The photographer's</Iptc4xmpCore:CiAdrCity>")),
            Note(0xED, "Photoshop 3.0\0", "8BIM\u{1C}\u{02}\u{78}\0\u{07}Caption"),
            Note(0xE2, "Photoshop 3.0\0", "not such a note: photoshop:City"),
            Note(0xEB, "JP\0\u{01}\0\0\0\u{01}", "jumb\u{1C}\u{02}\u{5A}"),
        ]
        for note in notes {
            let file = jpeg(exif(.big, hasLocation: false), note)
            var photo = file
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, file, note.text)
        }
    }

    func testANoteInAnotherKindOfFileKeepsItsOuterTags() {
        let start = "<x:xmpmeta><rdf:RDF xmlns:rdf=\"...\">", end = "</rdf:RDF></x:xmpmeta>"
        let place = #"<rdf:Description photoshop:City="Somewhere"/>"#
        let gainMap = #"<rdf:Description HDRGainMap:HDRGainMapVersion="65536"/>"#
        func heic(_ first: String) -> Data {
            Data("\0\0\0\u{18}ftypheic".utf8) + Data((start + first + end).utf8) + picture + Data((start + gainMap + end).utf8)
        }
        var photo = heic(place)
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(photo, heic(String(repeating: " ", count: place.count)))
    }

    func testOnlyTextBetweenTwoTagsIsANote() {
        // The first note is cut off, or empty. The picture behind it must not be taken for a note.
        for first in ["<rdf:RDF>photoshop:City", "<rdf:RDF/>photoshop:City", "<rdf:RDF", "</rdf:RDF>"] {
            let file = Data("\0\0\0\u{18}ftypheic".utf8) + Data(first.utf8) + picture + Data("photoshop:City</rdf:RDF>".utf8)
            var photo = file
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, file, first)
        }
    }

    func testACutOffNoteDoesNotHideTheNextOne() {
        func heic(_ text: String) -> Data {
            Data("\0\0\0\u{18}ftypheic<rdf:RDF>cut off".utf8) + picture + Data("<rdf:RDF>\(text)</rdf:RDF>".utf8)
        }
        var photo = heic("photoshop:City")
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(photo, heic(String(repeating: " ", count: 14)))
    }

    func testThePlaceInTheClipOfAMotionPhotoIsErased() {
        let place = "\0\u{12}+12.5000+034.2500/"
        func motionPhoto(_ type: [UInt8], _ content: [UInt8]) -> Data {
            jpeg(exif(.big, hasLocation: false)) + box(Array("ftyp".utf8), Array("mp42".utf8)) + Data("\0\0\0@moov".utf8)
                + box(type, content) + box(Array("name".utf8), Array("My clip".utf8)) + picture
        }
        for type in [[0xA9] + Array("xyz".utf8), Array("loci".utf8)] {
            var photo = motionPhoto(type, Array(place.utf8))
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, motionPhoto([0, 0, 0, 0], [UInt8](repeating: 0, count: place.utf8.count)))
        }
    }

    func testPictureDataThatLooksLikePartOfAClipStays() {
        let lengths = [0xFFFF_FFFF, 0, 8, 4097].map { picture + ByteOrder.big.bytes($0, 4) }
        let files = lengths.map { $0 + Data("loci".utf8) + Data(repeating: 1, count: 5000) }
            + [Data("loci+12".utf8), Data("\0\u{10}loci+12.5000".utf8), box(Array("loci".utf8), Array("+12".utf8)).prefix(10)]
        for file in files {
            var photo = file
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, file)
        }
    }

    func testTheCountryCodeOfASamsungPhoneIsErased() {
        for rest in ["\0\0\u{01}\u{0A}\u{0E}\0\0\0Image_UTC_Data1715000000000SEFHSEFT", ""] {
            func samsung(_ code: String) -> Data {
                jpeg(exif(.little, hasLocation: false)) + Data("\0\0\0\u{0A}\u{08}\0\0\0MCC_Data\(code)\(rest)".utf8)
            }
            var photo = samsung("505")
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, samsung("\0\0\0"))
        }
    }

    func testANoteWithAnImpossibleLengthIsIgnored() {
        for length in UInt8(0)...2 {
            let file = Data([0xFF, 0xD8, 0xFF, 0xED, 0, length]) + Data("Photoshop 3.0\0photoshop:City".utf8) + picture
            var photo = file
            XCTAssertTrue(PhotoLocation.erase(from: &photo))
            XCTAssertEqual(photo, file)
        }
    }

    func testAFileMadeOfNotesIsRefused() {
        for count in [999, 1000] {
            let note = Data([0xFF, 0xED, 0, 16]) + Data("Photoshop 3.0\0".utf8)
            let file = Data([0xFF, 0xD8]) + (0..<count).reduce(into: Data()) { all, _ in all += note }
            var photo = file
            XCTAssertEqual(PhotoLocation.erase(from: &photo), count < 1000)
            XCTAssertEqual(photo, file)
        }
    }

    func testAPNGIsLeftAlone() {
        let file = Data([0x89, 0x50, 0x4E, 0x47]) + Data("<rdf:RDF>photoshop:City</rdf:RDF>".utf8)
        var photo = file
        XCTAssertTrue(PhotoLocation.erase(from: &photo))
        XCTAssertEqual(photo, file)
    }

    func testNamesOfPlaces() {
        for name in ["GPSLatitude", "GpsLongtitude", "Latitude", "City", "State", "CountryCode", "LocationCreated", "location"] {
            XCTAssertTrue(PhotoLocation.isPlace(name), name)
        }
        for name in ["ISOSpeedLatitudeyyy", "SubjectLocation", "CiAdrCity", "DateTimeOriginal", "Orientation", ""] {
            XCTAssertFalse(PhotoLocation.isPlace(name), name)
        }
    }

    func testRandomDamageNeverCrashes() {
        var random = SystemRandomNumberGenerator()
        let note = xml(#"photoshop:City="Somewhere""#)
        let clip = box(Array("loci".utf8), Array("+12.5000+034.2500/".utf8)) + Data("MCC_Data505".utf8)
        for order in ByteOrder.allCases {
            let withNote = jpeg(exif(order, hasLocation: true), Note(0xE1, "http://ns.adobe.com/xap/1.0/\0", note)) + clip
            let file = order == .big ? withNote : Data("\0\0\0\u{18}ftypheic".utf8) + withNote + Data(note.utf8)
            for _ in 0..<3000 {
                var photo = file.prefix(Int.random(in: 0...file.count, using: &random))
                for _ in 0..<Int.random(in: 0...4, using: &random) where !photo.isEmpty {
                    photo[Int.random(in: 0..<photo.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                let length = photo.count
                _ = PhotoLocation.erase(from: &photo)
                XCTAssertEqual(photo.count, length)
            }
        }
    }

    // MARK: Sample files

    /// What an editor added to a JPEG: the number of the segment, its signature, and the text.
    private struct Note {
        let marker: UInt8
        let text: String

        init(_ marker: UInt8, _ signature: String, _ text: String) {
            self.marker = marker
            self.text = signature + text
        }

        var emptied: Note { Note(marker, "", String(repeating: " ", count: text.utf8.count)) }
    }

    private func xml(_ attributes: String, _ elements: String = "") -> String {
        "<rdf:RDF><rdf:Description \(attributes)>\(elements)</rdf:Description></rdf:RDF>"
    }

    private enum ByteOrder: CaseIterable {
        case little, big

        func bytes(_ number: Int, _ count: Int) -> [UInt8] {
            let bigEndian = (0..<count).map { UInt8(number >> (8 * (count - 1 - $0)) & 0xFF) }
            return self == .big ? bigEndian : bigEndian.reversed()
        }
    }

    /// Positions in the sample EXIF data.
    private enum Layout {
        static let pointer = 8 + 2 + 12
        static let location = 8 + 2 + 3 * 12 + 4
        static let locationLength = 2 + 3 * 12
        static let latitude = location + 2 + 2 * 12
        static let value = location + locationLength + 4
        static let valueLength = 24
    }

    /// Two ordinary entries with the location's entry between them, the location, and a thumbnail.
    /// Without a location, the same data as `PhotoLocation` should leave it.
    private func exif(_ order: ByteOrder, hasLocation: Bool) -> Data {
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int, valueBytes: Int = 4) -> [UInt8] {
            let padding = [UInt8](repeating: 0, count: 4 - valueBytes)
            return order.bytes(tag, 2) + order.bytes(type, 2) + order.bytes(count, 4)
                + order.bytes(value, valueBytes) + padding
        }
        let thumbnail = Layout.value + Layout.valueLength + 4
        // Right behind each part of the location is something that has to stay.
        let kept = Array("kept".utf8)
        var data = Data((order == .big ? "MM\0*" : "II*\0").utf8) + order.bytes(8, 4)
        data += order.bytes(hasLocation ? 3 : 2, 2)
        data += entry(0x0112, 3, 1, 6, valueBytes: 2) // Orientation
        if hasLocation { data += entry(0x8825, 4, 1, Layout.location) }
        data += entry(0xC4A5, 7, 4, 0x0A0B_0C0D) // Print settings
        data += order.bytes(thumbnail, 4)
        if hasLocation {
            data += order.bytes(3, 2)
            data += entry(0x0000, 1, 4, order == .big ? 0x0203_0000 : 0x0302) // Version
            data += entry(0x0001, 2, 2, Int(UInt8(ascii: "N")) << (order == .big ? 24 : 0)) // North or south
            data += entry(0x0002, 5, 3, Layout.value) // Latitude
            data += kept + (0..<6).flatMap { order.bytes(0x0101_0101 * ($0 + 1), 4) } + kept
        } else {
            data += [UInt8](repeating: 0, count: 12 + Layout.locationLength) + kept
            data += [UInt8](repeating: 0, count: Layout.valueLength) + kept
        }
        XCTAssertEqual(data.count, thumbnail, "the sample's own positions are wrong")
        return data + Data(order.bytes(0, 2)) + Data("thumbnail".utf8)
    }

    /// A part of a video: its length, the four letters of its type, and its content.
    private func box(_ type: [UInt8], _ content: [UInt8]) -> Data {
        Data(ByteOrder.big.bytes(8 + content.count, 4) + type + content)
    }

    private func jpeg(_ exif: Data, _ note: Note? = nil) -> Data {
        func segment(_ marker: UInt8, _ content: Data) -> Data {
            Data([0xFF, marker] + ByteOrder.big.bytes(content.count + 2, 2)) + content
        }
        return Data([0xFF, 0xD8]) + segment(0xE1, Data("Exif\0\0".utf8) + exif)
            + (note.map { segment($0.marker, Data($0.text.utf8)) } ?? Data()) + picture
    }

    private let picture = Data([0xFF, 0xDA]) + Data((0..<500).map { UInt8($0 * 7 % 251) }) + Data([0xFF, 0xD9])
}
