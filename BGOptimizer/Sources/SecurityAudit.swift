import Foundation

// The Security tab, READ ONLY: whether macOS's own protections are on, who signed the apps and startup programs on this Mac (and
// which only pretend to be security tools), and which programs use the network. Nothing here changes a setting, and nothing is
// sent anywhere: macOS's own tools are asked, by full path with fixed arguments, and their answers are shown.

// MARK: macOS's protections

enum ProtectionState: Int { case on, attention, off, unknown }

struct Protection: Identifiable, Equatable {
    var id: String               // a translation key: the protection's name
    var state: ProtectionState
    var detail: String           // a translation key
    var detailArg: String? = nil
    var settings: String? = nil  // a System Settings link that shows it
}

enum SecurityAudit {
    static let privacySettings = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
    static let networkSettings = "x-apple.systempreferences:com.apple.Network-Settings.extension"
    static let updateSettings = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    static let xprotect = "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"

    // Each parser accepts only the answer it knows; anything else is "unknown", never guessed.
    static func gatekeeper(_ out: String) -> Bool? {
        out.contains("assessments enabled") ? true : (out.contains("assessments disabled") ? false : nil)
    }
    static func sip(_ out: String) -> Bool? {
        out.contains("status: enabled") ? true : (out.contains("status: disabled") ? false : nil)
    }
    static func fileVault(_ out: String) -> Bool? {
        out.contains("FileVault is On") ? true : (out.contains("FileVault is Off") ? false : nil)
    }
    static func firewall(_ out: String) -> Bool? {
        out.contains("is enabled") || out.contains("State = 1") || out.contains("State = 2") ? true
            : (out.contains("is disabled") || out.contains("State = 0") ? false : nil)
    }
    static func stealth(_ out: String) -> Bool? {
        out.contains("stealth mode is on") || out.contains("stealth mode enabled") ? true
            : (out.contains("stealth mode is off") || out.contains("stealth mode disabled") ? false : nil)
    }
    /// Automatic security responses and system data files (XProtect's own updates); a missing key means the default, which is on.
    static func securityUpdates(_ prefs: [String: Any]) -> Bool {
        (prefs["CriticalUpdateInstall"] as? Bool ?? true) && (prefs["ConfigDataInstall"] as? Bool ?? true)
    }

    private static func run(_ tool: String, _ args: [String]) -> String { ToolRunner.run(tool, args, timeout: 8).output }

    static func protections(now: Date = Date()) -> [Protection] {
        func p(_ name: String, _ on: Bool?, _ onText: String, _ offText: String, offIsAlert: Bool = true, settings: String? = privacySettings) -> Protection {
            switch on {
            case true?: return Protection(id: name, state: .on, detail: onText, settings: settings)
            case false?: return Protection(id: name, state: offIsAlert ? .off : .attention, detail: offText, settings: settings)
            case nil: return Protection(id: name, state: .unknown, detail: trkey("macOS did not say"), settings: settings)
            }
        }
        var list = [
            p(trkey("Gatekeeper"), gatekeeper(run("/usr/sbin/spctl", ["--status"])),
              trkey("Apps from the internet are checked before they first open"), trkey("Off: apps from anywhere open without a check")),
            p(trkey("System Integrity Protection"), sip(run("/usr/bin/csrutil", ["status"])),
              trkey("macOS's own files cannot be changed, even by an administrator"), trkey("Off: macOS's own files can be changed")),
            p(trkey("FileVault"), fileVault(run("/usr/bin/fdesetup", ["status"])),
              trkey("The disk is encrypted: a lost Mac does not give away your files"), trkey("Off: anyone with the Mac can read the disk")),
        ]
        let fwOut = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        let stOut = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getstealthmode"])
        var fw = p(trkey("Firewall"), firewall(fwOut), trkey("Incoming connections are filtered"), trkey("Off: programs can accept connections from the network unchecked"),
                   offIsAlert: false, settings: networkSettings)
        if fw.state == .on, let st = stealth(stOut) { fw.detail = st ? trkey("Incoming connections are filtered; stealth mode on") : trkey("Incoming connections are filtered; stealth mode off") }
        list.append(fw)
        // XProtect: macOS's built-in malware check. Its definitions update by themselves; old ones mean updates are not arriving.
        if let d = NSDictionary(contentsOfFile: xprotect), let v = d["CFBundleShortVersionString"] as? String,
           let date = (try? FileManager.default.attributesOfItem(atPath: xprotect))?[.modificationDate] as? Date {
            let days = Int(now.timeIntervalSince(date) / 86_400)
            list.append(Protection(id: trkey("XProtect"), state: days > 60 ? .attention : .on,
                                   detail: days > 60 ? trkey("Malware definitions %@ are old: updates may not be arriving") : trkey("Malware definitions %@, updated by macOS itself"),
                                   detailArg: plainText(v) + " · " + date.formatted(.dateTime.day().month(.abbreviated).locale(L10n.locale)), settings: updateSettings))
        } else {
            list.append(Protection(id: trkey("XProtect"), state: .unknown, detail: trkey("macOS did not say"), settings: updateSettings))
        }
        let prefs = (NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any]) ?? [:]
        list.append(p(trkey("Security updates"), securityUpdates(prefs), trkey("Installed automatically"),
                      trkey("Not installed automatically: XProtect and urgent fixes wait for you"), offIsAlert: false, settings: updateSettings))
        return list
    }
}

// MARK: who signed what

struct SignedItem: Identifiable, Equatable {
    var name: String
    var path: String
    var kind: SignatureKind
    var team: String?
    var place: String            // a translation key: "Applications", "Startup", "Helper tool"
    var id: String { path }
}

