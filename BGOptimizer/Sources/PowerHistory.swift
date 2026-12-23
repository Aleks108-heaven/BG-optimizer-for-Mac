import Foundation
import IOKit.ps

// Battery history: how fast the battery drains while the Mac is awake and while it sleeps. READ ONLY.
//
// The source is the power log macOS keeps itself (`pmset -g log`: about the last week, readable by any user). Every sleep and wake
// in it carries the battery percentage, so a night that happened before this feature existed can be shown, and nothing has to run
// in the background to collect it. The log is not documented as a stable format, so the parser accepts only the lines it fully
// understands and ignores the rest; a Mac whose log looks different simply shows no history.
//
// A sleep is a chain: one real sleep (the lid closed, or idle), then many "dark wakes" of a few seconds each (maintenance, push
// notifications) with the Mac asleep in between, then one real wake. The whole chain is ONE asleep session; the dark wakes are
// counted inside it, because they are part of why a sleeping Mac still uses a little battery.

// MARK: what is read

enum PowerEventKind { case sleep, wake, darkWake }

struct PowerEvent: Equatable {
    var date: Date
    var kind: PowerEventKind
    var percent: Int?          // the battery percentage on that log line
    var onAC: Bool?            // "Using AC" or "Using BATT"; nil if the line does not say
    var reason: String         // for a Sleep line: why ("Clamshell Sleep", "Idle Sleep"); empty otherwise
    var cause = ""             // for a Wake or DarkWake line: the text after "due to" ("... lid ... HID Activity", "... rtc/Maintenance")
}

/// A process that kept the Mac from going to sleep by itself (a "prevent idle sleep" assertion), and from when to when.
struct PowerHold: Equatable {
    var pid: Int32 = 0
    var process: String
    var start: Date
    var end: Date
}

/// A process that asked macOS for something (created an assertion): while the Mac sleeps, this is what it woke up for.
struct PowerActivity: Equatable {
    var date: Date
    var process: String
    var pid: Int32 = 0
}

/// Everything read from the power log in one pass.
struct PowerLog {
    var events: [PowerEvent] = []
    var holds: [PowerHold] = []
    var activity: [PowerActivity] = []
}

/// A name and an amount (seconds or a count), for the short lists inside a session.
struct NamedAmount: Equatable, Identifiable {
    var name: String
    var amount: Double
    var id: String { name }
}

// MARK: what is shown

enum PowerState { case awake, asleep }

struct PowerSession: Identifiable, Equatable {
    var id: Int
    var state: PowerState
    var start: Date
    var end: Date
    var startPercent: Int?
    var endPercent: Int?
    var startOnAC: Bool?
    var endOnAC: Bool?
    var briefWakes = 0                 // asleep only: how many times it woke by itself for a moment
    var briefWakeSeconds = 0.0         // asleep only: how long those moments added up to
    var startedBy: String?             // a key for what started it ("Lid closed", "Lid opened"), if it is one we know
    var ongoing = false                // it runs up to now
    var beginsBeforeLog = false        // the log starts in the middle of it, so it is longer than shown
    var wakeCauses: [String: Int] = [:]   // asleep only: why it woke by itself (a key such as "Maintenance"), how often
    var wokenBy: [NamedAmount] = []       // asleep only: which processes asked for something while it slept, how often
    var keptAwake: [NamedAmount] = []     // awake only: which processes kept it from sleeping by itself, for how many seconds
    var busiest: [NamedAmount] = []       // awake only: CPU seconds per app (from this app's own usage record)
    var inFront: [NamedAmount] = []       // awake only: seconds in front per app (from this app's own usage record)

    /// A session shorter than this says nothing: the battery only shows whole percent.
    static let minHours = 5.0 / 60

    var hours: Double { max(end.timeIntervalSince(start), 0) / 3600 }
    var pluggedIn: Bool { startOnAC == true || endOnAC == true }
    var onBattery: Bool { startOnAC == false && endOnAC == false }
    /// Percentage points the battery lost (negative if it gained).
    var points: Int? { (startPercent != nil && endPercent != nil) ? startPercent! - endPercent! : nil }
    /// A change of one or two points is within the rounding of both readings, so the rate is only a rough guide.
    var rough: Bool { (points ?? 0) < 3 }

    /// Points per hour, only if the whole session was on battery, both readings are known, the charge did not rise and it lasted long enough.
    var drainPerHour: Double? {
        guard onBattery, let p = points, p >= 0, hours >= Self.minHours else { return nil }
        return Double(p) / hours
    }
}

