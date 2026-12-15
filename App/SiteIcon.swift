import SwiftUI
import Foundation
import ImageIO

struct SiteMark: View {
    let host: String
    let size: CGFloat
    var icons: SiteIcons = .shared
    @State private var loaded: (host: String, image: CGImage)?

    private var color: Color {
        let palette: [Color] = [.indigo, .blue, .teal, .purple, .orange, .pink]
        return palette[host.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }]
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Group {
            if let loaded, loaded.host == host {
                Image(decorative: loaded.image, scale: 1)
                    .resizable().interpolation(.high).scaledToFit().padding(size * 0.11)
                    .frame(width: size, height: size)
                    .background(.white, in: tile)
                    .overlay { tile.strokeBorder(.black.opacity(0.09)) }
            } else {
                Text(String(host.hasPrefix("www.") ? host.dropFirst(4).prefix(1) : host.prefix(1)).uppercased())
                    .font(.system(size: size * 0.51, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(color.gradient, in: tile)
            }
        }
        .accessibilityHidden(true)
        #if !LATCH_LIBRARY_TESTS
        .task(id: host) {
            // Skip rows that disappear immediately while scrolling or searching.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let image = await icons.icon(for: host)
            guard !Task.isCancelled else { return }
            loaded = image.map { (host, $0) }
        }
        #endif
    }
}

/// Sidebar and detail views share a short-lived, memory-only cache. The loader
/// receives a canonical hostname, never an account, a password or a page URL.
actor SiteIcons {
    static let shared = SiteIcons()
    static let byteLimit = 512 * 1024
    private let session: URLSession
    private struct Entry {
        let image: CGImage?
        let expires: Date
    }
    private var cache = [String: Entry]()
    private var pending = [String: Task<CGImage?, Never>]()
    private var active = 0
    private var waiting = [CheckedContinuation<Void, Never>]()

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 5
        configuration.allowsConstrainedNetworkAccess = false
        session = URLSession(configuration: configuration, delegate: IconPolicy(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func icon(for host: String) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = cache[host], hit.expires > Date() { return hit.image }
        if let task = pending[host] { return await task.value }
        guard let origin = Self.publicOrigin(for: host) else { return nil }

        let task = Task { await download(origin) }
        pending[host] = task
        let image = await task.value
        pending[host] = nil
        guard !task.isCancelled else { return nil }
        if cache.count >= 256, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
            cache[oldest.key] = nil
        }
        cache[host] = Entry(image: image, expires: Date().addingTimeInterval(image == nil ? 300 : 3600))
        return image
    }

    private static func publicOrigin(for host: String) -> URL? {
        // Require a canonical DNS name under a known public suffix. Never
        // substitute a parent or www address when actually making the request.
        guard !host.contains(":"), !host.contains("_"), host.utf8.count <= 253,
              Site.origin("https://" + host) == "https://" + host else { return nil }
        let labels = host.split(separator: ".")
        guard labels.count >= 2, labels.last != "arpa", labels.last != "onion", labels.last?.allSatisfy(\.isNumber) == false else { return nil }
        for i in 0..<(labels.count - 1) {
            let candidate = "https://" + labels[i...].joined(separator: ".")
            if Site.wwwCounterpart(candidate) != nil { return URL(string: "https://" + host) }
        }
        return nil
    }

    private func download(_ origin: URL) async -> CGImage? {
        if active >= 4 { await withCheckedContinuation { waiting.append($0) } }
        else { active += 1 }
        defer {
            if waiting.isEmpty { active -= 1 }
            else { waiting.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return nil }
        return await Self.fetch(origin, with: session)
    }

    private static func fetch(_ origin: URL, with session: URLSession) async -> CGImage? {
        let standard = ["favicon.ico", "apple-touch-icon.png", "favicon.png"].map { origin.appendingPathComponent($0) }
        do {
            for url in standard {
                if let image = decode(try await read(url, session: session)) { return image }
            }
            // A website may declare an icon under a custom path. Read a small
            // prefix as text, never load a web view or execute page content.
            let head = try await read(origin.appendingPathComponent(""), session: session, head: true)
            for url in declaredIcons(head, origin: origin) where !standard.contains(url) {
                if let image = decode(try await read(url, session: session)) { return image }
            }
        } catch { return nil }
        return nil
    }

    private static func read(_ url: URL, session: URLSession, head: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let (bytes, reply) = try await session.bytes(for: IconPolicy.request(url, head: head))
        defer { bytes.task.cancel() }
        guard let response = reply as? HTTPURLResponse, let effectiveURL = response.url,
              IconPolicy.accepts(effectiveURL, from: url),
              ![401, 403, 429].contains(response.statusCode) else { throw URLError(.badServerResponse) }
        guard response.statusCode == 200 else { return Data() }
        let limit = head ? 64 * 1024 : byteLimit
        if head {
            guard reply.mimeType == "text/html" else { return Data() }
        } else if reply.expectedContentLength > limit || reply.mimeType == "text/html" { return Data() }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if head && data.count == limit { break }
            if data.count > limit { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    static func declaredIcons(_ data: Data, origin: URL) -> [URL] {
        let html = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        let scanner = Scanner(string: html)
        scanner.charactersToBeSkipped = nil
        var icons = [URL]()
        while !scanner.isAtEnd {
            _ = scanner.scanUpToString("<")
            if scanner.scanString("<!--") != nil {
                _ = scanner.scanUpToString("-->")
                _ = scanner.scanString("-->")
                continue
            }
            guard let tag = scanner.scanUpToString(">"), scanner.scanString(">") != nil else { break }
            let name = tag.lowercased().prefix { !$0.isWhitespace }
            if name == "</head" || name == "<body" { break }
            if name == "<base" { return [] }
            if ["<script", "<style", "<template", "<noscript", "<title"].contains(name) {
                _ = scanner.scanUpToString("</" + name.dropFirst())
                continue
            }
            guard name == "<link", tag.utf8.count <= 2048 else { continue }
            var attributes = [String: String]()
            for match in tag.matches(of: #/\s([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+))/#) {
                let key = match.1.lowercased()
                if key == "rel" || key == "href" { attributes[key] = String(match.2 ?? match.3 ?? match.4 ?? "") }
            }
            guard let rel = attributes["rel"]?.lowercased().split(whereSeparator: \.isWhitespace),
                  rel.contains("icon") || rel.contains("apple-touch-icon") || rel.contains("apple-touch-icon-precomposed"),
                  let path = attributes["href"], !path.contains("\\"), !path.contains("%"),
                  let url = URL(string: path, relativeTo: origin)?.absoluteURL,
                  IconPolicy.accepts(url, from: origin), url.fragment == nil,
                  ["png", "ico", "jpg", "jpeg", "webp", "gif"].contains(url.pathExtension.lowercased()),
                  !icons.contains(url) else { continue }
            icons.append(url)
            if icons.count == 2 { break }
        }
        return icons
    }

    static func decode(_ data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= byteLimit,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              ["com.microsoft.ico", "public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"].contains(type),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        // ICO files often hold several sizes. Keep the best representation
        // without decoding an animation or allocating a full-size bitmap.
        let count = type == "com.microsoft.ico" ? min(64, CGImageSourceGetCount(source)) : 1
        var best: (index: Int, size: Int)?
        for index in 0..<count {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  min(width, height) >= 8, max(width, height) <= 2048,
                  max(width, height) <= 3 * min(width, height) else { continue }
            if min(width, height) > best?.size ?? 0 { best = (index, min(width, height)) }
        }
        guard let best else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, best.index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

final class IconPolicy: NSObject, URLSessionTaskDelegate {
    static func request(_ url: URL, head: Bool = false) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue(head ? "text/html" : "image/*", forHTTPHeaderField: "Accept")
        return request
    }

    static func accepts(_ url: URL, from source: URL) -> Bool {
        guard let origin = Site.origin(source.absoluteString) else { return false }
        return Site.origin(url.absoluteString) == origin
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url, let next = request.url,
              Self.accepts(next, from: original) else { return completionHandler(nil) }
        completionHandler(Self.request(next, head: task.originalRequest?.value(forHTTPHeaderField: "Accept") == "text/html"))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
