import FeedbackNetwork
import Foundation
import ImageIO
import UIKit

// My feedback's thumbnails: the person's own screenshot, small, beside each card, when the
// server sends a link (`thumbnailUrl`, `https` on the API's own host only; redirects aren't followed). Loaded and decoded off the main thread with an
// ephemeral session (no cookies, no cache, nothing on disk), at most `maxBytes` read, downsampled to
// the card's size, kept in a bounded memory cache. Any failure is dropped: the card shows no image.

/// Loads one thumbnail's bytes. The live one is an ephemeral `URLSession`; tests give a fake.
protocol ThumbnailFetching: Sendable {
    func data(for url: URL) async -> Data?
}

/// The thumbnails of the open My feedback list. Main thread.
@MainActor
final class MyFeedbackThumbnails: ObservableObject {
    static let shared = MyFeedbackThumbnails()

    /// The most thumbnails kept in memory, and their decoded bytes (about 50 at 96×144 @3x).
    static let maxCount = 60
    static let maxCostBytes = 8 * 1024 * 1024
    /// The longest side decoded, in pixels (the card's 72 pt at 3x).
    nonisolated static let maxPixelSize = 216
    /// The most loads at a time; the rest wait in a queue (at most `maxCount`, oldest dropped)
    /// and start as loads finish.
    static let maxInFlight = 4

    /// Bumped when an image lands, so the cards showing it redraw.
    @Published private(set) var version = 0

    private let cache = NSCache<NSURL, UIImage>()
    private var inFlight: Set<URL> = []
    /// Links waiting for a free load, oldest first (at most `maxCount`).
    private var waiting: [URL] = []
    /// Links that failed this process: not asked again (at most `maxCount` kept).
    private var failed: Set<URL> = []
    /// Bumped by `clear()`: a load started before it lands nowhere.
    private var generation = 0
    /// The fetcher; tests give a fake.
    var fetcher: ThumbnailFetching
    /// This cache's longest decoded side and largest image read (the pin thread's images use
    /// their own, larger, limits).
    let pixelLimit: Int
    let byteLimit: Int

    init(fetcher: ThumbnailFetching = URLSessionThumbnailFetcher(), pixelLimit: Int = MyFeedbackThumbnails.maxPixelSize,
         byteLimit: Int = URLSessionThumbnailFetcher.maxBytes) {
        self.fetcher = fetcher
        self.pixelLimit = pixelLimit
        self.byteLimit = byteLimit
        cache.countLimit = Self.maxCount
        cache.totalCostLimit = Self.maxCostBytes
    }

    /// The image for `url`, if it's in already.
    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// How many links wait for a free load (tests).
    var waitingCount: Int { waiting.count }

    /// Starts loading `url` unless it's in, loading or failed before; when `maxInFlight` loads
    /// run, it waits for one to finish.
    func load(_ url: URL) {
        guard image(for: url) == nil, !inFlight.contains(url), !failed.contains(url) else { return }
        guard inFlight.count < Self.maxInFlight else {
            guard !waiting.contains(url) else { return }
            if waiting.count >= Self.maxCount { waiting.removeFirst() }
            waiting.append(url)
            return
        }
        start(url)
    }

