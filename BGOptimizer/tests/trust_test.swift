// Game & AI mode trusts only apps you chose, matched by code signature (never by a name or a category a program gives itself),
// and the Administrator actions switch is never saved. Uses two tiny programs built by run.sh: one "chosen", one another build.
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }
let tool = URL(fileURLWithPath: CommandLine.arguments[1]), other = URL(fileURLWithPath: CommandLine.arguments[2])

// --- the matching rule, on made-up identities -------------------------------------------------------------------------------------
let team = TrustedApp(name: "Game", path: "/Applications/Game.app", teamID: "ABCDE12345", cdhash: nil)
let exact = TrustedApp(name: "llama", path: "/opt/tools/llama-server", teamID: nil, cdhash: "aa11")
let list = [team, exact]
var asked = 0
func id(_ t: String?, _ h: String) -> () -> CodeIdentity.Identity? { { asked += 1; return CodeIdentity.Identity(teamID: t, cdhash: h) } }
check(TrustedApps.match(path: "/Applications/Game.app/Contents/MacOS/Game", in: list, identity: id("ABCDE12345", "ff")) == team, "your app, same developer: trusted")
check(TrustedApps.match(path: "/Applications/Game.app/Contents/MacOS/Game", in: list, identity: id("ZZZZZ99999", "ff")) == nil, "same place, another developer's signature: not trusted")
check(TrustedApps.match(path: "/Applications/Game.app/Contents/MacOS/Game", in: list, identity: { nil }) == nil, "a signature that does not check out: not trusted")
check(TrustedApps.match(path: "/Applications/Game.app/Contents/MacOS/Game", in: list, identity: id(nil, "ff")) == nil, "a team-signed app replaced by an ad-hoc build: not trusted")
asked = 0
check(TrustedApps.match(path: "/Applications/Game Fake.app/Contents/MacOS/Game", in: list, identity: id("ABCDE12345", "ff")) == nil && asked == 0, "a look-alike folder name (Game Fake.app) is not inside your app, and its signature is not even asked")
check(TrustedApps.match(path: "/Users/me/Game.app/Contents/MacOS/Game", in: list, identity: id("ABCDE12345", "ff")) == nil, "the same name somewhere else: not trusted")
check(TrustedApps.match(path: "/opt/tools/llama-server", in: list, identity: id(nil, "aa11")) == exact, "a program without a developer ID: that exact build is trusted")
check(TrustedApps.match(path: "/opt/tools/llama-server", in: list, identity: id(nil, "bb22")) == nil, "...a changed build at the same place is not")
check(TrustedApps.match(path: "/opt/tools/llama-server", in: list, identity: id("ABCDE12345", "aa11")) == nil, "...nor one that now carries some team's ID")
check(TrustedApps.match(path: "", in: list, identity: id("ABCDE12345", "ff")) == nil && TrustedApps.match(path: "/x", in: [], identity: id("A", "b")) == nil, "no path, or nothing chosen: nothing trusted")

// --- real signatures ---------------------------------------------------------------------------------------------------------------
let made = TrustedApps.make(from: tool)
check(made.app != nil && made.app?.teamID == nil && (made.app?.cdhash?.count ?? 0) >= 40, "choosing an ad-hoc signed program records its exact build (cdhash)")
let otherID = CodeIdentity.ofFile(other)
check(otherID != nil && otherID?.cdhash != made.app?.cdhash, "another build has another cdhash")
let mine = CodeIdentity.ofProcess(getpid())
check(mine != nil && mine == CodeIdentity.ofFile(URL(fileURLWithPath: CommandLine.arguments[0])), "the live signature of a running process is read, and equals its file's")
check(CodeIdentity.ofProcess(999_999) == nil, "a process that does not exist has no identity")
let tampered = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-tampered-\(getpid())")
try? FileManager.default.removeItem(at: tampered)
try! FileManager.default.copyItem(at: tool, to: tampered)
var bytes = try! Data(contentsOf: tampered); bytes[bytes.count / 2] ^= 0xFF; try! bytes.write(to: tampered)
check(CodeIdentity.ofFile(tampered) == nil && TrustedApps.make(from: tampered).app == nil && TrustedApps.make(from: tampered).refusal != nil, "a program changed after signing fails the check and cannot be chosen")
try? FileManager.default.removeItem(at: tampered)
let text = FileManager.default.temporaryDirectory.appendingPathComponent("bgopt-text-\(getpid()).sh")
try! "#!/bin/sh\necho hi\n".write(to: text, atomically: true, encoding: .utf8)
check(TrustedApps.make(from: text).app == nil, "an unsigned script cannot be chosen")
try? FileManager.default.removeItem(at: text)

// --- the Administrator actions switch is never saved --------------------------------------------------------------------------------
var s = Settings(); s.adminActions = true; s.threshold = 40
let data = try! JSONEncoder().encode(s)
let json = String(data: data, encoding: .utf8) ?? ""
check(!json.contains("adminActions") && json.contains("threshold"), "saving the settings leaves the Administrator actions switch out")
let forged = Data(#"{"threshold":50,"adminActions":true,"boostApps":[]}"#.utf8)
check((try? JSONDecoder().decode(Settings.self, from: forged))?.adminActions == false, "preferences edited to say adminActions=true still start with it off")
s.boostApps = [team]
check((try? JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)))?.boostApps == [team], "your chosen apps are saved and read back")
check(s.config.boostApps == [team], "...and reach the engine")

print(failures == 0 ? "TRUST: ALL PASSED" : "TRUST: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
