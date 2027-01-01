import AVFoundation
import GalleryCore
import Photos
import UIKit

/// Works out what a photo or the first frame of a video looks like, from a small version that is
/// already on this iPhone. It shows the photo as edited, and works for most originals that are only in
/// iCloud too.
///
/// The functions that take an asset block while iOS prepares the small version, so they are never
/// called on the main thread.
enum PictureSampler {
    static func look(of asset: PHAsset) -> PictureLook? {
        autoreleasepool {
            guard let image = preview(of: asset, side: 160) else { return nil }
            let size = asset.pixelHeight > 0
                ? CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
                : image.size
            return look(
                of: image, aspect: size.width / size.height, isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot)
            )
        }
    }

    static func look(of image: UIImage, aspect: Double, isScreenshot: Bool = false) -> PictureLook? {
        PictureLook(
            rgba: pixels(of: image, width: PictureLook.sampleWidth, height: PictureLook.sampleHeight),
            aspect: aspect,
            isScreenshot: isScreenshot
        )
    }

    /// Returns nil when this iPhone only has a version that is too small to tell copies apart.
    ///
    /// The version asked for first is four times as large as the drawing. iOS may make it in one way for
    /// an original and in another for its copy, and at that size it makes little difference.
    ///
    /// Of a photo that is only in iCloud, iOS keeps a version of about 342 x 256 pixels. It hands that
    /// out when asked for a small one, and a tiny one when asked for more
    /// (https://github.com/mluisbrown/PhotoKitBug).
    static func detail(of asset: PHAsset) -> PictureDetail? {
        autoreleasepool {
            for side in [4 * PictureDetail.sampleSide, PictureDetail.sampleSide] {
                if let image = preview(of: asset, side: CGFloat(side)), fillsDrawing(image, of: asset) {
                    return detail(of: image)
                }
            }
            return nil
        }
    }

    /// Whether a version is at least as large as the drawing in both directions, or all there is of a
    /// small picture. One that had to be enlarged is blurred, and looks unlike a sharp one of its copy.
    private static func fillsDrawing(_ image: UIImage, of asset: PHAsset) -> Bool {
        let sides = [image.size.width * image.scale, image.size.height * image.scale]
        let original = min(asset.pixelWidth, asset.pixelHeight)
        let needed = original > 0 ? min(original, PictureDetail.sampleSide) : PictureDetail.sampleSide
        // A panorama stays flatter than the drawing. Every version of it is blurred in the same way.
        return sides.allSatisfy { $0 >= CGFloat(needed) }
            || sides.contains { $0 >= CGFloat(3 * PictureDetail.sampleSide) }
    }

    /// Reads the picture at its own size, because `PictureDetail` makes it smaller in a way of its own. Only
    /// one that is larger than asked for is drawn smaller.
    static func detail(of image: UIImage) -> PictureDetail? {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let share = min(1, CGFloat(4 * PictureDetail.sampleSide) / max(size.width, size.height))
        let width = max(1, Int((size.width * share).rounded()))
        let height = max(1, Int((size.height * share).rounded()))
        return PictureDetail(rgba: pixels(of: image, width: width, height: height), width: width, height: height)
    }

    /// How sharp a photo is, from a grey version `Sharpness.side` pixels long. Returns nil when this iPhone only
    /// has a smaller version, as of a photo only in iCloud: an enlarged one would look blurred.
    static func sharpness(of asset: PHAsset) -> Double? {
        autoreleasepool {
            guard let image = preview(of: asset, side: CGFloat(2 * Sharpness.side)) else { return nil }
            let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            guard max(size.width, size.height) >= CGFloat(Sharpness.side) else { return nil }
            let share = CGFloat(Sharpness.side) / max(size.width, size.height)
            let width = max(1, Int((size.width * share).rounded()))
            let height = max(1, Int((size.height * share).rounded()))
            let rgba = pixels(of: image, width: width, height: height)
            var gray = [UInt8](repeating: 0, count: width * height)
            for index in gray.indices {
                let red = Int(rgba[4 * index]), green = Int(rgba[4 * index + 1]), blue = Int(rgba[4 * index + 2])
                gray[index] = UInt8((299 * red + 587 * green + 114 * blue + 500) / 1000)
            }
            return Sharpness.measure(gray: gray, width: width, height: height)
        }
    }

    /// Closer looks of a video at the given times, in seconds. Returns nil when the video is only in iCloud,
    /// because nothing is downloaded, or when a frame can't be read.
    static func frameDetails(of asset: PHAsset, at times: [Double]) async -> [PictureDetail]? {
        guard let images = await frames(of: asset, at: times) else { return nil }
        let details = images.compactMap { image in autoreleasepool { detail(of: UIImage(cgImage: image)) } }
        return details.count == times.count ? details : nil
    }

    /// The look of the frame in the middle of a video, or nil as for `frameDetails`.
    static func middleLook(of asset: PHAsset) async -> PictureLook? {
        guard asset.duration > 0 else { return nil }
        return await frameLooks(of: asset, at: [asset.duration / 2])?.first
    }

    /// Looks of a video at the given times, in seconds, or nil as for `frameDetails`.
    static func frameLooks(of asset: PHAsset, at times: [Double]) async -> [PictureLook]? {
        guard let images = await frames(of: asset, at: times) else { return nil }
        let looks = images.compactMap { image in
            autoreleasepool {
                look(of: UIImage(cgImage: image), aspect: Double(image.width) / Double(max(image.height, 1)))
            }
        }
        return looks.count == times.count ? looks : nil
    }

    /// Frames of the video on this iPhone, turned the way it plays and at most four times as large as the
    /// drawing. Each frame is the one shown at that time, not the nearest keyframe: a copy that was
    /// compressed again has its keyframes elsewhere.
    private static func frames(of asset: PHAsset, at times: [Double]) async -> [CGImage]? {
        guard let video = await localVideo(of: asset) else { return nil }
        let generator = AVAssetImageGenerator(asset: video)
        generator.appliesPreferredTrackTransform = true
        let side = CGFloat(4 * PictureDetail.sampleSide)
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var images: [CGImage] = []
        for time in times {
            guard !Task.isCancelled,
                  let (image, _) = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
            else { return nil }
            images.append(image)
        }
        return images
    }

    /// The video as it plays in Photos, with edits, if all of it is on this iPhone.
    private static func localVideo(of asset: PHAsset) async -> AVAsset? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                continuation.resume(returning: video)
            }
        }
    }

    /// The best version on this iPhone, up to `side` pixels long.
    private static func preview(of asset: PHAsset, side: CGFloat) -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        var result: UIImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            result = image
        }
        return result
    }

    /// The picture drawn at the given size, on white, as RGBA bytes from the top row down.
    private static func pixels(of image: UIImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return }
            context.interpolationQuality = .high
            // UIKit draws from the top left; Core Graphics counts rows from the bottom.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
            UIGraphicsPopContext()
        }
        return bytes
    }
}
