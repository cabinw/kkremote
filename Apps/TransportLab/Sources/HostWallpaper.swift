#if os(macOS)
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

final class HostWallpaperProvider {
    struct PreparedWallpaper: Equatable {
        let jpeg: Data
        let width: Int
        let height: Int
        let digest: String
    }

    private struct CacheEntry {
        let url: URL
        let modificationDate: Date?
        let wallpaper: PreparedWallpaper
    }

    private let lock = NSLock()
    private var cache: CacheEntry?

    @MainActor
    func currentDesktopImageURL() -> URL? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return NSWorkspace.shared.desktopImageURL(for: screen)
    }

    func loadWallpaper() async -> PreparedWallpaper? {
        let desktopURL = await currentDesktopImageURL()
        guard let desktopURL else { return nil }
        return await Task.detached(priority: .utility) { [weak self] in
            self?.prepareWallpaper(from: desktopURL)
        }.value
    }

    func prepareWallpaper(from rawURL: URL) -> PreparedWallpaper? {
        guard let resolvedURL = resolveImageFile(from: rawURL) else { return nil }
        let modDate = (try? resolvedURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate

        lock.lock()
        if let cached = cache, cached.url == resolvedURL, cached.modificationDate == modDate {
            let hit = cached.wallpaper
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let source = CGImageSourceCreateWithURL(resolvedURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }

        let qualities: [CGFloat] = [0.82, 0.70, 0.56, 0.42]
        for maxEdge in [1600, 1200] {
            guard let image = makeThumbnail(from: source, maxPixelSize: maxEdge) else { continue }
            for quality in qualities {
                if let jpeg = encodeJPEG(image, quality: quality),
                   jpeg.count <= WallpaperChunkAssembler.maximumBytes {
                    let prepared = PreparedWallpaper(
                        jpeg: jpeg,
                        width: image.width,
                        height: image.height,
                        digest: WallpaperChunkAssembler.sha256Hex(jpeg)
                    )
                    lock.lock()
                    cache = CacheEntry(url: resolvedURL, modificationDate: modDate, wallpaper: prepared)
                    lock.unlock()
                    return prepared
                }
            }
        }
        return nil
    }

    private func resolveImageFile(from url: URL) -> URL? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        if !isDirectory.boolValue {
            return url
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        for candidate in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let isRegular = (try? candidate.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            guard isRegular,
                  let source = CGImageSourceCreateWithURL(candidate as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else { continue }
            return candidate
        }
        return nil
    }

    private func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return buffer as Data
    }
}
#endif