    /// A just-sent pin's image (`InstantPins.localImageURL`), already drawn: kept as any loaded one.
    func put(_ image: UIImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL, cost: max(1, PintivNumber.int(image.size.width * image.size.height * 4)))
        version &+= 1
    }

    private func start(_ url: URL) {
        inFlight.insert(url)
        let fetcher = fetcher
        let maxPixelSize = pixelLimit, maxBytes = byteLimit
        let started = generation
        Task { [weak self] in
            let image: UIImage? = await Task.detached(priority: .utility) {
                guard let data = await fetcher.data(for: url) else { return nil }
                return Self.decode(data, maxPixelSize: maxPixelSize, maxBytes: maxBytes)
            }.value
            self?.finish(url, image, generation: started)
        }
    }

    private func finish(_ url: URL, _ loaded: UIImage?, generation started: Int) {
        // Cleared since (reset, another project or host): the old image goes nowhere.
        guard started == generation else { return }
        inFlight.remove(url)
        if let image = loaded {
            let cost = PintivNumber.int(image.size.width * image.scale * image.size.height * image.scale * 4)
            cache.setObject(image, forKey: url as NSURL, cost: max(1, cost))
            version &+= 1
        } else {
            if failed.count >= Self.maxCount { failed.removeAll() }
            failed.insert(url)
            PintivUILog.debug("my feedback: a thumbnail didn't load")
        }
        while inFlight.count < Self.maxInFlight, !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard image(for: next) == nil, !inFlight.contains(next), !failed.contains(next) else { continue }
            start(next)
        }
    }

    /// `Pintiv.reset()` and a project or host switch: everything goes, and loads still running
    /// land nowhere.
    func clear() {
        generation &+= 1
        cache.removeAllObjects()
        failed.removeAll()
        inFlight.removeAll()
        waiting.removeAll()
    }

    /// A JPEG or PNG downsampled so its longest side is at most `maxPixelSize`; nil for anything
    /// that isn't an image. Safe off the main thread; memory only.
    nonisolated static func decode(_ data: Data, maxPixelSize: Int,
                                   maxBytes: Int = URLSessionThumbnailFetcher.maxBytes) -> UIImage? {
        guard !data.isEmpty, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// The live fetcher: an ephemeral session (no cookies, no URL cache, so nothing on disk), `https`
/// only, a short timeout and at most `maxBytes` read.
struct URLSessionThumbnailFetcher: ThumbnailFetching {
    /// The largest thumbnail read (the server's are JPEGs of at most 320 pixels).
    static let maxBytes = 512 * 1024
    /// The most this fetcher reads (`maxBytes` unless set).
    var byteLimit = URLSessionThumbnailFetcher.maxBytes

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration, delegate: redirectRefuser, delegateQueue: nil)
    }()

    /// Refuses every redirect, so a link can't lead to plain `http` or another host.
    static let redirectRefuser = ThumbnailRedirectRefuser()

    /// The session's delegate (tests).
    static var sessionDelegate: URLSessionDelegate? { session.delegate }

    func data(for url: URL) async -> Data? {
        #if DEBUG
        if let stub = DebugThumbnails.data(for: url) { return stub }
        #endif
        // https only; plain http only to this device (a local API in development).
        let local = ["127.0.0.1", "localhost", "::1"].contains(url.host?.lowercased() ?? "")
        guard url.scheme?.lowercased() == "https" || (url.scheme?.lowercased() == "http" && local) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await Self.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.expectedContentLength <= Int64(byteLimit) else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            data.reserveCapacity(min(byteLimit, max(0, Int(http.expectedContentLength))))
            for try await byte in bytes {
                data.append(byte)
                if data.count > byteLimit {
                    bytes.task.cancel()
                    return nil
                }
            }
            return data
        } catch {
            return nil
        }
    }
}

/// A thumbnail answer that redirects is used as is (a 3xx, so dropped): the redirect isn't
/// followed.
final class ThumbnailRedirectRefuser: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

#if DEBUG
/// The debug stub's thumbnails: links on `thumbnails.stub.pintiv.invalid` (a name that never
/// resolves) are drawn in memory, so screenshots of My feedback show a thumbnail with nothing
/// leaving
/// the device. Only while the stub network is on.
enum DebugThumbnails {
    static let host = "thumbnails.stub.pintiv.invalid"
    private static let state = DebugFlag()

    /// Set by `Pintiv.useStubNetwork` (any thread).
    static var isOn: Bool {
        get { state.value }
        set {
            state.value = newValue
            MyFeedbackItem.debugThumbnailHost = newValue ? host : nil
        }
    }

    /// Drawn off the main thread (the fetcher's task), in memory.
    static func data(for url: URL) -> Data? {
        guard isOn, url.host == host else { return nil }
        let seed = url.lastPathComponent.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 3 }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 120, height: 180)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.96, green: 0.97, blue: 0.96, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let card = [UIColor(red: 0.85, green: 0.91, blue: 0.88, alpha: 1),
                        UIColor(red: 0.88, green: 0.90, blue: 0.96, alpha: 1),
                        UIColor(red: 0.93, green: 0.90, blue: 0.85, alpha: 1)][seed]
            card.setFill()
            UIBezierPath(roundedRect: CGRect(x: 8, y: 30, width: 104, height: 54), cornerRadius: 8).fill()
            UIColor(white: 0.1, alpha: 0.8).setFill()
            context.fill(CGRect(x: 8, y: 12, width: 60, height: 8))
            UIColor(white: 0.88, alpha: 1).setFill()
            for row in 0..<3 {
                UIBezierPath(roundedRect: CGRect(x: 8, y: 94 + CGFloat(row) * 26, width: 104, height: 20),
                             cornerRadius: 6).fill()
            }
            UIColor(red: 0x25 / 255.0, green: 0x04 / 255.0, blue: 0xFD / 255.0, alpha: 1).setFill()
            UIBezierPath(ovalIn: CGRect(x: 80, y: 46, width: 18, height: 18)).fill()
        }
        return image.jpegData(compressionQuality: 0.8)
    }
}

private final class DebugFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}
#endif
