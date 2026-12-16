import GalleryCore
import Photos
import UIKit

/// Works out what a photo looks like from a small version that is already on this iPhone. It shows
/// the photo as edited, and works for most originals that are only in iCloud too.
enum PictureSampler {
    /// Blocks while iOS prepares the small version, so it is never called on the main thread.
    static func look(of asset: PHAsset) -> PictureLook? {
        autoreleasepool {
            guard let image = thumbnail(of: asset, quality: .highQualityFormat)
                ?? thumbnail(of: asset, quality: .fastFormat)
            else { return nil }
            let size = asset.pixelHeight > 0
                ? CGSize(width: asset.pixelWidth, height: asset.pixelHeight)
                : image.size
            return PictureLook(
                rgba: pixels(of: image),
                aspect: size.width / size.height,
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot)
            )
        }
    }

    private static func thumbnail(of asset: PHAsset, quality: PHImageRequestOptionsDeliveryMode) -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = quality
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        var result: UIImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 160, height: 160),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            result = image
        }
        return result
    }

    /// Squeezes the picture into the sample size, on white, as RGBA bytes from the top row down.
    private static func pixels(of image: UIImage) -> [UInt8] {
        let width = PictureLook.sampleWidth
        let height = PictureLook.sampleHeight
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
