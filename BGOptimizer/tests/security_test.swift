// 1.9.0, the Security tab (read only): the parsers for macOS's protection tools, real signatures (Apple, ad hoc, unsigned, changed
// after signing), look-alike security tools, the network parsers with hostile names, and a real read of this Mac.
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }
let adHocTool = URL(fileURLWithPath: CommandLine.arguments[1])

// --- parsers: only answers they know; anything else is unknown, never guessed
check(SecurityAudit.gatekeeper("assessments enabled\n") == true && SecurityAudit.gatekeeper("assessments disabled") == false && SecurityAudit.gatekeeper("") == nil && SecurityAudit.gatekeeper("garbage") == nil, "Gatekeeper: on, off, unknown")
check(SecurityAudit.sip("System Integrity Protection status: enabled.") == true && SecurityAudit.sip("System Integrity Protection status: disabled.") == false && SecurityAudit.sip("command not found") == nil, "SIP: on, off, unknown")
check(SecurityAudit.fileVault("FileVault is On.") == true && SecurityAudit.fileVault("FileVault is Off.") == false && SecurityAudit.fileVault("") == nil, "FileVault: on, off, unknown")
check(SecurityAudit.firewall("Firewall is enabled. (State = 1)") == true && SecurityAudit.firewall("Firewall is disabled. (State = 0)") == false && SecurityAudit.firewall("?") == nil, "firewall: on, off, unknown")
check(SecurityAudit.stealth("Firewall stealth mode is on") == true && SecurityAudit.stealth("Firewall stealth mode is off") == false, "stealth mode: on, off")
check(SecurityAudit.securityUpdates([:]) && SecurityAudit.securityUpdates(["CriticalUpdateInstall": true, "ConfigDataInstall": true]) && !SecurityAudit.securityUpdates(["ConfigDataInstall": false]), "security updates: on by default, off if either is off")

// --- real signatures
let ls = CodeIdentity.signature(of: URL(fileURLWithPath: "/bin/ls"))
check(ls.kind == .apple, "/bin/ls is signed by Apple")
check(CodeIdentity.signature(of: adHocTool).kind == .adHoc, "a program built and signed on this Mac (ad hoc) has no developer ID")
let script = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-sec-\(getpid()).sh")
try! "#!/bin/sh\necho hi\n".write(to: script, atomically: true, encoding: .utf8)
check(CodeIdentity.signature(of: script).kind == .unsigned, "a script is not signed")
let changed = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-sec-changed-\(getpid())")
try? FileManager.default.removeItem(at: changed); try! FileManager.default.copyItem(at: adHocTool, to: changed)
var data = try! Data(contentsOf: changed); data[data.count / 2] ^= 0xFF; try! data.write(to: changed)
check(CodeIdentity.signature(of: changed).kind == .broken, "a program changed after it was signed is caught")
check(!CodeIdentity.isIdentifiedDeveloper(path: adHocTool.path) && !CodeIdentity.isIdentifiedDeveloper(path: "/bin/ls") && !CodeIdentity.isIdentifiedDeveloper(path: "/nonexistent"),
      "an identified developer is neither ad hoc nor Apple's own nor missing (real security tools are signed by their makers)")
let edge = "/Applications/Microsoft Edge.app"
if FileManager.default.fileExists(atPath: edge) { check(CodeIdentity.signature(of: URL(fileURLWithPath: edge)).kind == .developerID && CodeIdentity.isIdentifiedDeveloper(path: edge), "an app from an identified developer (Microsoft Edge on this Mac)") }
// a program replaced at the same place is checked again (the answer is not remembered by path alone)
let swap = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-sec-swap-\(getpid())")
try? FileManager.default.removeItem(at: swap); try! FileManager.default.copyItem(at: adHocTool, to: swap)
check(!CodeIdentity.isIdentifiedDeveloper(path: swap.path), "a copy of the ad hoc tool: not an identified developer")
// a standalone program signed by an identified developer (root helper tools are; a CI machine may have none)
let helpers = ((try? FileManager.default.contentsOfDirectory(atPath: "/Library/PrivilegedHelperTools")) ?? []).map { "/Library/PrivilegedHelperTools/" + $0 }
if let signed = helpers.first(where: { CodeIdentity.signature(of: URL(fileURLWithPath: $0)).kind == .developerID }) {
    try? FileManager.default.removeItem(at: swap)
    try! FileManager.default.copyItem(at: URL(fileURLWithPath: signed), to: swap)
    try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: swap.path)
    check(CodeIdentity.isIdentifiedDeveloper(path: swap.path), "...replaced at the same place by a developer-signed program: checked again, not taken from memory")
} else { print("  skipped: no developer-signed helper tool on this machine to swap in") }
try? FileManager.default.removeItem(at: swap)
check(SignatureKind.lookAlike.needsALook && SignatureKind.adHoc.needsALook && !SignatureKind.developerID.needsALook && !SignatureKind.apple.needsALook, "which kinds are worth a look")

