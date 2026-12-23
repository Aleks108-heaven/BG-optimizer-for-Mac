import Foundation
import Security

// Apps you chose for Game & AI mode, bound to their code signature.
//
// Nothing turns Game & AI mode on because of what a program says about itself (its name, the category in its Info.plist):
// any program can claim to be a game or an AI tool. Only an app you picked in Settings counts, and only while its running
// process passes macOS's signature check AND is signed by the same developer (Team ID) as when you picked it, or, for a
// program without a developer ID, is exactly the same build. A look-alike with the same name, or the same app with its
// files changed, does not match.

struct TrustedApp: Codable, Equatable, Identifiable {
    var name: String            // shown in Settings and in the panel
    var path: String            // the .app folder or the program file you chose
    var teamID: String?         // the developer's Team ID from the signature; nil for a program signed without one
    var cdhash: String?         // without a Team ID: the exact build of the main program (it changes when the program is updated)
    var id: String { path }
}

enum CodeIdentity {
    struct Identity: Equatable {
        var teamID: String?
        var cdhash: String
    }

    private static func info(_ code: SecStaticCode) -> Identity? {
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any], let hash = d[kSecCodeInfoUnique as String] as? Data else { return nil }
        let team = (d[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Identity(teamID: team, cdhash: hash.map { String(format: "%02x", $0) }.joined())
    }

    /// The signature of an app or program on disk, checked in full (every file of an app); nil if it is unsigned or does not check out.
    static func ofFile(_ url: URL) -> Identity? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let c = code,
              SecStaticCodeCheckValidity(c, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil) == errSecSuccess
        else { return nil }
        return info(c)
    }

    /// The signature of a running process, checked against what is running now (not only the file); nil if it does not check out.
    static func ofProcess(_ pid: Int32) -> Identity? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let c = code,
              SecCodeCheckValidity(c, [], nil) == errSecSuccess else { return nil }
        var s: SecStaticCode?
        guard SecCodeCopyStaticCode(c, [], &s) == errSecSuccess, let st = s else { return nil }
        return info(st)
    }
}

enum TrustedApps {
    /// The entry for an app or program you chose, or nil (with the reason, a translation key) if it cannot be trusted.
    static func make(from url: URL) -> (app: TrustedApp?, refusal: String?) {
        guard let id = CodeIdentity.ofFile(url) else {
            return (nil, trkey("Its code signature is missing or does not check out, so it cannot be trusted."))
        }
        let name = plainText(url.deletingPathExtension().lastPathComponent)
        return (TrustedApp(name: name, path: url.standardizedFileURL.path, teamID: id.teamID, cdhash: id.teamID == nil ? id.cdhash : nil), nil)
    }

    /// Which of your apps this running process is, if any: its path is the app you chose (or inside it), and its live signature matches.
    /// `identity` is asked only when the path matches, because checking a signature costs a few milliseconds.
    static func match(path: String, in list: [TrustedApp], identity: () -> CodeIdentity.Identity?) -> TrustedApp? {
        guard !path.isEmpty else { return nil }
        let candidates = list.filter { path == $0.path || path.hasPrefix($0.path + "/") }
        guard !candidates.isEmpty, let id = identity() else { return nil }
        return candidates.first { app in
            if let team = app.teamID { return id.teamID == team }
            return id.teamID == nil && id.cdhash == app.cdhash      // no developer ID: only that exact build
        }
    }
}
