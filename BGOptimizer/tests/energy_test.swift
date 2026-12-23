// 1.7.0: energy per process, the fast-drain watch, the stricter rule on battery, which apps may be quit, the safe-cleanup plan,
// and older usage records still read. Nothing here changes anything on the Mac.
import Foundation
var failures = 0
// Name recognition is tested on made-up paths, so treat every program as signed by its maker here; tests/security_test.swift checks
// real signatures and look-alikes.
Policy.signatureCheck = { _ in true }
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }

// --- energy of a real process (this one) ---------------------------------------------------------------------------------------------
let e0 = ProcTable.energy(getpid())
var x = 0.0; let until = Date().addingTimeInterval(0.4); while Date() < until { x += sin(x) + 1 }   // some work to measure
let e1 = ProcTable.energy(getpid())
check(e0 != nil && e1 != nil, "this process's energy is read (public API, no special rights)")
check((e1?.nanojoules ?? 0) > (e0?.nanojoules ?? 0) || ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil, "work raises its energy count (a virtual machine may count none)")
check((e1?.time ?? 0) > (e0?.time ?? 0) && (e1?.pTime ?? 0) <= (e1?.time ?? 0), "its processor time grows, and the time on performance cores is never more than all of it")
check(ProcTable.energy(999_999) == nil, "a process that does not exist has no energy reading")
if x < 0 { print(x) }

// --- the fast-drain watch -------------------------------------------------------------------------------------------------------------
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
var w = DrainWatch()
check(w.add(at(0), percent: 80, onAC: false) == nil && w.add(at(5), percent: 77, onAC: false) == nil, "under 10 minutes: no warning yet")
let r = w.add(at(10), percent: 75, onAC: false)
check(r != nil && abs((r ?? 0) - 30) < 0.01, "5 points in 10 minutes: warns at 30% an hour")
// then one reading a minute (the engine reads every 5 seconds), still losing half a point a minute (30% an hour)
var warnedAt: [Double] = []
for m in stride(from: 11.0, through: 60, by: 1) { if w.add(at(m), percent: 75 - Int((m - 10) / 2), onAC: false) != nil { warnedAt.append(m) } }
check(warnedAt.first.map { $0 >= 40 } ?? false, "...then quiet for 30 minutes (next warning at minute \(warnedAt.first.map { Int($0) } ?? -1))")
check(warnedAt.count == 1, "...and warns again once after that while it keeps going down fast")
var slow = DrainWatch()
_ = slow.add(at(0), percent: 80, onAC: false)
check(slow.add(at(30), percent: 76, onAC: false) == nil, "8% an hour is normal use: no warning")
var tiny = DrainWatch()
_ = tiny.add(at(0), percent: 80, onAC: false)
check(tiny.add(at(5.5), percent: 78, onAC: false) == nil && tiny.add(at(10), percent: 78, onAC: false) == nil, "2 points is within the rounding of whole percent: no warning")
var plugged = DrainWatch()
_ = plugged.add(at(0), percent: 80, onAC: false); _ = plugged.add(at(5), percent: 80, onAC: true)
check(plugged.add(at(11), percent: 70, onAC: false) == nil, "plugging in starts it over (no rate across the charger)")
var charged = DrainWatch()
_ = charged.add(at(0), percent: 60, onAC: false); _ = charged.add(at(3), percent: 70, onAC: false)
check(charged.add(at(11), percent: 65, onAC: false) == nil, "a rise in charge starts it over")

