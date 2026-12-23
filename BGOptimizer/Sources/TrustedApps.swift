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

// MARK: - who signed it (for the Security tab, and to tell a real security tool from a look-alike)

/// Who signed a program, from Apple's own signing rules. A signature says WHO made it and that it was not changed since; it does not
/// say it is harmless.
enum SignatureKind: Int, Comparable {
    case broken        // signed, but changed since (or the signature does not check out)
    case lookAlike     // named like a security tool, but not signed by an identified developer
    case unsigned
    case adHoc         // signed without a developer identity (built on a Mac, like this app; or a hand-made package)
    case developerID   // an identified developer, outside the App Store
    case appStore
    case apple
    static func < (a: SignatureKind, b: SignatureKind) -> Bool { a.rawValue < b.rawValue }
    /// Worth a look: not from Apple, the App Store or an identified developer.
    var needsALook: Bool { self <= .adHoc }
}

extension CodeIdentity {
    private static func requirement(_ text: String) -> SecRequirement? {
        var r: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &r) == errSecSuccess ? r : nil
    }
    private static let appleReq = requirement("anchor apple")
    private static let appStoreReq = requirement("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists")
    private static let developerIDReq = requirement("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists")

    /// The kind of signature, and the developer's Team ID if there is one. The program file is checked; an app's other files are not
    /// hashed again (that takes minutes for large apps), so "changed since" catches a changed program, not a changed picture.
    static func signature(of url: URL) -> (kind: SignatureKind, team: String?) {
        var c: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &c) == errSecSuccess, let code = c else { return (.unsigned, nil) }
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        let status = SecStaticCodeCheckValidity(code, flags, nil)
        if status == errSecCSUnsigned { return (.unsigned, nil) }
        guard status == errSecSuccess else { return (.broken, nil) }
        var dict: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dict)
        let team = ((dict as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        func meets(_ r: SecRequirement?) -> Bool { r.map { SecStaticCodeCheckValidity(code, flags, $0) == errSecSuccess } ?? false }
        if meets(appleReq) { return (.apple, nil) }
        if meets(appStoreReq) { return (.appStore, team) }
        if meets(developerIDReq) { return (.developerID, team) }
        return (.adHoc, team)
    }

    private static let cacheLock = NSLock()
    private static var developerCache: [String: Bool] = [:]

    /// Is this program signed by an identified developer (Developer ID or App Store), with its signature intact? Real security
    /// tools are; a program that only names itself like one usually is not. Remembered per path (asked rarely, and it costs a few ms).
    static func isIdentifiedDeveloper(path: String) -> Bool {
        // remembered per path AND the file's modification time, so a program replaced at the same place is checked again
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = path + "|" + String(mtime)
        cacheLock.lock(); if let hit = developerCache[key] { cacheLock.unlock(); return hit }; cacheLock.unlock()
        let kind = signature(of: URL(fileURLWithPath: path)).kind
        let ok = kind == .developerID || kind == .appStore
        cacheLock.lock(); if developerCache.count > 2000 { developerCache.removeAll() }; developerCache[key] = ok; cacheLock.unlock()
        return ok
    }
}