/// Several sessions of one kind added up: points lost divided by hours, which weights long sessions more than short ones.
struct DrainSummary: Equatable {
    var state: PowerState
    var sessions: Int
    var hours: Double
    var points: Int
    var briefWakes: Int
    var briefWakeSeconds: Double

    var perHour: Double { hours > 0 ? Double(points) / hours : 0 }
    /// How long a full battery would last at this rate; nil if nothing was lost.
    var hoursFromFull: Double? { perHour > 0 ? 100 / perHour : nil }
}

struct PowerHistory: Equatable {
    var sessions: [PowerSession] = []   // oldest first
    var usageRecorded = false           // this app has a usage record for at least part of the time shown
    var awake: DrainSummary?
    var asleep: DrainSummary?
    var logRead = false                 // macOS answered (even if the log holds no sleep or wake)
    var from: Date?
    var to: Date?
}

// MARK: parsing (no hardware: tested on text)

enum PowerLogParser {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"          // "2026-10-22 13:14:25 +0300": the log states its own offset
        return f
    }()

    /// The assertion types that keep a Mac from going to sleep by itself (playback, a call, a download, a sync, caffeinate).
    static let keepAwakeTypes: Set<String> = ["PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep", "PreventSystemSleep",
                                              "NoIdleSleepAssertion", "NoDisplaySleepAssertion"]

    /// Every sleep, wake and dark wake in the text, in time order.
    static func parse(_ text: String) -> [PowerEvent] { parseLog(text).events }

    /// Sleeps, wakes and dark wakes (in time order), plus who kept the Mac awake and who asked for something, in one pass. The log is
    /// megabytes of other lines, so a line is looked at closely only if the word after the time stamp starts with S, W, D or A.
    /// `now` closes a keep-awake assertion that is still held (created in the last 12 hours and not released yet).
    static func parseLog(_ text: String, now: Date? = nil) -> PowerLog {
        var found: [(Int, PowerEvent)] = []
        var log = PowerLog()
        var open: [String: (process: String, since: Date, pid: Int32)] = [:]   // keep-awake assertions not released yet, by id
        for (n, slice) in text.utf8.split(separator: 10, omittingEmptySubsequences: true).enumerated() {
            guard slice.count > 28 else { continue }
            let first = slice[slice.index(slice.startIndex, offsetBy: 26)]
            if first == 65 {                                                            // A: Assertions
                guard log.activity.count < 200_000, let a = parseAssertion(String(decoding: slice, as: UTF8.self)) else { continue }
                let keep = keepAwakeTypes.contains(a.type) && a.process != "powerd"     // macOS's own power manager: not something you run
                if a.verb == "Created" {
                    if a.process != "powerd" { log.activity.append(PowerActivity(date: a.date, process: a.process, pid: a.pid)) }
                    if keep && open.count < 1000 { open[a.id] = (a.process, a.date, a.pid) }
                } else if keep {
                    open[a.id] = nil
                    if let held = a.held, held > 0 { log.holds.append(PowerHold(pid: a.pid, process: a.process, start: a.date.addingTimeInterval(-held), end: a.date)) }
                }
                continue
            }
            guard first == 83 || first == 87 || first == 68 else { continue }          // S, W, D
            if let e = parseLine(String(decoding: slice, as: UTF8.self)) { found.append((n, e)) }
        }
        if let now = now {
            for o in open.values where o.since <= now && now.timeIntervalSince(o.since) < 12 * 3600 {
                log.holds.append(PowerHold(pid: o.pid, process: o.process, start: o.since, end: now))
            }
        }
        found.sort { $0.1.date != $1.1.date ? $0.1.date < $1.1.date : $0.0 < $1.0 }   // by time; same second keeps the log's own order
        log.events = found.map { $0.1 }
        return log
    }

    /// One line, or nil if it is not a sleep, wake or dark wake that we fully understand ("Wake Requests" lines are not wakes).
    static func parseLine(_ line: String) -> PowerEvent? {
        guard let (date, rest) = stamped(line) else { return nil }
        let word = rest.prefix { $0.isLetter }
        let kind: PowerEventKind
        let expected: String
        switch word {
        case "Sleep": kind = .sleep; expected = "Entering Sleep state"
        case "Wake": kind = .wake; expected = "Wake from"
        case "DarkWake": kind = .darkWake; expected = "DarkWake from"
        default: return nil
        }
        let message = rest.dropFirst(word.count).drop { $0 == " " || $0 == "\t" }
        guard message.hasPrefix(expected) else { return nil }
        let text = String(message)
        var reason = "", cause = ""
        if kind == .sleep, let r = text.range(of: "due to '"), let end = text[r.upperBound...].firstIndex(of: "'") {
            reason = plainText(String(text[r.upperBound..<end]))
        }
        if kind != .sleep, let r = text.range(of: "due to ") {
            var c = text[r.upperBound...]
            if let u = c.range(of: " Using ") { c = c[..<u.lowerBound] }
            cause = plainText(String(c.prefix(300))).trimmingCharacters(in: .whitespaces)
        }
        return PowerEvent(date: date, kind: kind, percent: percent(in: text), onAC: onAC(in: text), reason: reason, cause: cause)
    }

    /// The time stamp at the start of a log line ("2026-10-22 13:14:25 +0300 ") and the rest of the line.
    private static func stamped(_ line: String) -> (Date, String)? {
        let u = Array(line.utf8)
        guard u.count > 28, u[4] == 45, u[7] == 45, u[10] == 32, u[13] == 58, u[16] == 58, u[19] == 32, u[25] == 32,
              let date = formatter.date(from: String(decoding: u[0..<25], as: UTF8.self)) else { return nil }
        return (date, String(decoding: u[26...], as: UTF8.self))
    }

    /// One "Assertions" line: which process created or released what.
    struct AssertionLine: Equatable {
        var date: Date
        var pid: Int32 = 0
        var verb: String           // Created, Released or TimedOut
        var process: String
        var type: String           // PreventUserIdleSystemSleep, MaintenanceWake, ...
        var held: TimeInterval?    // on a Released or TimedOut line: how long it was held
        var id: String
    }

    /// `PID 52374(AddressBookSourceSync) Released PreventUserIdleSystemSleep "Address Book Source Sync" 00:30:55  id:0x0x10000a415 [...]`.
    /// nil for a summary line or anything else we do not fully understand.
    static func parseAssertion(_ line: String) -> AssertionLine? {
        guard let (date, rest) = stamped(line), rest.hasPrefix("Assertions") else { return nil }
        let msg = rest.dropFirst("Assertions".count).drop { $0 == " " || $0 == "\t" }
        guard msg.hasPrefix("PID ") else { return nil }
        let afterPID = msg.dropFirst(4)
        let digits = afterPID.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count < 10, afterPID.dropFirst(digits.count).first == "(" else { return nil }
        let body = afterPID.dropFirst(digits.count + 1)
        var found: (range: Range<Substring.Index>, verb: String)?
        for verb in ["Created", "Released", "TimedOut"] {
            if let r = body.range(of: ") \(verb) "), found.map({ r.lowerBound < $0.range.lowerBound }) ?? true { found = (r, verb) }
        }
        guard let (r, verb) = found else { return nil }
        let process = plainText(String(body[..<r.lowerBound])).trimmingCharacters(in: .whitespaces)
        guard !process.isEmpty, process.count <= 200 else { return nil }
        let after = body[r.upperBound...]
        let type = String(after.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) })
        guard !type.isEmpty, let idRange = after.range(of: " id:", options: .backwards) else { return nil }
        let id = String(after[idRange.upperBound...].prefix { !$0.isWhitespace })
        guard !id.isEmpty else { return nil }
        let lastToken = after[..<idRange.lowerBound].split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init) ?? ""
        return AssertionLine(date: date, pid: Int32(digits) ?? 0, verb: verb, process: process, type: type, held: verb == "Created" ? nil : duration(lastToken), id: id)
    }

    /// "00:30:55" -> 1855 seconds. Hours may be more than 24; anything else is refused.
    static func duration(_ s: String) -> TimeInterval? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.count <= 6 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let h = Int(parts[0]), let m = Int(parts[1]), let sec = Int(parts[2]), m < 60, sec < 60 else { return nil }
        return TimeInterval(h * 3600 + m * 60 + sec)
    }

    /// "(Charge:67%)" -> 67. Anything not 0...100 is refused.
    static func percent(in text: String) -> Int? {
        guard let r = text.range(of: "Charge:") else { return nil }
        let digits = text[r.upperBound...].drop { $0 == " " }.prefix { $0.isNumber && $0.isASCII }
        guard let v = Int(digits), (0...100).contains(v) else { return nil }
        return v
    }

    /// "Using AC" -> true, "Using BATT" or "Using Batt" -> false, anything else -> nil.
    static func onAC(in text: String) -> Bool? {
        guard let r = text.range(of: "Using ") else { return nil }
        let word = text[r.upperBound...].prefix { $0.isLetter }.uppercased()
        return word == "AC" ? true : (word == "BATT" ? false : nil)
    }
}

