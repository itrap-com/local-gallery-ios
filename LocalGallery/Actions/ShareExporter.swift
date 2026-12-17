import AVFoundation
import Foundation
import GalleryCore
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Files prepared for the share sheet. They live in a private temporary folder that is removed
/// when sharing ends.
struct ShareBatch: Identifiable {
    let id = UUID()
    let folder: URL
    let files: [URL]
    /// Items that could not be prepared: originals that are only in iCloud, or files that may still
    /// have a location in them.
    let skipped: Int

    func discard() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Copies originals out of the photo library for sharing.
///
/// Files get random names, never the original filename. Nothing is downloaded from iCloud. With
/// `removeLocation`, photos and videos are copied without the place they were taken and never
/// compressed again. A copy in which iOS still finds a place isn't shared.
enum ShareExporter {
    private static let folderPrefix = "share-"

    static func export(_ assets: [PHAsset], removeLocation: Bool) async -> ShareBatch? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        var files: [URL] = []
        var skipped = 0
        for asset in assets {
            if Task.isCancelled { break }
            if let file = await exportOne(asset, into: folder, removeLocation: removeLocation) {
                files.append(file)
            } else {
                skipped += 1
            }
        }
        guard !files.isEmpty else {
            try? FileManager.default.removeItem(at: folder)
            return ShareBatch(folder: folder, files: [], skipped: skipped)
        }
        return ShareBatch(folder: folder, files: files, skipped: skipped)
    }

    /// Removes share folders left behind if Gallery quit while sharing.
    static func removeLeftovers() {
        let temp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            try? FileManager.default.removeItem(at: temp.appendingPathComponent(name, isDirectory: true))
        }
    }

    private static func exportOne(_ asset: PHAsset, into folder: URL, removeLocation: Bool) async -> URL? {
        let resources = PHAssetResource.assetResources(for: asset)
        let preferred: [PHAssetResourceType] = asset.mediaType == .video
            ? [.fullSizeVideo, .video]
            : [.fullSizePhoto, .photo]
        guard let resource = preferred.lazy.compactMap({ type in resources.first { $0.type == type } }).first
        else { return nil }

        let type = UTType(resource.uniformTypeIdentifier)
        let ext = type?.preferredFilenameExtension ?? (asset.mediaType == .video ? "mov" : "jpg")
        let original = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        do {
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: original, options: options)
        } catch {
            return nil
        }
        guard removeLocation else { return original }

        let cleaned = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
        let ok = asset.mediaType == .video
            ? await copyVideoWithoutLocation(from: original, to: cleaned, ext: ext)
            : copyImageWithoutLocation(from: original, to: cleaned, type: type)
        try? FileManager.default.removeItem(at: original)
        if !ok { try? FileManager.default.removeItem(at: cleaned) }
        return ok ? cleaned : nil
    }

    // MARK: Photos

    /// Copies a photo without the place it was taken. The picture itself isn't touched. Returns false
    /// if ImageIO still finds a place in the result, or if the picture would be turned.
    ///
    /// ImageIO has an option for this, `kCGImageMetadataShouldExcludeGPS`, but it takes the capture
    /// date out of a JPEG as well, and it's reported to leave the location in HEIC files. So Gallery
    /// erases the place itself, and ImageIO only checks the result.
    static func copyImageWithoutLocation(from source: URL, to destination: URL, type: UTType?) -> Bool {
        let hint = type.map { [kCGImageSourceTypeIdentifierHint: $0.identifier] as CFDictionary }
        guard var photo = try? Data(contentsOf: source), PhotoLocation.erase(from: &photo),
              let original = CGImageSourceCreateWithURL(source as CFURL, hint),
              let cleaned = CGImageSourceCreateWithData(photo as CFData, hint),
              hasNoPlace(cleaned), orientation(cleaned) == orientation(original)
        else { return false }
        return (try? photo.write(to: destination)) != nil
    }

    private static func hasNoPlace(_ image: CGImageSource) -> Bool {
        let pictures = 0..<CGImageSourceGetCount(image)
        return !pictures.isEmpty && pictures.allSatisfy { index in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(image, index, nil) as? [CFString: Any],
                  properties[kCGImagePropertyGPSDictionary] == nil
            else { return false }
            guard let metadata = CGImageSourceCopyMetadataAtIndex(image, index, nil) else { return true }
            var hasPlace = false
            let options = [kCGImageMetadataEnumerateRecursively: true] as CFDictionary
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, options) { _, tag in
                hasPlace = PhotoLocation.isPlace(CGImageMetadataTagCopyName(tag) as String? ?? "")
                return !hasPlace
            }
            return !hasPlace
        }
    }

    /// Which way up the picture is. An editor can write this next to the place, and then it's erased too.
    private static func orientation(_ image: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyOrientation] as? Int ?? 1
    }

    // MARK: Videos

    /// Re-wraps the video without re-encoding, dropping location and other identifying metadata.
    /// Returns false when a location is still in the copy.
    static func copyVideoWithoutLocation(from source: URL, to destination: URL, ext: String) async -> Bool {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { return false }
        session.metadataItemFilter = .forSharing()
        let fileType: AVFileType = ext.lowercased() == "mp4" ? .mp4 : .mov
        do {
            try await session.export(to: destination, as: fileType)
            let copied = try await AVURLAsset(url: destination).load(.metadata)
            return !copied.contains { $0.commonKey == .commonKeyLocation }
        } catch {
            return false
        }
    }
}
