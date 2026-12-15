#if SITE_ICON_TESTS
import Foundation
import CoreGraphics
import ImageIO
import SwiftUI

/// No network traffic. All URLSession tasks use the in-process fixture.
private final class IconFixture: URLProtocol, @unchecked Sendable {
    static let access = NSLock()
    static var requests: [URLRequest] = []
    static func history() -> [URLRequest] { access.withLock { requests } }
    static let png = raster(size: 256)
    static let ico: Data = {
        // Two images in one ICO, smallest first.
        let small = raster(size: 16)
        let large = raster(size: 64)
        var bytes = Data([0, 0, 1, 0, 2, 0])
        for (size, image, offset) in [(16, small, 38), (64, large, 38 + small.count)] {
            bytes += Data([UInt8(size), UInt8(size), 0, 0, 1, 0, 32, 0])
            for value in [image.count, offset] {
                withUnsafeBytes(of: UInt32(value).littleEndian) { bytes.append(contentsOf: $0) }
            }
        }
        return bytes + small + large
    }()

    static func raster(size: Int) -> Data {
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.22, green: 0.45, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.access.withLock { Self.requests.append(request) }
        let url = request.url!
        var resultURL = url
        var code = 200
        var data = Self.ico
        switch url.host! {
        case "auth.example.org", "legacy.example.org": break
        case "second.example.org":
            if url.path == "/favicon.ico" { code = 404; data = Data() }
            else { data = Self.png }
        case "png.example.org":
            data = url.path == "/favicon.png" ? Self.png : Data("<html>Sign in</html>".utf8)
        case "declared.example.org":
            if url.path == "/" {
                data = Data(#"<head><link rel="icon" href="/assets/favicon.png"></head>"#.utf8)
            } else if url.path == "/assets/favicon.png" { data = Self.png }
            else { code = 404; data = Data() }
        case "missing.example.org": data = Data("no icon".utf8)
        case "offline.example.org": client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case "oversize.example.org": data += Data(repeating: 0, count: SiteIcons.byteLimit)
        case "other.example.org": resultURL = URL(string: "https://elsewhere.example.org/favicon.ico")!
        case "auth-required.example.org": code = 401
        default: preconditionFailure("Unexpected host")
        }
        let response = HTTPURLResponse(url: resultURL, statusCode: code, httpVersion: nil, headerFields: [
            "Content-Type": url.path == "/" ? "text/html" : "image/x-icon", "Set-Cookie": "example=discard; Path=/"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main enum SiteIconTests {
    @MainActor private static func checkLegacyPreference(_ icons: SiteIcons) async {
        // Simulate an upgrade without reading or changing the user's Latch preferences.
        let defaults = UserDefaults(suiteName: "LatchIconTests." + UUID().uuidString)!
        defaults.setVolatileDomain(["showWebsiteIcons": false], forName: UserDefaults.argumentDomain)
        precondition(defaults.object(forKey: "showWebsiteIcons") as? Bool == false)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let tile = SiteMark(host: "legacy.example.org", size: 50, icons: icons)
            .defaultAppStorage(defaults)
        let view = NSHostingView(rootView: tile)
        let bounds = NSRect(x: 0, y: 0, width: 50, height: 50)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(40))
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: bounds)!
            view.cacheDisplay(in: bounds, to: image)
            // The fixture is a solid blue square inset into a white tile.
            if let center = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB),
               let edge = image.colorAt(x: image.pixelsWide / 16, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB),
               center.blueComponent > center.redComponent + 0.25,
               min(edge.redComponent, edge.greenComponent, edge.blueComponent) > 0.9 {
                precondition(IconFixture.history().filter { $0.url?.host == "legacy.example.org" }.count == 1)
                return
            }
        }
        preconditionFailure("A legacy off preference must not suppress the website icon")
    }

    static func main() async {
        func check(_ condition: Bool, _ description: String) {
            precondition(condition, description)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IconFixture.self]
        let icons = SiteIcons(configuration: config)
        check(config.urlCredentialStorage == nil && config.urlCache == nil && config.httpCookieStorage == nil,
              "No credentials, cookie storage or response cache")
        check(!config.httpShouldSetCookies, "No automatic cookies")
        for host in ["localhost", "machine", "127.0.0.1", "[::1]", "0x7f.1", "10.0.0.2", "host.test",
                     "host.local", "local.home.arpa", "service.onion", "a_b.example.org", "server.internal",
                     "auth.example.org:8443", "auth.example.org/path", "auth.example.org?query",
                     "me@auth.example.org", "auth.example.org#private", "auth.example.org.", ""] {
            check(await icons.icon(for: host) == nil, "Invalid or private host must stay a monogram")
        }
        check(IconFixture.history().isEmpty, "Private names must not trigger any network traffic")
        let origin = URL(string: "https://auth.example.org/favicon.ico")!
        for target in ["https://example.org/file.ico", "https://www.auth.example.org/image.png",
                       "http://auth.example.org/image", "https://auth.example.org:8443/icon.png",
                       "https://user@auth.example.org/favicon.ico", "file:///icons/icon.png"] {
            check(!IconPolicy.accepts(URL(string: target)!, from: origin), "Reject changed redirect origin")
        }
        check(IconPolicy.accepts(URL(string: "https://auth.example.org/assets/logo.png")!, from: origin),
              "Accept same-origin assets")
        let synthetic = """
            <head><!-- <link rel="icon" href="/hidden.png"> -->
            <SCRIPT><link rel="icon" href="/script.png"></SCRIPT>
            <link rel=icon href="https://elsewhere.example.org/bad.png">
            <link rel='icon' href='https://user@auth.example.org/bad.png'>
            <link rel='icon' href='http://auth.example.org/bad.png'>
            <link rel='icon' href='data:image/png,bad.png'><link rel=icon href='javascript:bad.png'>
            <link rel='icon' href='//127.0.0.1/bad.png'><link rel='stylesheet' href='/not.png'>
            <link rel='icon' href='/danger.svg'><link rel='icon' href='/'>
            <link href='/a.png' rel="apple-touch-icon"><link rel=icon href=/a.png>
            <LINK REL='shortcut icon' HREF='assets/b.ico'><link rel=icon href='/too-many.png'>
            </head>
            """
        let base = URL(string: "https://auth.example.org/")!
        check(SiteIcons.declaredIcons(Data(synthetic.utf8), origin: base).map(\.path) == ["/a.png", "/assets/b.ico"],
              "Use at most two distinct same-origin icon declarations")
        for prefix in ["</head>", "<body>", "<base href='https://elsewhere.example.org/'>",
                       String(repeating: " ", count: 65536)] {
            let text = prefix + "<link rel='icon' href='/ignore.png'>"
            check(SiteIcons.declaredIcons(Data(text.utf8), origin: base).isEmpty, "Limit discovery to document head")
        }
        check(SiteIcons.decode(IconFixture.png)?.width == 128, "Bound decoded dimensions")
        check(SiteIcons.decode(IconFixture.ico)?.width == 64, "Use best ICO representation")
        check(SiteIcons.decode(IconFixture.raster(size: 1)) == nil, "Reject tracking pixels")
        check(SiteIcons.decode(Data("<svg/>".utf8)) == nil, "Skip active formats")
        check(SiteIcons.decode(Data(repeating: 0, count: SiteIcons.byteLimit + 1)) == nil,
              "Bound downloaded images")

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 { group.addTask { await icons.icon(for: "auth.example.org")?.width == 64 } }
            for await result in group { check(result, "A visible login gets the ICO") }
        }
        check(await icons.icon(for: "auth.example.org") != nil, "Positive cache")
        check(IconFixture.history().count == 1, "Same origin fetched once")
        check(await icons.icon(for: "second.example.org")?.width == 128, "Touch icon fallback")
        check(await icons.icon(for: "png.example.org")?.width == 128, "PNG fallback after HTML")
        check(await icons.icon(for: "declared.example.org")?.width == 128, "Discover the Latch-style favicon path")
        check(await icons.icon(for: "missing.example.org") == nil, "No image on server")
        check(await icons.icon(for: "missing.example.org") == nil, "Negative cache")
        for prefix in ["oversize", "offline", "other", "auth-required"] {
            check(await icons.icon(for: prefix + ".example.org") == nil, "Unavailable image falls back")
        }
        await checkLegacyPreference(icons)
        let requests = IconFixture.history()
        check(requests.filter { $0.url?.host == "missing.example.org" }.count == 4, "No repeated misses")
        check(requests.filter { $0.url?.host == "auth-required.example.org" }.count == 1, "Do not retry authorization")
        check(requests.allSatisfy { request in
            guard let url = request.url else { return false }
            return url.scheme == "https" && url.host?.hasSuffix(".example.org") == true &&
                ["/favicon.ico", "/apple-touch-icon.png", "/favicon.png", "/", "/assets/favicon.png"].contains(url.path) &&
                url.query == nil && url.user == nil && url.password == nil && request.httpMethod == "GET" &&
                request.httpBody == nil && ["Authorization", "Cookie", "Referer"].allSatisfy {
                    request.value(forHTTPHeaderField: $0) == nil
                }
        }, "Only direct icon requests without credentials")
        print("Website icon display after upgrade, fallbacks, privacy, size limits, caching and coalescing checks passed.")
    }
}
#endif