enum SignatureAudit {
    /// Apps in /Applications and ~/Applications, the programs of startup agents and daemons, and root helper tools. Takes a few
    /// seconds (each program's signature is checked), so call it off the main thread.
    static func scan(home: String = NSHomeDirectory(), check: (URL) -> (kind: SignatureKind, team: String?) = CodeIdentity.signature(of:)) -> [SignedItem] {
        var out: [SignedItem] = [], seen = Set<String>()
        func add(_ path: String, name: String, place: String) {
            let p = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !seen.contains(p), FileManager.default.fileExists(atPath: p) else { return }
            seen.insert(p)
            var (kind, team) = check(URL(fileURLWithPath: p))
            let clean = plainText(name)
            if kind != .appStore && kind != .developerID && kind != .apple && Policy.isSecurityTool(clean + " " + p) { kind = .lookAlike }
            out.append(SignedItem(name: clean, path: p, kind: kind, team: team.map(plainText), place: place))
        }
        for dir in ["/Applications", home + "/Applications"] {
            for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where f.hasSuffix(".app") {
                add(dir + "/" + f, name: String(f.dropLast(4)), place: trkey("Applications"))
            }
        }
        for dir in [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            for a in StartupReader.scan(dir) where !a.label.hasPrefix("com.apple.") {
                guard let prog = a.program, prog.hasPrefix("/") else { continue }
                add(prog, name: a.label, place: trkey("Startup"))
            }
        }
        for f in ((try? FileManager.default.contentsOfDirectory(atPath: "/Library/PrivilegedHelperTools")) ?? []).sorted() {
            add("/Library/PrivilegedHelperTools/" + f, name: f, place: trkey("Helper tool"))
        }
        return out.sorted { $0.kind != $1.kind ? $0.kind < $1.kind : $0.name.lowercased() < $1.name.lowercased() }
    }
}

// MARK: who uses the network

struct NetUse: Identifiable, Equatable {
    var name: String
    var pid: Int32
    var bytesIn: Int64
    var bytesOut: Int64
    var listening: [String] = []     // ports it accepts connections on (yours only: other users' are not readable)
    var remotes: [String] = []       // addresses it is talking to now (yours only)
    var id: Int32 { pid }
    var total: Int64 { bytesIn + bytesOut }
}

enum NetworkAudit {
    /// `nettop -P -L 1 -n -x -J bytes_in,bytes_out`: "name.pid,in,out," per line, for every process (macOS shows these to any user).
    static func parseNettop(_ text: String) -> [NetUse] {
        var out: [NetUse] = []
        for line in text.split(separator: "\n").prefix(5000) {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 3, let dot = cols[0].lastIndex(of: "."), let pid = Int32(cols[0][cols[0].index(after: dot)...]), pid > 0,
                  let i = Int64(cols[1]), let o = Int64(cols[2]), i >= 0, o >= 0 else { continue }
            let name = plainText(String(cols[0][..<dot])).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            out.append(NetUse(name: String(name.prefix(80)), pid: pid, bytesIn: i, bytesOut: o))
        }
        return out
    }

    /// `lsof -nP -i -a -u <you> -F pcnT`: for your own processes, the ports they listen on and the addresses they talk to.
    static func parseLsof(_ text: String) -> [Int32: (listening: Set<String>, remotes: Set<String>)] {
        var out: [Int32: (listening: Set<String>, remotes: Set<String>)] = [:]
        var pid: Int32 = 0, name = ""
        func flush() {
            guard pid > 0, !name.isEmpty else { return }
            var e = out[pid] ?? ([], [])
            if let arrow = name.range(of: "->") { if e.remotes.count < 20 { e.remotes.insert(plainText(String(name[arrow.upperBound...]))) } }
            out[pid] = e
        }
        for raw in text.split(separator: "\n").prefix(50_000) {
            guard let tag = raw.first else { continue }
            let value = String(raw.dropFirst())
            switch tag {
            case "p": flush(); name = ""; pid = Int32(value) ?? 0
            case "f": flush(); name = ""
            case "n": name = String(value.prefix(200))
            case "T":
                if value == "ST=LISTEN", pid > 0, let colon = name.lastIndex(of: ":") {
                    var e = out[pid] ?? ([], [])
                    e.listening.insert(plainText(String(name[name.index(after: colon)...])))
                    out[pid] = e
                    name = ""          // counted as listening, not as a remote
                }
            default: break
            }
        }
        flush()
        return out
    }

    static func read() -> [NetUse] {
        var list = parseNettop(ToolRunner.run("/usr/bin/nettop", ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"], timeout: 10).output)
        let own = parseLsof(ToolRunner.run("/usr/sbin/lsof", ["-nP", "-i", "-a", "-u", String(getuid()), "-F", "pcnT"], timeout: 10).output)
        for i in list.indices {
            if let e = own[list[i].pid] { list[i].listening = e.listening.sorted(); list[i].remotes = e.remotes.sorted() }
        }
        return Array(list.filter { $0.total > 0 || !$0.listening.isEmpty }.sorted { $0.total > $1.total }.prefix(200))
    }
}

/// Everything the Security tab shows, read in one go.
struct SecurityReport: Equatable {
    var protections: [Protection] = []
    var signed: [SignedItem] = []
    var network: [NetUse] = []
    var read = Date()

    static func read() -> SecurityReport {
        SecurityReport(protections: SecurityAudit.protections(), signed: SignatureAudit.scan(), network: NetworkAudit.read())
    }
}
