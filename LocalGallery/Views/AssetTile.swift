import Photos
import SwiftUI

/// Identifies one item in one state: another item, or the same one after an edit, is a new version.
struct AssetVersion: Hashable {
    let id: String
    let changed: Date?
}

extension PHAsset {
    var version: AssetVersion { AssetVersion(id: localIdentifier, changed: modificationDate) }
}

/// One grid cell. It asks for a size-capped thumbnail and never lets PhotoKit download an
/// iCloud-only original; such items show an "in iCloud" mark instead.
struct AssetTile: View {
    private let asset: PHAsset
    private let imageManager: PHCachingImageManager
    private let isFavorite: Bool
    private let isSelected: Bool?
    private let showsLength: Bool
    /// Stored, so SwiftUI notices an edit: PhotoKit counts the item as equal to the one before it.
    private let wanted: Thumbnail

    @State private var image: UIImage?
    @State private var phase: Phase = .loading
    @State private var requestID: PHImageRequestID?
    /// What the latest request is for. A cancelled request may still deliver what it had.
    @State private var requested: Thumbnail?

    private enum Phase {
        case loading
        case ready
        case inCloudOnly
        case failed
    }

    private struct Thumbnail: Equatable {
        let version: AssetVersion
        let pixels: CGSize
    }

    static let thumbnailPixels = CGSize(width: 300, height: 300)

    /// `isSelected` is nil outside select mode. Thumbnails are capped at `pixels`, whatever the
    /// original's dimensions.
    init(
        asset: PHAsset,
        imageManager: PHCachingImageManager,
        isFavorite: Bool = false,
        isSelected: Bool? = nil,
        showsLength: Bool = true,
        pixels: CGSize = Self.thumbnailPixels
    ) {
        self.asset = asset
        self.imageManager = imageManager
        self.isFavorite = isFavorite
        self.isSelected = isSelected
        self.showsLength = showsLength
        wanted = Thumbnail(version: asset.version, pixels: pixels)
    }

    /// Large enough to look sharp in a grid with this many columns on the widest iPhone.
    static func pixels(columns: Int) -> CGSize {
        let side = max(thumbnailPixels.width, (1320 / CGFloat(max(columns, 1))).rounded(.up))
        return CGSize(width: side, height: side)
    }

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if phase == .inCloudOnly {
                    Image(systemName: "icloud")
                        .foregroundStyle(.secondary)
                } else if phase == .failed {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(5)
                }
            }
            .overlay {
                if isSelected == true {
                    Color.black.opacity(0.25)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.2))
                        .shadow(radius: 2)
                        .padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video, showsLength {
                    Text(Self.durationText(asset.duration))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .padding(4)
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .onAppear(perform: load)
            .onDisappear(perform: cancel)
            // Grids identify tiles by position, so after a delete the same tile has to show another
            // item. After an edit, or with fewer columns, it has to show a new picture of the same one.
            .onChange(of: wanted) { old, new in
                cancel()
                if old.version.id != new.version.id {
                    image = nil
                    phase = .loading
                }
                load()
            }
    }

    /// Generic on purpose: no filename, album or place ever reaches assistive technologies.
    private var accessibilityText: String {
        var text = asset.mediaType == .video
            ? "Video, \(Int(asset.duration.rounded())) seconds"
            : "Photo"
        if isSelected == true {
            text = "Selected " + text.lowercased()
        }
        if isFavorite {
            text += ", favorite"
        }
        if phase == .inCloudOnly {
            text += ", in iCloud, not on this iPhone"
        }
        return text
    }

    private func load() {
        if let requested, requested.version == wanted.version, requested.pixels.width >= wanted.pixels.width { return }
        requested = wanted
        if phase == .ready {
            // The picture on screen isn't the wanted one. If the tile leaves before that arrives, it
            // has to ask again.
            phase = .loading
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        requestID = imageManager.requestImage(
            for: asset,
            targetSize: wanted.pixels,
            contentMode: .aspectFill,
            options: options
        ) { result, info in
            guard requested == wanted else { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            if let result {
                // A rough first version never replaces a picture that is already there.
                if image == nil || !isDegraded {
                    image = result
                }
                if !isDegraded {
                    phase = .ready
                }
            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                phase = .inCloudOnly
            } else if info?[PHImageErrorKey] != nil {
                phase = .failed
            }
        }
    }

    private func cancel() {
        if let requestID {
            imageManager.cancelImageRequest(requestID)
        }
        requestID = nil
        if phase != .ready {
            // Not finished, so the tile asks again when it comes back.
            requested = nil
        }
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%ld:%02ld", total / 60, total % 60)
    }
}