// MARK: analysis (no hardware: tested on events)

enum PowerAnalysis {
    /// The reason a sleep started, in words a person uses; nil for one we do not know (it is then not shown, not guessed).
    static func startReason(_ raw: String) -> String? {
        let r = raw.lowercased()
        if r.contains("clamshell") { return trkey("Lid closed") }
        if r.contains("idle") { return trkey("Idle") }
        if r.contains("software") { return trkey("Chosen from the menu") }
        if r.contains("power button") { return trkey("Power button") }
        if r.contains("low battery") { return trkey("Battery low") }
        return nil
    }

    /// What woke the Mac fully, from the "due to" text of a Wake line; nil for one we do not know.
    static func wakeReason(_ raw: String) -> String? {
        let words = raw.lowercased().split(whereSeparator: { $0 == " " || $0 == "/" || $0 == "." }).map(String.init)
        if words.contains("lid") { return trkey("Lid opened") }
        let r = raw.lowercased()
        if r.contains("pwrbtn") || r.contains("power button") { return trkey("Power button") }
        if r.contains("hid activity") || r.contains("useractivity") || r.contains("keyboard") { return trkey("Keyboard or trackpad") }
        if r.contains("usb") { return trkey("USB device") }
        return nil
    }

    /// Why a sleeping Mac woke by itself for a moment, from the "due to" text of a DarkWake line, as a key.
    static func darkWakeCause(_ raw: String) -> String {
        let r = raw.lowercased()
        if r.contains("sleepservice") { return trkey("Scheduled tasks") }
        if r.contains("maintenance") { return trkey("Maintenance") }
        if r.contains("wifi") || r.contains("wlan") || r.contains("bluetooth") || r.contains("network") || r.contains("arp") { return trkey("Network or Bluetooth") }
        if r.contains("usb") { return trkey("USB device") }
        return trkey("Other")
    }

