import CryptoKit
import Foundation
import Photos

/// Reads an item's files to recognise identical copies. Nothing is downloaded: an original that is
/// only in iCloud can't be read, and reading it throws.
enum ContentReader {
    struct Content: Sendable {
        let hash: String
        let byteCount: Int64
    }

    private struct NothingToRead: Error {}

    /// A hash of the first 64 KB of the original. Copies of one file share it, and a camera file's
    /// opening bytes rarely match another's, so most items need no further reading.
    static func opening(of asset: PHAsset) async throws -> String {
        let files = PHAssetResource.assetResources(for: asset)
        guard let original = files.first(where: { $0.type == .photo || $0.type == .video }) ?? files.first
        else { throw NothingToRead() }
        return try await digest(of: original, limit: 64 * 1024).hash
    }

    /// A hash of everything that makes up the item: the original, a Live Photo's motion, a RAW
    /// version, the edited versions and the edits themselves. An edited photo is therefore never
    /// identical to its original.
    ///
    /// No kind of file is left out, not even one this version of Gallery doesn't know. Reading too
    /// much can only call two copies different, while skipping a file could call two items identical
    /// that aren't.
    static func content(of asset: PHAsset) async throws -> Content {
        let files = PHAssetResource.assetResources(for: asset)
        guard !files.isEmpty else { throw NothingToRead() }
        var parts: [String] = []
        var byteCount: Int64 = 0
        for file in files {
            let content = try await digest(of: file)
            parts.append("\(file.type.rawValue) \(content.byteCount) \(content.hash)")
            byteCount += content.byteCount
        }
        let all = parts.sorted().joined(separator: "\n")
        return Content(hash: hex(SHA256.hash(data: Data(all.utf8))), byteCount: byteCount)
    }

    /// Streams a file through SHA-256, at most `limit` bytes of it.
    private static func digest(of file: PHAssetResource, limit: Int64 = .max) async throws -> Content {
        let read = FileRead(limit: limit)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                read.start(file, continuation: continuation)
            }
        } onCancel: {
            read.cancel()
        }
    }

    fileprivate static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// One pass over a file. PhotoKit delivers the data on a queue of its own, and a request that was
/// cancelled may still report back, so the first outcome counts and everything later is ignored.
private final class FileRead: @unchecked Sendable {
    private let limit: Int64
    private let lock = NSLock()
    private var hasher = SHA256()
    private var byteCount: Int64 = 0
    private var request: PHAssetResourceDataRequestID?
    private var continuation: CheckedContinuation<ContentReader.Content, Error>?
    private var isOver = false

    init(limit: Int64) {
        self.limit = limit
    }

    func start(_ file: PHAssetResource, continuation: CheckedContinuation<ContentReader.Content, Error>) {
        let isCancelled = lock.withLock {
            if !isOver {
                self.continuation = continuation
            }
            return isOver
        }
        if isCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let request = PHAssetResourceManager.default().requestData(
            for: file,
            options: options,
            dataReceivedHandler: { [self] data in receive(data) },
            completionHandler: { [self] error in end(error) }
        )
        let hasEnded = lock.withLock {
            self.request = request
            return isOver
        }
        if hasEnded {
            PHAssetResourceManager.default().cancelDataRequest(request)
        }
    }

    func cancel() {
        end(CancellationError())
    }

    private func receive(_ data: Data) {
        let isFull = lock.withLock {
            guard !isOver else { return false }
            let part = data.prefix(Int(min(Int64(data.count), limit - byteCount)))
            hasher.update(data: part)
            byteCount += Int64(part.count)
            return byteCount >= limit
        }
        if isFull {
            end(nil)
        }
    }

    private func end(_ error: Error?) {
        let outcome: (CheckedContinuation<ContentReader.Content, Error>?, PHAssetResourceDataRequestID?, ContentReader.Content)?
            = lock.withLock {
                guard !isOver else { return nil }
                isOver = true
                let waiting = continuation
                continuation = nil
                let content = ContentReader.Content(hash: ContentReader.hex(hasher.finalize()), byteCount: byteCount)
                return (waiting, request, content)
            }
        guard let (waiting, request, content) = outcome else { return }
        if let request {
            // From another queue, because this may run inside the request's own handler.
            DispatchQueue.global(qos: .utility).async {
                PHAssetResourceManager.default().cancelDataRequest(request)
            }
        }
        if let error {
            waiting?.resume(throwing: error)
        } else {
            waiting?.resume(returning: content)
        }
    }
}