// --- the rules in force ---------------------------------------------------------------------------------------------------------------
var c = Config(); c.threshold = 50; c.sustain = 12
check(c.onBatteryRule.threshold == 35 && c.onBatteryRule.sustain == 6, "on battery: 50% for 60 s becomes 35% for 30 s")
check(c.onBatteryRule.boosted.threshold == 25 && c.onBatteryRule.boosted.sustain == 3, "on battery with Game & AI mode: the stricter of the two")
c.threshold = 20; c.sustain = 2
check(c.onBatteryRule.threshold == 20 && c.onBatteryRule.sustain == 2, "a setting already stricter is kept")
var s = Settings(); s.backgroundApps = ["  Microsoft Edge ", "", "Spotify"]
check(s.config.backgroundApps == ["microsoft edge", "spotify"] && s.config.stricterOnBattery && s.config.drainAlerts, "the always-slow list reaches the engine trimmed and in lower case; battery options on by default")
check((try? JSONDecoder().decode(Settings.self, from: Data(#"{"threshold":50}"#.utf8)))?.stricterOnBattery == true, "settings from 1.6.0 load with the new options on")

// --- which app may be quit -------------------------------------------------------------------------------------------------------------
let own = "/Applications/BG Optimizer.app"
check(AppControl.appBundle(of: "/Applications/Microsoft Edge.app/Contents/Frameworks/Edge Helper.app/Contents/MacOS/Edge Helper") == "/Applications/Microsoft Edge.app", "a helper's app is the outermost .app")
check(AppControl.quittableBundle(path: "/Applications/Spotify.app/Contents/MacOS/Spotify", ownBundle: own) == "/Applications/Spotify.app", "an ordinary app may be quit")
check(AppControl.quittableBundle(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", ownBundle: own) == nil, "Finder (part of macOS) may not")
check(AppControl.quittableBundle(path: "/System/Applications/Mail.app/Contents/MacOS/Mail", ownBundle: own) == nil && AppControl.quittableBundle(path: "/usr/libexec/x.app/y", ownBundle: own) == nil, "nothing under /System or /usr")
check(AppControl.quittableBundle(path: own + "/Contents/MacOS/BGOptimizer", ownBundle: own) == nil, "not this app itself")
check(AppControl.quittableBundle(path: "/Applications/Malwarebytes.app/Contents/MacOS/RTProtectionDaemon", ownBundle: own) == nil, "not a security tool")
check(AppControl.quittableBundle(path: "/usr/local/bin/node", ownBundle: own) == nil && AppControl.quittableBundle(path: "", ownBundle: own) == nil, "a program that is not an app: no quit (use slow down instead)")

// --- the safe-cleanup plan --------------------------------------------------------------------------------------------------------------
func item(_ n: String, _ k: StorageKind, _ mb: Double?, lock: String? = nil) -> StorageItem {
    StorageItem(name: n, path: "/Users/me/Library/x/" + n, kind: k, bytes: mb.map { Int64($0 * 1_000_000) }, note: "", noteArg: nil, lock: lock)
}
let items = [item("a.log", .log, 30), item("b.log", .log, 0.5), item("DerivedData", .developer, 900), item("com.x.cache", .cache, 200),
             item("busy.cache", .cache, 500, lock: "Used by a running app: quit it first."), item("com.gone.app", .leftover, 800), item("noSize", .cache, nil)]
let plan = SafeCleanup.plan(items)
check(plan.map { $0.kind } == [.log, .developer, .cache], "groups: logs, Xcode, caches; possible leftovers are never in it")
check(plan.first { $0.kind == .log }?.items.map { $0.name } == ["a.log"], "under 1 MB is left out")
check(plan.first { $0.kind == .cache }?.items.map { $0.name } == ["com.x.cache"], "an item a running app uses is left out, and one whose size is unknown")
check(plan.first { $0.kind == .cache }?.tickedByDefault == false && plan.first { $0.kind == .log }?.tickedByDefault == true, "caches are offered but not ticked; logs are ticked")
check(plan.first { $0.kind == .developer }?.bytes == 900_000_000, "a group's size is the sum of its items")
check(SafeCleanup.plan([]).isEmpty && SafeCleanup.plan([item("only", .leftover, 999)]).isEmpty, "nothing to offer: no groups")

// --- usage records from 1.6.0 (no energy) still read ----------------------------------------------------------------------------------
let old = try? JSONDecoder().decode(UsageBucket.self, from: Data(#"{"t":600,"c":{"Xcode":5},"f":{}}"#.utf8))
check(old?.e == [:] && old?.c == ["Xcode": 5], "a 1.6.0 usage line (no energy) is read, with no energy")
let new = try? JSONDecoder().decode(UsageBucket.self, from: JSONEncoder().encode(UsageBucket(t: 600, c: [:], f: [:], e: ["Edge": 1200])))
check(new?.e == ["Edge": 1200], "energy is saved and read back")
let session = [PowerSession(id: 0, state: .awake, start: Date(timeIntervalSince1970: 600), end: Date(timeIntervalSince1970: 1200), startPercent: 80, endPercent: 70, startOnAC: false, endOnAC: false)]
let d = PowerAnalysis.details(session, holds: [], activity: [], usage: [UsageBucket(t: 600, c: [:], f: [:], e: ["Edge": 3600, "tiny": 10])])[0]
check(d.drained == [NamedAmount(name: "Edge", amount: 3600)], "a session shows what used the most energy (under 0.01 Wh is left out)")
check(BatteryNow.fullWattHours().map { (10...200).contains($0) } ?? true, "a full battery's size, if this Mac has one, is a sensible number of watt-hours")

// --- names and lists that come from outside (SECURITY-REVIEW S-57, S-58) ------------------------------------------------------------
check(!AppControl.displayName("/Users/me/Downloads/Invoice\u{202E}gpj.app").unicodeScalars.contains { $0.value == 0x202E }, "an app's name in Quit is cleaned of a direction override")
var big = Settings(); big.backgroundApps = (0..<200_000).map { "app\($0)" } + ["evil\u{202E}name"]; big.protectedApps = (0..<5000).map { "p\($0)" }
let tidy = big.clamped()
check(tidy.backgroundApps.count == 200 && tidy.protectedApps.count == 200 && big.config.backgroundApps.count == 200, "an oversized list from the preferences is cut to 200 entries")
check(Settings.tidyList([String(repeating: "a", count: 500), "ok", "  ", "bad\u{202E}x"]) == ["ok", "bad x"], "entries over 200 characters or empty are dropped; names are cleaned")
let engineList = big.config.backgroundApps                      // the engine gets this once, when the settings change
let t1 = Date(); for _ in 0..<300 { _ = Policy.matchedUserEntry(path: "/Applications/Some.app/Contents/MacOS/Some", extra: engineList) }
check(Date().timeIntervalSince(t1) < 1, String(format: "...so one engine pass over 300 processes stays well under the 5-second interval (%.3f s)", Date().timeIntervalSince(t1)))

print(failures == 0 ? "ENERGY: ALL PASSED" : "ENERGY: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