    /// Turns events into sessions. `now` closes the session that is still going (the Mac is awake, or in a dark wake, as this runs).
    static func sessions(from events: [PowerEvent], now: (date: Date, percent: Int, onAC: Bool)?) -> [PowerSession] {
        var done: [PowerSession] = []
        var cur: PowerSession?
        var darkSince: Date?

        func close(_ s: inout PowerSession?, at e: PowerEvent) {
            guard var c = s else { return }
            c.end = max(e.date, c.start)
            c.endPercent = e.percent
            c.endOnAC = e.onAC
            done.append(c)
            s = nil
        }
        func open(_ state: PowerState, at e: PowerEvent, beforeLog: Bool = false) -> PowerSession {
            PowerSession(id: 0, state: state, start: e.date, end: e.date, startPercent: e.percent, endPercent: nil, startOnAC: e.onAC, endOnAC: nil,
                         startedBy: nil, beginsBeforeLog: beforeLog)
        }

        for e in events {
            switch e.kind {
            case .wake:
                if let d = darkSince, cur != nil { cur!.briefWakeSeconds += max(e.date.timeIntervalSince(d), 0) }   // woke fully from a dark wake
                darkSince = nil
                close(&cur, at: e)
                cur = open(.awake, at: e)
                cur?.startedBy = wakeReason(e.cause)
            case .sleep:
                if let d = darkSince {                                  // a dark wake going back to sleep: still the same asleep session
                    cur?.briefWakeSeconds += max(e.date.timeIntervalSince(d), 0)
                    darkSince = nil
                } else if cur?.state == .awake {
                    close(&cur, at: e)
                    cur = open(.asleep, at: e)
                    cur?.startedBy = startReason(e.reason)
                } else if cur == nil {                                  // the log begins with a sleep: how long it has lasted is unknown
                    cur = open(.asleep, at: e, beforeLog: true)
                    cur?.startedBy = startReason(e.reason)
                }                                                       // a second sleep line while asleep: nothing new
            case .darkWake:
                if cur == nil { cur = open(.asleep, at: e, beforeLog: true) }
                if cur?.state == .asleep && darkSince == nil {
                    cur!.briefWakes += 1
                    cur!.wakeCauses[darkWakeCause(e.cause), default: 0] += 1
                    darkSince = e.date
                }
            }
        }
        if var c = cur, let n = now, n.date > c.start {
            if let d = darkSince { c.briefWakeSeconds += max(n.date.timeIntervalSince(d), 0) }
            c.end = n.date
            c.endPercent = n.percent
            c.endOnAC = n.onAC
            c.ongoing = true
            done.append(c)
        }
        return done.enumerated().map { var s = $0.element; s.id = $0.offset; return s }
    }

