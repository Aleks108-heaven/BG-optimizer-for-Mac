// Drives the engine directly with harmless sleeper processes and checks the rules for changing jobs by hand.
// Priorities are read back with ps, independently of the engine. Run through tests/run.sh.
import AppKit

func pri(_ pid: Int32) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "pri=", "-p", "\(pid)"]
    let o = Pipe(); p.standardOutput = o; try? p.run(); p.waitUntilExit()
    return String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
}
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }

let a = CommandLine.arguments
let sleeper = Int32(a[1])!, chrome = Int32(a[2])!, finder = Int32(a[3]) ?? 0   // 0 = no system process available to test against (e.g. a CI machine)
let startOf = { (p: Int32) in ProcTable.sample(p, wantCPU: false)!.start }
// "Normal" priority is not the same number on every Mac or macOS (31 on one, different on a CI machine), so remember each
// process's own starting value and compare with that.
let normalSleeper = pri(sleeper), normalChrome = pri(chrome)
print("starting priorities: sleeper \(normalSleeper), browser-like \(normalChrome); background mode is expected to read 4")
var cfg = Config(); cfg.interval = 1; cfg.sustain = 3; cfg.threshold = 90
// The battery rule and the drain warning would make this engine act on the Mac's real jobs sooner while the test runs; keep them out.
cfg.stricterOnBattery = false; cfg.drainAlerts = false; cfg.recordUsage = false
let engine = Engine(cfg, ActionLog(echo: false))
var rows: [Int32: ActivityRow] = [:]
var notices: [(String, Bool)] = []
engine.onActivity = { r, _ in rows = Dictionary(uniqueKeysWithValues: r.map { ($0.pid, $0) }) }
engine.onNotice = { t, err in notices.append((t, err)) }
engine.start(); engine.setActivity(true)

