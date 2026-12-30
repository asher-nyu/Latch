#if APPLE_IMPORT_TESTS
import Foundation

/// Synthetic data only. Build with Shared/Site.swift and App/AppleImport.swift.
@main
enum AppleImportTests {
    static func main() throws {
        let expected = [
            "https://LOGIN.example:443/signin?x=%2F#step": "https://login.example",
            "https://tenant.okta.example:8443/login": "https://tenant.okta.example:8443",
            "https://bücher.example/path": "https://xn--bcher-kva.example",
            "https://XN--BCHER-KVA.EXAMPLE": "https://xn--bcher-kva.example",
            "https://127.0.0.1:9443": "https://127.0.0.1:9443",
            "https://[0:0:0:0:0:0:0:1]:443/": "https://[::1]",
            "https://[2001:0DB8::1]:8443": "https://[2001:db8::1]:8443",
            "https://[::ffff:192.0.2.1]": "https://[::ffff:c000:201]",
            "https://login.example/path@other.example": "https://login.example"
        ]
        for (address, origin) in expected {
            precondition(Site.origin(address) == origin, "Unexpected origin for synthetic example \(address)")
            precondition(Site.origin(origin) == origin)
        }
        precondition(Site.address(" EXAMPLE.test/login ") == "https://example.test")
        precondition(Site.label("https://auth.example:8443") == "auth.example:8443")
        let invalid = [
            "example.test", "http://example.test", "https:///login", "https://",
            "https://a.test@b.test", "https://user:pass@host.test", "https://@b.test",
            "https://foo.test%2Flogin", "https://foo%40bar.test", "https://%65xample.test",
            "https://foo.test:", "https://a.test:0", "https://a.test:65536", "https://a.test:-1",
            "https://a.test:123456789012345678901234", "https://[::1]:",
            "https://a.test\\bar", "https://a.test\n", "https://a b.test", "https://a..test",
            "https://.test", "https://a.test.", "https://*.test", "https://a;test",
            "https://a,example.test", "https://a!host.test", "https://xn--.test",
            "https://0x7f000001", "https://127.01.0.1", "https://127.1", "https://[fe80::1%25en0]"
        ]
        for address in invalid {
            precondition(Site.origin(address) == nil, "Ambiguous synthetic origin accepted: \(address)")
            precondition(Site.wwwCounterpart(address) == nil)
            precondition(Site.rootDomain(address) == nil)
        }
        checkRegistrableDomains()
        // Keep the origins distinct for storage even when Safari can use the counterpart.
        for host in ["example.com", "example.co.uk", "xn--bcher-kva.de", "example.xn--p1ai", "city.kawasaki.jp"] {
            let bare = "https://" + host
            let www = "https://www." + host
            precondition(Site.wwwCounterpart(bare) == www)
            precondition(Site.wwwCounterpart(www) == bare)
            precondition(Site.origin(bare) != Site.origin(www))
        }
        for address in [
            "https://localhost", "https://www.localhost", "https://www.www.example.com",
            "https://127.0.0.1", "https://[::1]", "https://internal_host.com",
            "https://example.com:8443", "https://www.example.com:8443",
            "https://Example.com", "https://example.com/path", "https://example.com:443",
            "https://example.test", "https://www.example.test", "https://login.example.com",
            "https://www.login.example.com", "https://co.uk", "https://www.co.uk",
            "https://github.io", "https://www.github.io", "https://pages.dev", "https://vercel.app",
            "https://tenant.kawasaki.jp", "https://xn--55qx5d.cn"
        ] {
            precondition(Site.wwwCounterpart(address) == nil, "Unexpected www suggestion: \(address)")
        }
        let header = "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\r\n"
        let csv = header
            + "\"An, example\",https://EXAMPLE.test:443/login,alex,\"  λ,\"\"word\"\"\r\nnext  \",\"a\nmultiline note\",ignored\r\n"
            + "\r\nSecond,https://example.test,other,\u{301}demo,,\r\n"
            + "Skip,http://example.test,other,cleartext,,\r\n"
            + "Skip,https://bad.test,user,,,\r\n"
            + "Skip,https://blocked.test,,value,,\r\n"
            + "Third,https://okta.example:8443,staff,demo,,"
        let result = try AppleImport.parse(data: Data(csv.utf8))
        precondition(result.entries.count == 3 && result.skipped == 3)
        precondition(result.entries[0].origin == "https://example.test")
        precondition(result.entries[0].password.utf8.elementsEqual("  λ,\"word\"\r\nnext  ".utf8))
        precondition(result.entries[1].password.utf8.elementsEqual("\u{301}demo".utf8))
        precondition(result.entries[2].origin == "https://okta.example:8443")
        let duplicates = """
        Username,Password,URL
        a,one,https://a.test/
        a,one,https://a.test
        b,two,https://b.test
        b,three,https://b.test
        """
        let deduped = try AppleImport.parse(data: Data(duplicates.utf8))
        precondition(deduped.entries.count == 1 && deduped.skipped == 3)
        precondition(deduped.entries[0].username == "a")
        let distinct = "Username,Password,URL\na,one,https://example.com\na,two,https://www.example.com"
        let pair = try AppleImport.parse(data: Data(distinct.utf8))
        precondition(pair.entries.map(\.origin) == ["https://example.com", "https://www.example.com"] && pair.skipped == 0)
        let alternate = "Password,User Name,Website\nfixture,alex,https://example.test/login"
        let reordered = try AppleImport.parse(data: Data(alternate.utf8))
        precondition(reordered.entries.count == 1 && reordered.skipped == 0)
        precondition(reordered.entries[0].origin == "https://example.test")
        precondition(reordered.entries[0].username == "alex" && reordered.entries[0].password == "fixture")
        for malformed in [
            Data([0xff]), Data(), Data("URL,Username,Password,Password".utf8),
            Data("URL,Website,Username,Password".utf8), Data((alternate + "\0").utf8),
            Data("Username,URL".utf8), Data((header + "abc,def,ghi,\"unfinished").utf8),
            Data((header + "a,b,c,\"bad\"extra,,").utf8)
        ] {
            do {
                _ = try AppleImport.parse(data: malformed)
                preconditionFailure("Malformed export was accepted.")
            } catch is AppleImport.ImportError {}
        }
        print("Origin and CSV import checks passed.")
    }