    /// The sessions of one kind that can be measured, added up. nil if there is none.
    static func summary(_ sessions: [PowerSession], state: PowerState) -> DrainSummary? {
        let usable = sessions.filter { $0.state == state && $0.drainPerHour != nil }
        guard !usable.isEmpty else { return nil }
        return DrainSummary(state: state, sessions: usable.count, hours: usable.reduce(0) { $0 + $1.hours },
                            points: usable.reduce(0) { $0 + ($1.points ?? 0) }, briefWakes: usable.reduce(0) { $0 + $1.briefWakes },
                            briefWakeSeconds: usable.reduce(0) { $0 + $1.briefWakeSeconds })
    }

    /// Fills in what happened inside each session: for an awake one, who kept the Mac from sleeping by itself and (from this app's
    /// own usage record) which apps used the processor and which were in front; for an asleep one, which processes it woke up for.
    static func details(_ sessions: [PowerSession], holds: [PowerHold], activity: [PowerActivity], usage: [UsageBucket]) -> [PowerSession] {
        var byProcess: [String: [(Date, Date)]] = [:]                  // each process's holds, merged so two at once count once
        for h in holds where h.end > h.start { byProcess[h.process, default: []].append((h.start, h.end)) }
        let merged = byProcess.mapValues { list -> [(Date, Date)] in
            var out: [(Date, Date)] = []
            for iv in list.sorted(by: { $0.0 < $1.0 }) {
                if let last = out.last, iv.0 <= last.1 { out[out.count - 1].1 = max(last.1, iv.1) } else { out.append(iv) }
            }
            return out
        }
        let acts = activity.sorted { $0.date < $1.date }
        let slice = Double(UsageLog.sliceSeconds)
        return sessions.map { s in
            var s = s
            if s.state == .awake {
                var kept: [String: Double] = [:]
                for (process, list) in merged {
                    let secs = list.reduce(0.0) { $0 + max(0, min($1.1, s.end).timeIntervalSince(max($1.0, s.start))) }
                    if secs >= 120 { kept[process] = secs }
                }
                s.keptAwake = top(kept, 4)
                var cpu: [String: Double] = [:], front: [String: Double] = [:]
                for b in usage {
                    let from = Date(timeIntervalSince1970: Double(b.t)), to = from.addingTimeInterval(slice)
                    let share = max(0, min(to, s.end).timeIntervalSince(max(from, s.start))) / slice    // the part of the slice inside the session
                    guard share > 0 else { continue }
                    for (k, v) in b.c { cpu[k, default: 0] += Double(v) * share }
                    for (k, v) in b.f { front[k, default: 0] += Double(v) * share }
                }
                s.busiest = top(cpu.filter { $0.value >= 30 }, 4)
                s.inFront = top(front.filter { $0.value >= 60 }, 3)
            } else {
                var count: [String: Double] = [:]
                var lo = 0, hi = acts.count                             // the first activity at or after the start (binary search)
                while lo < hi { let mid = (lo + hi) / 2; if acts[mid].date < s.start { lo = mid + 1 } else { hi = mid } }
                for a in acts[lo...] { if a.date > s.end { break }; count[a.process, default: 0] += 1 }
                s.wokenBy = top(count, 4)
            }
            return s
        }
    }

    private static func top(_ d: [String: Double], _ n: Int) -> [NamedAmount] {
        d.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(n).map { NamedAmount(name: $0.key, amount: $0.value) }
    }

    static func history(events: [PowerEvent], now: (date: Date, percent: Int, onAC: Bool)?, logRead: Bool,
                        holds: [PowerHold] = [], activity: [PowerActivity] = [], usage: [UsageBucket] = []) -> PowerHistory {
        let all = details(sessions(from: events, now: now), holds: holds, activity: activity, usage: usage)
        let first = all.first?.start ?? .distantFuture
        return PowerHistory(sessions: all, usageRecorded: usage.contains { Double($0.t) + Double(UsageLog.sliceSeconds) > first.timeIntervalSince1970 },
                            awake: summary(all, state: .awake), asleep: summary(all, state: .asleep),
                            logRead: logRead, from: events.first?.date, to: events.last?.date)
    }

