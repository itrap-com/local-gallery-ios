import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LocalGallery

/// Sharing without location promises two things: the place is gone, and the picture is the same file
/// otherwise.
final class ShareWithoutLocationTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testThePlaceIsRemovedAndTheRestStays() throws {
        let source = folder.appendingPathComponent("source.jpg")
        let copy = folder.appendingPathComponent("copy.jpg")
        try writePicture(to: source, properties: [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 34.25, kCGImagePropertyGPSLongitudeRef: "E",
            ],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
        ])
        XCTAssertNotNil(try properties(of: source)[kCGImagePropertyGPSDictionary], "the test picture needs a place to lose")

        XCTAssertTrue(ShareExporter.copyImageWithoutLocation(from: source, to: copy, type: .jpeg))

        let shared = try properties(of: copy)
        XCTAssertNil(shared[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(captureDate(shared), "2024:05:06 07:08:09")
        XCTAssertEqual(try pixels(of: copy), try pixels(of: source))
        XCTAssertEqual(try compressedPicture(in: copy), try compressedPicture(in: source), "the picture isn't compressed again")
    }

    func testAHEICPhotoLosesItsPlaceAndKeepsTheRest() throws {
        let source = folder.appendingPathComponent("source.heic")
        let copy = folder.appendingPathComponent("copy.heic")
        try PlaceSamples.heic.write(to: source)
        let original = try properties(of: source)
        XCTAssertNotNil(original[kCGImagePropertyGPSDictionary], "the test picture needs a place to lose")

        XCTAssertTrue(ShareExporter.copyImageWithoutLocation(from: source, to: copy, type: .heic))

        let shared = try properties(of: copy)
        XCTAssertNil(shared[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(captureDate(shared), "2024:05:06 07:08:09")
        XCTAssertEqual(orientation(shared), orientation(original), "the picture isn't turned")
        XCTAssertEqual(try Data(contentsOf: copy).count, PlaceSamples.heic.count, "the picture isn't written again")
    }

    func testThePlaceNameAPhotoEditorAddedIsRemovedToo() throws {
        let source = folder.appendingPathComponent("source.jpg")
        let copy = folder.appendingPathComponent("copy.jpg")
        try writePicture(to: source, properties: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Somewhere"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
        ])
        XCTAssertEqual(city(try properties(of: source)), "Somewhere", "the test picture needs a place to lose")

        XCTAssertTrue(ShareExporter.copyImageWithoutLocation(from: source, to: copy, type: .jpeg))

        let shared = try properties(of: copy)
        XCTAssertNil(shared[kCGImagePropertyGPSDictionary])
        XCTAssertNil(city(shared))
        XCTAssertEqual(captureDate(shared), "2024:05:06 07:08:09")
        XCTAssertEqual(try compressedPicture(in: copy), try compressedPicture(in: source), "the picture isn't compressed again")
    }

    func testAPictureIsNeverTurned() throws {
        // Here only the note that names the place says which way up the picture is.
        let source = folder.appendingPathComponent("source.jpg")
        let copy = folder.appendingPathComponent("copy.jpg")
        try writePicture(to: source, properties: [:])
        let note = Data("""
            http://ns.adobe.com/xap/1.0/\0<x:xmpmeta xmlns:x="adobe:ns:meta/">\
            <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description \
            xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" \
            tiff:Orientation="6" photoshop:City="Somewhere"/></rdf:RDF></x:xmpmeta>
            """.utf8)
        var file = try Data(contentsOf: source)
        file.insert(contentsOf: Data([0xFF, 0xE1, UInt8((note.count + 2) >> 8), UInt8((note.count + 2) & 0xFF)]) + note, at: 2)
        try file.write(to: source)

        if ShareExporter.copyImageWithoutLocation(from: source, to: copy, type: .jpeg) {
            XCTAssertEqual(orientation(try properties(of: copy)), orientation(try properties(of: source)))
        }
    }

    func testAVideoLosesItsPlace() async throws {
        let source = folder.appendingPathComponent("source.mov")
        let copy = folder.appendingPathComponent("copy.mov")
        try PlaceSamples.movie.write(to: source)
        XCTAssertNotNil(PlaceSamples.movie.range(of: PlaceSamples.movieCoordinates), "the test video needs a place to lose")

        let isCopied = await ShareExporter.copyVideoWithoutLocation(from: source, to: copy, ext: "mov")

        XCTAssertTrue(isCopied)
        XCTAssertNil(try Data(contentsOf: copy).range(of: PlaceSamples.movieCoordinates))
    }

    func testAFileThatIsNotAPictureIsRefused() throws {
        let source = folder.appendingPathComponent("broken.jpg")
        let copy = folder.appendingPathComponent("copy.jpg")
        try Data("not a picture".utf8).write(to: source)
        XCTAssertFalse(ShareExporter.copyImageWithoutLocation(from: source, to: copy, type: .jpeg))
    }

    // MARK: Pictures

    /// A small gradient, so a second round of JPEG compression would show in the pixels.
    private func writePicture(to url: URL, properties: [CFString: Any]) throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        for x in 0..<64 {
            context.setFillColor(red: CGFloat(x) / 64, green: 0.4, blue: 1 - CGFloat(x) / 64, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 48))
        }
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func properties(of url: URL) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func captureDate(_ properties: [CFString: Any]) -> String? {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return exif?[kCGImagePropertyExifDateTimeOriginal] as? String
    }

    private func orientation(_ properties: [CFString: Any]) -> Int {
        properties[kCGImagePropertyOrientation] as? Int ?? 1
    }

    private func city(_ properties: [CFString: Any]) -> String? {
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        return iptc?[kCGImagePropertyIPTCCity] as? String
    }

    /// Everything from the last start-of-scan marker on. Compressing a JPEG again often gives the same
    /// pixels, so only these bytes show that it didn't happen.
    private func compressedPicture(in url: URL) throws -> Data {
        let file = try Data(contentsOf: url)
        let marker = try XCTUnwrap(file.range(of: Data([0xFF, 0xDA]), options: .backwards))
        return file[marker.lowerBound...]
    }

    private func pixels(of url: URL) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try XCTUnwrap(image.dataProvider?.data) as Data
    }
}
