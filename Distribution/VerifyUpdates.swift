import CryptoKit
import Foundation

func check(_ valid: Bool, _ message: String) {
    if !valid {
        FileHandle.standardError.write(Data(("Update verification failed. " + message + "\n").utf8))
        exit(1)
    }
}

let args = CommandLine.arguments
check(args.count == 4 || args.count == 5, "Supply Latch.app, appcast.xml, a versioned DMG and optionally an earlier release's Info.plist.")
let app = URL(fileURLWithPath: args[1])
let feed = try Data(contentsOf: URL(fileURLWithPath: args[2]))
let dmg = URL(fileURLWithPath: args[3])
let data = try Data(contentsOf: dmg, options: .mappedIfSafe)
let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String:Any]
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: info["SUPublicEDKey"] as! String)!)
let address = "https://latch.asher-nyu.com/"
check(info["SUFeedURL"] as? String == address + "appcast.xml", "Unexpected feed URL.")
check(info["SURequireSignedFeed"] as? Bool == true && info["SUVerifyUpdateBeforeExtraction"] as? Bool == true, "Update signature checks must be enabled.")
let marker = Data("<!-- sparkle-signatures:".utf8)
guard let start = feed.range(of: marker)?.lowerBound else { check(false, "Missing feed signature."); exit(1) }
let lines = String(decoding: feed[start...], as: UTF8.self).split(separator: "\n")
check(lines.count == 4 && lines[3] == "-->" && lines[1].hasPrefix("edSignature: ") && lines[2] == "length: \(start)", "Malformed feed signature.")
let sig = Data(base64Encoded: String(lines[1].dropFirst("edSignature: ".count))) ?? Data()
check(key.isValidSignature(sig, for: feed[..<start]), "Bad feed signature.")
let xml = try XMLDocument(data: feed, options: .nodeLoadExternalEntitiesNever)
func read(_ path: String) throws -> String {
    let nodes = try xml.nodes(forXPath: path)
    check(nodes.count == 1, "Expected one match for \(path).")
    return nodes.first?.stringValue ?? ""
}
let root = "/rss/channel/"
let item = root + "item[1]/"
check(try read(root + "sparkle:bundleIdentifier") == "com.asherbloom.Latch", "Wrong application.")
for (field, plistKey) in [("version","CFBundleVersion"),("shortVersionString","CFBundleShortVersionString"),("minimumSystemVersion","LSMinimumSystemVersion")] {
    check(try read(item + "sparkle:" + field) == (info[plistKey] as? String), "Wrong \(field).")
}
check(try read(item + "enclosure/@url") == address + "downloads/" + dmg.lastPathComponent, "Unexpected download URL.")
check(try read(item + "enclosure/@length") == String(data.count), "Wrong download size.")
let enclosure = try read(item + "enclosure/@sparkle:edSignature")
check(key.isValidSignature(Data(base64Encoded: enclosure) ?? Data(), for: data), "Bad DMG signature.")
print("Verified the feed and the DMG with the public key in Latch.app.")
if args.count == 5 {
    let previousData = try Data(contentsOf: URL(fileURLWithPath: args[4]))
    guard let previous = try PropertyListSerialization.propertyList(from: previousData, format: nil) as? [String: Any],
          let encoded = previous["SUPublicEDKey"] as? String, let raw = Data(base64Encoded: encoded),
          let oldBuild = Int(previous["CFBundleVersion"] as? String ?? ""),
          let newBuild = Int(info["CFBundleVersion"] as? String ?? "") else {
        check(false, "Cannot read the previous release's key or build numbers.")
        exit(1)
    }
    check(newBuild > oldBuild, "Build number must increase.")
    check(previous["CFBundleIdentifier"] as? String == "com.asherbloom.Latch", "Wrong prior app.")
    check(previous["SUFeedURL"] as? String == address + "appcast.xml", "The earlier build points to another feed.")
    let oldKey = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
    check(oldKey.isValidSignature(sig, for: feed[..<start]), "The previous app would reject the feed.")
    check(oldKey.isValidSignature(Data(base64Encoded: enclosure) ?? Data(), for: data), "The previous app would reject the DMG.")
    print("Verified build \(oldBuild) → \(newBuild) with the earlier app's update key.")
}