    /// Stands for every name that could not be checked (see `verifyNames`). Real names never contain a control character (they are cleaned).
    static let unverified = "\u{1}unverified"

    /// What can be learned about a running process now.
    struct ProcessFacts { var uid: UInt32; var start: UInt64; var path: String }

    /// Names in the power log are written by the programs themselves, and the log covers every account on this Mac, so a program of
    /// another account could call itself "coreaudiod". A name is kept only if it can be checked now: that process is still running,
    /// started before the line was written (so it is the same one, not a new process with a reused number), its program file has that
    /// name, and it is yours, macOS's (a file under /System, /usr, ...) or root's (which no other ordinary account can start). Every
    /// other name becomes `unverified` and is shown as "Other programs".
    static func verifyNames(_ log: PowerLog, me: UInt32, facts: (Int32) -> ProcessFacts?) -> PowerLog {
        var cache: [Int32: ProcessFacts?] = [:]
        func ok(_ name: String, _ pid: Int32, _ date: Date) -> Bool {
            guard pid > 0 else { return false }
            if cache[pid] == nil { cache[pid] = .some(facts(pid)) }
            guard let f = cache[pid] ?? nil, Double(f.start) <= date.timeIntervalSince1970 + 1 else { return false }
            let exe = (f.path as NSString).lastPathComponent
            guard !exe.isEmpty, exe == name || (name.count >= 15 && exe.hasPrefix(name)) else { return false }
            let macOS = ["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"].contains { f.path.hasPrefix($0) }
            return f.uid == me || f.uid == 0 || macOS
        }
        var out = log
        out.holds = log.holds.map { var h = $0; if !ok(h.process, h.pid, h.start) { h.process = unverified }; return h }
        out.activity = log.activity.map { var a = $0; if !ok(a.process, a.pid, a.date) { a.process = unverified }; return a }
        return out
    }

    /// A plain name for a macOS background process that often shows up in the power log; nil for any other (shown as it is).
    static func knownProcess(_ name: String) -> String? {
        switch name {
        case "AddressBookSourceSync": return trkey("Contacts sync")
        case "mDNSResponder": return trkey("Network discovery")
        case "apsd": return trkey("Push notifications")
        case "dasd": return trkey("Scheduled system tasks")
        case "cloudd", "bird": return trkey("iCloud")
        case "backupd", "backupd-helper": return trkey("Time Machine")
        case "coreaudiod": return trkey("Sound playing")
        case "softwareupdated": return trkey("Software Update")
        case "sharingd": return trkey("AirDrop and Handoff")
        case "bluetoothd": return trkey("Bluetooth")
        case "nsurlsessiond": return trkey("Background downloads")
        case "photoanalysisd", "mediaanalysisd": return trkey("Photos analysis")
        case "mds", "mds_stores", "mdworker", "mdworker_shared": return trkey("Spotlight indexing")
        case "WindowServer": return trkey("Display")
        default: return nil
        }
    }
}

// MARK: reading (the system's own log; nothing is kept)

enum PowerHistoryReader {
    /// The battery now (percentage and whether on AC), from the public power API; nil on a Mac without a battery.
    static func currentCharge() -> (percent: Int, onAC: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let pct = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            return (pct, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    /// Runs `pmset -g log` (about 2 seconds and 6 MB for a week), so call it from a background queue.
    static func read(now: Date = Date()) -> PowerHistory {
        let r = ToolRunner.run("/usr/bin/pmset", ["-g", "log"], timeout: 30)
        let current = currentCharge().map { (date: now, percent: $0.percent, onAC: $0.onAC) }
        let log = PowerAnalysis.verifyNames(PowerLogParser.parseLog(r.output, now: now), me: getuid()) { pid in
            guard let s = ProcTable.sample(pid, wantCPU: false) else { return nil }
            return PowerAnalysis.ProcessFacts(uid: s.uid, start: s.start, path: ProcTable.path(pid))
        }
        let usage = UsageLog.load(since: log.events.first?.date ?? now.addingTimeInterval(-Double(UsageLog.keepDays) * 86_400))
        return PowerAnalysis.history(events: log.events, now: current, logRead: !r.timedOut && r.status == 0 && !r.output.isEmpty,
                                     holds: log.holds, activity: log.activity, usage: usage)
    }
}
