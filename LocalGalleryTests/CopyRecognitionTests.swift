import GalleryCore
import ImageIO
import UIKit
import XCTest
@testable import LocalGallery

/// Clean Duplicates has to recognize copies in pictures that iOS itself compressed and scaled. Its
/// limits were measured with other software on a desktop computer (docs/adr/IOS-0001).
final class CopyRecognitionTests: XCTestCase {
    private let width = 2400.0
    private let height = 1800.0

    func testASmallerCopyIsTheSamePicture() throws {
        let original = try Sample(photo(), quality: 0.9)
        for (side, quality) in [(1600.0, 0.75), (1280, 0.6), (1080, 0.75), (640, 0.6)] {
            let copy = try Sample(photo(width: side), quality: quality)
            XCTAssertTrue(original.mayBeCopy(of: copy), "\(Int(side)) pixels wide")
            XCTAssertTrue(original.detail.showsSamePicture(as: copy.detail), "\(Int(side)) pixels wide")
        }
    }

    func testAPictureCompressedHarderIsTheSamePicture() throws {
        let original = try Sample(photo(), quality: 0.9)
        let copy = try Sample(photo(), quality: 0.4)
        XCTAssertTrue(original.mayBeCopy(of: copy))
        XCTAssertTrue(original.detail.showsSamePicture(as: copy.detail))
    }

    /// The shots people take in a row: the camera moved a little, or something small did.
    func testAnotherShotIsAnotherPicture() throws {
        let original = try Sample(photo(), quality: 0.9)
        let moved = try Sample(photo(shift: 12), quality: 0.9)
        XCTAssertFalse(original.detail.showsSamePicture(as: moved.detail), "moved by half a percent of its width")
        let changed = try Sample(photo { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 1200, y: 300, width: 60, height: 60))
        }, quality: 0.9)
        XCTAssertTrue(original.mayBeCopy(of: changed), "the small look can't tell")
        XCTAssertFalse(original.detail.showsSamePicture(as: changed.detail))
    }

    // MARK: Helpers

    /// What a scan sees of a picture: iOS decodes the file and makes a small version of it.
    private struct Sample {
        let look: PictureLook
        let detail: PictureDetail

        init(_ picture: UIImage, quality: CGFloat) throws {
            let file = try XCTUnwrap(picture.jpegData(compressionQuality: quality))
            let aspect = picture.size.width / picture.size.height
            look = try XCTUnwrap(PictureSampler.look(of: try Self.preview(of: file, side: 160), aspect: aspect))
            detail = try XCTUnwrap(PictureSampler.detail(of: try Self.preview(of: file, side: 1024)))
        }

        func mayBeCopy(of other: Sample) -> Bool {
            CopyGrouping.likelyCopies([look, other.look]) == [[0, 1]]
        }

        private static func preview(of file: Data, side: Int) throws -> UIImage {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(file as CFData, nil))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            return UIImage(cgImage: try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)))
        }
    }

    /// A made-up photo with soft and sharp edges, the same one every time. It is drawn at its full size
    /// and then made `width` pixels wide, as a messenger would.
    private func photo(width: Double? = nil, shift: Double = 0, change: (CGContext) -> Void = { _ in }) -> UIImage {
        let full = draw(CGSize(width: self.width, height: height)) { context in
            UIColor(red: 0.55, green: 0.68, blue: 0.82, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: self.width, height: height))
            context.translateBy(x: shift, y: 0)
            var random = Generator()
            for _ in 0..<400 {
                UIColor(
                    red: random.next(), green: random.next(), blue: random.next(), alpha: 0.3 + 0.7 * random.next()
                ).setFill()
                let size = 20 + 300 * random.next() * random.next()
                let box = CGRect(
                    x: random.next() * (self.width + 400) - 200, y: random.next() * height,
                    width: size, height: size * (0.4 + random.next())
                )
                if random.next() < 0.5 {
                    context.fillEllipse(in: box)
                } else {
                    context.fill(box)
                }
            }
            change(context)
        }
        guard let width else { return full }
        let size = CGSize(width: width, height: (width * height / self.width).rounded())
        return draw(size) { _ in full.draw(in: CGRect(origin: .zero, size: size)) }
    }

    private func draw(_ size: CGSize, _ content: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { content($0.cgContext) }
    }

    /// The same numbers from 0 to 1 on every run.
    private struct Generator {
        private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31)
        }
    }
}
