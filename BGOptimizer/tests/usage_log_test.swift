// Usage record (which apps were busy, for the Battery tab): slices, the file's privacy, damaged lines, pruning, clearing. Uses a
// stand-in folder (BGOPT_STATE_DIR), never the real record.
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }
let url = UsageLog.fileURL
check(ProcessInfo.processInfo.environment["BGOPT_STATE_DIR"] != nil && !url.path.contains("/Library/Application Support/"), "the test writes to a stand-in folder, not the real record")
try? FileManager.default.removeItem(at: url)

let t0 = Date(timeIntervalSince1970: Double(Int(Date().timeIntervalSince1970) / 600 * 600 - 7200))   // the start of a slice, two hours ago (older than 8 days would be pruned)
let log = UsageLog()
log.add(cpu: ["Xcode": 4, "Safari": 0.5], front: "Xcode", seconds: 5, now: t0.addingTimeInterval(10))
log.add(cpu: ["Xcode": 4], front: "Xcode", seconds: 5, now: t0.addingTimeInterval(15))
check(UsageLog.load(url: url).isEmpty, "nothing is written while a slice is still going")
log.add(cpu: ["ffmpeg": 5], front: "Terminal", seconds: 5, now: t0.addingTimeInterval(610))   // the next slice: the first is written
var got = UsageLog.load(url: url)
check(got.count == 1 && got[0].t == Int(t0.timeIntervalSince1970) && got[0].c == ["Xcode": 8] && got[0].f == ["Xcode": 10], "a finished slice: Xcode 8 CPU seconds, 10 s in front; under 1 s (Safari) left out")
let perms = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
check(perms == 0o600, "the record is private to you (600)")
log.flush()
got = UsageLog.load(url: url)
check(got.count == 2 && got[1].c == ["ffmpeg": 5] && got[1].f == ["Terminal": 5], "flush writes the slice in progress")
log.add(cpu: ["x": 100], front: "x", seconds: 3600, now: t0.addingTimeInterval(1300))
log.flush()
check(UsageLog.load(url: url).count == 2, "a sample spanning a sleep (an hour) is not counted")

// names are cleaned and capped; at most 8 apps per slice
var many: [String: Double] = [:]
for i in 0..<20 { many["app\(i)"] = Double(i + 1) }
many["evil\nname\u{202E}"] = 50
many[String(repeating: "a", count: 500)] = 40
log.add(cpu: many, front: nil, seconds: 5, now: t0.addingTimeInterval(2000))
log.flush()
let last = UsageLog.load(url: url).last
check(last?.c.count == 8 && last?.c["evil name"] == 50 && last?.c.keys.allSatisfy { $0.count <= 80 } == true, "at most 8 apps a slice; a name with a newline or direction override is cleaned; long names capped")

// a damaged file
let h = try! FileHandle(forWritingTo: url); _ = try? h.seekToEnd(); try? h.write(contentsOf: Data("{not json\n\u{0}\u{1}\n{\"t\": \"x\"}\n".utf8)); try? h.close()
check(UsageLog.load(url: url).count == 3, "damaged lines are skipped, the good ones kept")
check(UsageLog.load(url: url, since: t0.addingTimeInterval(1800)).count == 1, "since: only slices from that time")

// pruning: a slice older than 8 days is dropped the next time a slice is written by a new record
let stale = try! JSONEncoder().encode(UsageBucket(t: Int(Date().timeIntervalSince1970) - 9 * 86_400, c: ["old": 5], f: [:]))
let h2 = try! FileHandle(forWritingTo: url); _ = try? h2.seekToEnd(); try? h2.write(contentsOf: stale + Data([10])); try? h2.close()
let fresh = UsageLog()
fresh.add(cpu: ["new": 5], front: nil, seconds: 5, now: t0.addingTimeInterval(3000))
fresh.flush()
let afterPrune = UsageLog.load(url: url)
check(!afterPrune.contains { $0.c["old"] != nil } && afterPrune.contains { $0.c["new"] != nil } && afterPrune.count == 4, "a slice older than 8 days is pruned; the recent ones and damaged-line-free file remain")

// The file is not trusted (another program of yours could write it): links, hostile names, impossible numbers (S-46 to S-48).
let fm = FileManager.default
let victim = url.deletingLastPathComponent().appendingPathComponent("victim.txt")
try? "keep me\n".write(to: victim, atomically: true, encoding: .utf8)
try? fm.removeItem(at: url)
try? fm.createSymbolicLink(at: url, withDestinationURL: victim)
let viaLink = UsageLog()
viaLink.add(cpu: ["x": 5], front: nil, seconds: 5, now: t0.addingTimeInterval(4000)); viaLink.flush()
check((try? String(contentsOf: victim)) == "keep me\n" && UsageLog.load(url: url).isEmpty, "a symbolic link in place of the record: nothing written through it, nothing read through it")
try? fm.removeItem(at: url)
try? fm.linkItem(at: victim, to: url)
viaLink.add(cpu: ["x": 5], front: nil, seconds: 5, now: t0.addingTimeInterval(4600)); viaLink.flush()
check((try? String(contentsOf: victim)) == "keep me\n", "a hard link in place of the record: nothing written")
try? fm.removeItem(at: url)
let nowSlice = Int(Date().timeIntervalSince1970) / 600 * 600
let hostile = [
    "{\"t\":\(nowSlice),\"c\":{\"evil\\u202Egpj.exe\\nline2\":500,\"neg\":-99,\"huge\":9223372036854775807},\"f\":{}}",
    "{\"t\":9223372036854775800,\"c\":{\"far future\":5},\"f\":{}}",
    "{\"t\":-5,\"c\":{\"before 1970\":5},\"f\":{}}",
].joined(separator: "\n") + "\n"
try! Data(hostile.utf8).write(to: url)
let loaded = UsageLog.load(url: url)
check(loaded.count == 1, "a slice dated in the far future or before 1970 is refused")
let names = loaded.first.map { Array($0.c.keys) } ?? []
check(names.allSatisfy { !$0.unicodeScalars.contains { [0x202E, 0x0A].contains($0.value) } } && names.contains("evil gpj.exe line2"), "names read from the file are cleaned again (no direction override, no newline)")
check(loaded.first?.c["neg"] == 0 && loaded.first?.c["huge"] == 100 * UsageLog.sliceSeconds, "a negative or impossibly large amount is kept within what a slice can hold")
let crafted = [UsageBucket(t: Int.max - 10, c: ["x": 5], f: [:])]
let survived = PowerAnalysis.history(events: [PowerEvent(date: Date().addingTimeInterval(-600), kind: .wake, percent: 50, onAC: false, reason: "")],
                                     now: (Date(), 49, false), logRead: true, usage: crafted)
check(survived.sessions.count == 1, "a slice time near the largest integer does not crash the Battery tab (it used to trap on an overflow)")

UsageLog.clear(url: url)
check(!FileManager.default.fileExists(atPath: url.path) && UsageLog.load(url: url).isEmpty, "clear deletes the record")
check(UsageLog.load(url: URL(fileURLWithPath: "/nonexistent/usage.jsonl")).isEmpty, "a missing file is an empty record")

print(failures == 0 ? "USAGE LOG: ALL PASSED" : "USAGE LOG: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