// Steps run strictly one after another, each no earlier than its time (seconds after the start). They used to be separate timers, but the
// waits below spin the run loop, so on a slow runner a later step's timer fired in the middle of an earlier step (before its banner mark
// was set) and took a stale banner for its own.
var steps: [(Double, () -> Void)] = []
func at(_ t: Double, _ f: @escaping () -> Void) { steps.append((t, f)) }
func lastNotice() -> (String, Bool)? { notices.last }
// The engine answers on its own queue and the banner arrives on the main queue, so a slow machine can take longer than any fixed
// delay. These wait for what is expected (up to 3 s) instead of guessing, and a banner must be NEW (not left over from an earlier step).
func waitUntil(_ timeout: Double = 3, _ cond: () -> Bool) { let end = Date().addingTimeInterval(timeout); while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
var mark = 0
// A banner from the previous step can still be on its way (a busy runner delayed one past the next step's start, and it was then taken
// for the new step's own, so a correct refusal looked like a missing banner). Each step lets late banners land before it marks its start.
func beginStep() { RunLoop.main.run(until: Date().addingTimeInterval(0.5)); mark = notices.count }
func newNotice() -> (String, Bool)? { waitUntil { notices.count > mark }; return notices.count > mark ? notices.last : nil }
func priIs(_ pid: Int32, _ value: String) -> Bool { waitUntil { pri(pid) == value }; return pri(pid) == value }
func isOK(_ r: ActivityRow?) -> Bool { if case .ok? = r.map({ $0.access }) { return true }; return false }
func isConfirm(_ r: ActivityRow?) -> Bool { if case .confirm? = r.map({ $0.access }) { return true }; return false }
func isLocked(_ r: ActivityRow?) -> Bool { if case .locked? = r.map({ $0.access }) { return true }; return false }

at(3)   { print("rows offered before any action")
          waitUntil(10) { rows[sleeper] != nil && rows[chrome] != nil }      // a busy machine can be late with the first rows
          check(isOK(rows[sleeper]), "normal job may be slowed directly")
          check(isConfirm(rows[chrome]), "browser-like job needs a confirmation")
          check((rows[sleeper]?.memBytes ?? 0) > 100_000, "the row carries the memory the process uses (read only)")
          check((ProcTable.memoryFootprint(getpid()) ?? 0) > 1_000_000, "this program's own memory is read (more than 1 MB)")
          check(ProcTable.memoryFootprint(999_999) == nil, "a process that does not exist has no memory reading")
          if finder != 0 { check(isLocked(rows[finder]) && rows[finder]?.canProtect == false, "a system process is locked and cannot even be added to the list") } else { print("  skipped: no system process to test against") } }
at(3.2) { print("[A] slow a normal job"); beginStep(); engine.slowManually(pid: sleeper, start: startOf(sleeper), confirmedInteractive: false) }
at(4.5) { check(newNotice()?.1 == false, "success banner"); check(priIs(sleeper, "4"), "priority 31 -> 4 (read with ps)"); waitUntil { rows[sleeper]?.canRestore == true }; check(rows[sleeper]?.canRestore == true, "table now offers Restore") }
at(4.6) { if finder != 0 { print("[B] try to slow a system process, even with confirmation"); beginStep(); engine.slowManually(pid: finder, start: startOf(finder), confirmedInteractive: true) } }
at(5.2) { if finder != 0 { check(newNotice()?.1 == true, "refusal banner"); check(ProcTable.sample(finder, wantCPU: false)?.isBackground == false && pri(finder) != "4", "system process not put in background mode (its own priority moves by itself, 46-49, so only background mode is checked)") } }
at(5.3) { print("[C] wrong identity (start time + 1)"); beginStep(); engine.slowManually(pid: chrome, start: startOf(chrome) + 1, confirmedInteractive: true) }
at(5.9) { check(newNotice()?.1 == true, "refusal banner"); check(pri(chrome) == normalChrome, "browser-like job untouched") }
at(6.0) { print("[D] browser-like job without confirmation"); beginStep(); engine.slowManually(pid: chrome, start: startOf(chrome), confirmedInteractive: false) }
at(6.6) { check(newNotice()?.1 == true, "refusal banner"); check(pri(chrome) == normalChrome, "still untouched") }
at(6.7) { print("[E] browser-like job with confirmation"); engine.slowManually(pid: chrome, start: startOf(chrome), confirmedInteractive: true) }
at(7.7) { check(priIs(chrome, "4"), "slowed after confirmation") }
at(12)  { print("[F] 8 s later (an automatic slow-down would have been released after 3 s of quiet)")
          check(pri(sleeper) == "4" && pri(chrome) == "4", "manual slow-downs are still in place") }
at(12.2){ print("[G] restore"); engine.release(sleeper) }
at(13.5){ check(priIs(sleeper, normalSleeper), "restored to its normal priority") }
at(13.6){ print("[H] slow again, then put the app on the protected list"); engine.slowManually(pid: sleeper, start: startOf(sleeper), confirmedInteractive: false) }
at(14.8){ check(priIs(sleeper, "4"), "slowed again"); engine.update(cfg, protectedApps: ["bgsleeper"]) }
at(16.2){ check(priIs(sleeper, normalSleeper) && priIs(chrome, normalChrome), "protecting released every process of that app")
          waitUntil { rows[sleeper]?.userEntry == "bgsleeper" && isLocked(rows[sleeper]) }
          check(rows[sleeper]?.userEntry == "bgsleeper" && isLocked(rows[sleeper]), "row says it is on your list and is locked") }
at(16.3){ print("[I] try to slow a protected app"); beginStep(); engine.slowManually(pid: sleeper, start: startOf(sleeper), confirmedInteractive: true) }
at(17.2){ check(newNotice()?.1 == true, "refusal banner"); check(pri(sleeper) == normalSleeper, "refused") }
at(17.6){ print("[J] put the app on the always-slow-in-the-background list (it is idle, not busy)")
          var listed = cfg; listed.backgroundApps = ["bgsleeper"]; engine.update(listed, protectedApps: []) }
at(19.6){ check(priIs(sleeper, "4") && priIs(chrome, "4"), "both processes of the listed app are slowed although they use no CPU")
          waitUntil { rows[sleeper]?.stickyEntry == "bgsleeper" && rows[sleeper]?.status == .slowed }
          check(rows[sleeper]?.stickyEntry == "bgsleeper" && rows[sleeper]?.detail == tr("Slowed while in the background (your list)"), "the row says why, and offers to take it off the list") }
at(24)  { print("[K] 4 s later (an automatic slow-down would have been released after 3 s of quiet)")
          check(pri(sleeper) == "4" && pri(chrome) == "4", "kept slowed while in the background") }
at(24.1){ print("[L] take it off the list"); engine.update(cfg, protectedApps: []) }
at(25.5){ check(priIs(sleeper, normalSleeper) && priIs(chrome, normalChrome), "taking it off the list gives both back at once") }
at(25.7){ engine.shutdownSync()
          check(pri(sleeper) == normalSleeper && pri(chrome) == normalChrome, "everything is back to normal after quitting")
          print(failures == 0 ? "MANUAL CONTROL: ALL PASSED" : "MANUAL CONTROL: \(failures) FAILED"); exit(failures == 0 ? 0 : 1) }
let t0 = Date()
for (t, f) in steps {
    let due = t0.addingTimeInterval(t)
    while Date() < due { RunLoop.main.run(until: min(due, Date().addingTimeInterval(0.05))) }
    f()
}