    private static func checkRegistrableDomains() {
        for (root, account) in [
            ("shutterstock.com", "accounts.shutterstock.com"),
            ("example.co.uk", "uk.login.example.co.uk"),
            ("one.github.io", "auth.one.github.io"),
            ("one.pages.dev", "accounts.one.pages.dev"),
            ("city.kawasaki.jp", "auth.city.kawasaki.jp"),
            ("one.tenant.kawasaki.jp", "auth.one.tenant.kawasaki.jp"),
            ("xn--bcher-kva.de", "login.xn--bcher-kva.de")
        ] {
            let login = "https://" + account
            precondition(Site.rootDomain(login) == root)
            for parent in ["https://" + root, "https://www." + root] {
                precondition(Site.rootDomain(parent) == root)
                precondition(Site.canEmbedLogin(parent: parent, account: login))
                precondition(!Site.canEmbedLogin(parent: parent, account: parent))
            }
        }
        for invalid in [
            "http://example.com", "https://EXAMPLE.com", "https://example.com/",
            "https://example.com?q", "https://example.com#step", "https://example.com:443",
            "https://example.com:8443", "https://invalid_host.example.com",
            "https://127.0.0.1", "https://[::1]", "https://localhost", "https://example.test",
            "https://com", "https://co.uk", "https://pages.dev", "https://github.io",
            "https://tenant.kawasaki.jp"
        ] {
            precondition(Site.rootDomain(invalid) == nil, "Unexpected domain for \(invalid)")
            precondition(!Site.canEmbedLogin(parent: invalid, account: "https://login.example.com"))
            precondition(!Site.canEmbedLogin(parent: "https://login.example.com", account: invalid))
        }
        for (parent, account) in [
            ("www.shutterstock.com", "accounts.shutterstock.com.example.com"),
            ("notshutterstock.com", "accounts.shutterstock.com"),
            ("one.co.uk", "accounts.two.co.uk"),
            ("one.github.io", "accounts.two.github.io"),
            ("one.pages.dev", "accounts.two.pages.dev"),
            ("one.tenant.kawasaki.jp", "two.tenant.kawasaki.jp"),
            ("example.test", "login.example.test"),
            ("example.com:8443", "login.example.com:8443")
        ] {
            precondition(!Site.canEmbedLogin(parent: "https://" + parent, account: "https://" + account))
        }
    }
}
#endif