// --- the audit, on a stand-in home: a look-alike "LuLu" (ad hoc) is flagged, a developer-signed "LuLu" is not
let home = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-sec-home-\(getpid())").path
for app in ["LuLu", "Notes Helper", "Real LuLu"] { try? FileManager.default.createDirectory(atPath: home + "/Applications/\(app).app/Contents/MacOS", withIntermediateDirectories: true) }
let audit = SignatureAudit.scan(home: home) { url in url.path.contains("Real LuLu") ? (.developerID, "VBG97UB4TA") : (.adHoc, nil) }
let mine = audit.filter { $0.path.hasPrefix(home) }
check(mine.first { $0.name == "LuLu" }?.kind == .lookAlike, "an ad hoc app named LuLu is a look-alike security tool")
check(mine.first { $0.name == "Real LuLu" }?.kind == .developerID && mine.first { $0.name == "Real LuLu" }?.team == "VBG97UB4TA", "the same name signed by a developer is not")
check(mine.first { $0.name == "Notes Helper" }?.kind == .adHoc, "an ordinary ad hoc app is just 'no developer ID'")
check(audit.first.map { $0.kind <= audit.last!.kind } ?? true, "the list puts the ones worth a look first")
try? FileManager.default.removeItem(atPath: home)

// --- network parsers, with hostile input
let nettop = ",bytes_in,bytes_out,\nsyslogd.590,0,63734,\nmDNSResponder.696,81664051,43021523,\nevil\u{202E}gpj.12,5,6,\nbad line\nx.notapid,1,2,\nneg.5,-1,3,\nWeb Content.with.dots.77,10,20,\n"
let n = NetworkAudit.parseNettop(nettop)
check(n.map { $0.pid } == [590, 696, 12, 77], "nettop: good lines read, a bad line, a bad pid and a negative count skipped")
check(n.first { $0.pid == 696 }?.bytesIn == 81_664_051 && n.first { $0.pid == 77 }?.name == "Web Content.with.dots", "nettop: numbers, and a name with dots (the pid is after the last one)")
check(!(n.first { $0.pid == 12 }?.name.unicodeScalars.contains { $0.value == 0x202E } ?? true), "nettop: a name with a direction override is cleaned")
check(NetworkAudit.parseNettop(String(repeating: "x", count: 100_000)).isEmpty && NetworkAudit.parseNettop("").isEmpty, "nettop: junk and nothing")
let lsof = "p992\ncrapportd\nf10\nn*:57087\nTST=LISTEN\nTQR=0\np1400\ncCode\nf30\nn192.168.0.101:57142->172.64.155.209:443\nTST=ESTABLISHED\nf31\nn[::1]:5000->[::1]:6000\n"
let l = NetworkAudit.parseLsof(lsof)
check(l[992]?.listening == ["57087"] && l[992]?.remotes.isEmpty == true, "lsof: a port it listens on")
check(l[1400]?.remotes == ["172.64.155.209:443", "[::1]:6000"], "lsof: the addresses it talks to")
check(NetworkAudit.parseLsof("pnotanumber\nnx->y\n").isEmpty && NetworkAudit.parseLsof("").isEmpty, "lsof: junk")

// --- this Mac, for real (read only)
let t0 = Date()
let r = SecurityReport.read()
print(String(format: "  info read in %.1f s: %d protections, %d programs checked (%d worth a look), %d using the network", Date().timeIntervalSince(t0), r.protections.count, r.signed.count, r.signed.filter { $0.kind.needsALook }.count, r.network.count))
check(r.protections.count == 6, "six protections reported")
check(r.protections.allSatisfy { !$0.id.isEmpty && !$0.detail.isEmpty }, "each has a name and a line of explanation")
check(r.signed.allSatisfy { $0.path.hasPrefix("/") && !$0.name.unicodeScalars.contains { $0.properties.generalCategory == .control } }, "every checked program has a full path and a clean name")
check(r.network.count <= 200 && r.network.allSatisfy { $0.bytesIn >= 0 && $0.bytesOut >= 0 }, "network: at most 200, no negative figures")
check(Date().timeIntervalSince(t0) < 120, "the whole read takes under two minutes")

print(failures == 0 ? "SECURITY: ALL PASSED" : "SECURITY: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
