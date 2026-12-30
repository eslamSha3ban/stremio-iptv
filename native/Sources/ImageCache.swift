import Foundation
import ImageIO

/// Posters are downloaded once, kept on disk, and decoded at the size they are shown,
/// which keeps scrolling light.
enum ImageCache {
    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }

    private static let memory: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.totalCostLimit = 150_000_000
        return cache
    }()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 20_000_000, diskCapacity: 400_000_000)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    private static func key(_ url: String, _ size: Int) -> NSString { "\(size)|\(url)" as NSString }

    static func cached(_ url: String, _ size: Int) -> CGImage? { memory.object(forKey: key(url, size))?.image }

    static func load(_ url: String, _ size: Int) async -> CGImage? {
        if let image = cached(url, size) { return image }
        guard let link = URL(string: url), link.scheme?.hasPrefix("http") == true,
              let (data, response) = try? await session.data(from: link),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled,
              let image = await decode(data, size) else { return nil }
        memory.setObject(Box(image), forKey: key(url, size), cost: image.bytesPerRow * image.height)
        return image
    }

    private static func decode(_ data: Data, _ size: Int) async -> CGImage? {
        await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
    }
}
