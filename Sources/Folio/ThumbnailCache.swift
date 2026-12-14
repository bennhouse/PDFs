import AppKit
import Foundation
@preconcurrency import PDFKit

/// Off-main-thread, memory-cached PDF thumbnail generator (Reeder §10: downscaled off the main thread
/// and kept in memory so scrolling and selection changes are instantaneous).
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    enum Bucket: String, Sendable {
        case sidebar // 96 x 128
        case grid    // 320 x 426

        var pixelSize: NSSize {
            switch self {
            case .sidebar: return NSSize(width: 96, height: 128)
            case .grid: return NSSize(width: 320, height: 426)
            }
        }
    }

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        return c
    }()

    private let renderQueue = DispatchQueue(label: "local.folio.thumbnail-render", qos: .userInitiated, attributes: .concurrent)
    private let renderLimiter = DispatchSemaphore(value: 3)

    private func keyString(docID: ObjectIdentifier, revision: Int, pageIndex: Int, bucket: Bucket) -> String {
        "\(docID.hashValue)-\(revision)-\(pageIndex)-\(bucket.rawValue)"
    }

    /// Synchronous instant lookup; returns nil if not yet rendered.
    @MainActor
    func cached(document: PDFDocument, revision: Int, pageIndex: Int, bucket: Bucket) -> NSImage? {
        let key = keyString(docID: ObjectIdentifier(document), revision: revision, pageIndex: pageIndex, bucket: bucket)
        return cache.object(forKey: key as NSString)
    }

    /// Renders off the main thread and caches the result, returning on MainActor with zero Sendable warnings.
    @MainActor
    func thumbnail(document: PDFDocument, revision: Int, pageIndex: Int, bucket: Bucket) async -> NSImage? {
        let key = keyString(docID: ObjectIdentifier(document), revision: revision, pageIndex: pageIndex, bucket: bucket)
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }

        guard let page = document.page(at: pageIndex) else { return nil }
        let targetSize = bucket.pixelSize
        nonisolated(unsafe) let capturedPage = page

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            renderQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.renderLimiter.wait()
                defer { self.renderLimiter.signal() }

                let nsKey = key as NSString
                if self.cache.object(forKey: nsKey) == nil {
                    let img = autoreleasepool {
                        capturedPage.thumbnail(of: targetSize, for: .cropBox)
                    }
                    self.cache.setObject(img, forKey: nsKey)
                }
                continuation.resume()
            }
        }

        return cache.object(forKey: key as NSString)
    }

    func clear() {
        cache.removeAllObjects()
    }
}
