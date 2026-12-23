import Foundation

// Which apps used the processor, and which app was in front, in 10-minute slices. It is what the Battery tab shows inside a
// session ("what was working, and how hard"). The engine already samples every process every 5 seconds, so this costs nothing
// extra to collect: it only adds up what the engine has measured.
//
// Kept only on this Mac (~/Library/Application Support/BGOptimizer/usage.jsonl, private to you: 600), for 8 days, then dropped.
// Recorded only while the app is switched on. Settings > "Remember which apps were busy" switches it off and deletes the file.
// Names are app names (helpers count as their app), never window titles, documents or anything typed.

/// One 10-minute slice: CPU seconds per app (100% of one core for a minute = 60), seconds in front per app, and the energy
/// macOS counted for each app's processes, in joules (mostly processor work; the screen is not in it).
struct UsageBucket: Codable, Equatable {
    var t: Int                  // start of the slice, seconds since 1970
    var c: [String: Int]        // CPU seconds per app
    var f: [String: Int]        // seconds in front per app
    var e: [String: Int] = [:]  // joules per app (1.7.0 and later; older lines have none)

    init(t: Int, c: [String: Int], f: [String: Int], e: [String: Int] = [:]) { self.t = t; self.c = c; self.f = f; self.e = e }

    init(from decoder: Decoder) throws {
        let k = try decoder.container(keyedBy: CodingKeys.self)
        t = try k.decode(Int.self, forKey: .t)
        c = try k.decode([String: Int].self, forKey: .c)
        f = try k.decode([String: Int].self, forKey: .f)
        e = try k.decodeIfPresent([String: Int].self, forKey: .e) ?? [:]
    }
}

final class UsageLog {
    static let sliceSeconds = 600
    static let keepDays = 8
    private static let maxCPUNames = 8      // per slice: the busiest few say enough, and keep the file small
    private static let maxFrontNames = 4

    /// The state folder; tests (never the real app) can point it elsewhere with BGOPT_STATE_DIR so they never touch the real file.
    static var fileURL: URL {
        let dir = testFolderOverride("BGOPT_STATE_DIR").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BGOptimizer")
        return dir.appendingPathComponent("usage.jsonl")
    }

    private let url: URL
    private var slice: Int?
    private var cpu: [String: Double] = [:]
    private var front: [String: Double] = [:]
    private var energy: [String: Double] = [:]
    private var prunedAt = Date.distantPast

    init(url: URL = UsageLog.fileURL) { self.url = url }

    /// Add one sample. Not thread-safe: the engine calls it from its own queue only.
    func add(cpu sample: [String: Double], front name: String?, seconds: Double, energy joules: [String: Double] = [:], now: Date = Date()) {
        guard seconds > 0, seconds < 120 else { return }        // a sample after a sleep would count the whole night
        let s = Int(now.timeIntervalSince1970) / Self.sliceSeconds * Self.sliceSeconds
        if let cur = slice, cur != s { flush() }
        slice = s
        for (app, secs) in sample where secs > 0 { cpu[Self.clean(app), default: 0] += secs }
        if let n = name, !n.isEmpty { front[Self.clean(n), default: 0] += seconds }
        for (app, j) in joules where j > 0 && j < 1_000_000 { energy[Self.clean(app), default: 0] += j }
    }

    /// Write the slice in progress (at the end of a slice, when the app stops or quits).
    func flush() {
        defer { slice = nil; cpu = [:]; front = [:]; energy = [:] }
        guard let t = slice else { return }
        let c = Self.top(cpu, Self.maxCPUNames, atLeast: 1)
        let f = Self.top(front, Self.maxFrontNames, atLeast: 5)
        let e = Self.top(energy, Self.maxCPUNames, atLeast: 1)
        guard !c.isEmpty || !f.isEmpty || !e.isEmpty, var line = try? JSONEncoder().encode(UsageBucket(t: t, c: c, f: f, e: e)) else { return }
        line.append(10)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        PrivateFile.append(line, to: url)          // never through a link put in its place
        if Date().timeIntervalSince(prunedAt) > 6 * 3600 { prune(); prunedAt = Date() }
    }

    /// Forget the slice in progress (recording was switched off).
    func discard() { slice = nil; cpu = [:]; front = [:]; energy = [:] }

    /// Drop slices older than 8 days.
    private func prune(now: Date = Date()) {
        let keep = Self.load(url: url, since: now.addingTimeInterval(-Double(Self.keepDays) * 86_400))
        let data = keep.compactMap { try? JSONEncoder().encode($0) }.reduce(into: Data()) { $0.append($1); $0.append(10) }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Slices that start at or after `since`, oldest first. A damaged line is skipped, not guessed. The file is not trusted: another
    /// program of yours could have written it, so a time outside 1970 to tomorrow is refused, names are cleaned again, and amounts
    /// are kept within what a slice can hold.
    static func load(url: URL = UsageLog.fileURL, since: Date = .distantPast, now: Date = Date()) -> [UsageBucket] {
        guard let data = PrivateFile.read(url) else { return [] }
        let from = Int(max(since.timeIntervalSince1970, 0)), latest = Int(now.timeIntervalSince1970) + 86_400
        let decoder = JSONDecoder()
        func tidy(_ d: [String: Int]) -> [String: Int] {
            var out: [String: Int] = [:]
            for (k, v) in d.prefix(64) { let n = clean(k); if !n.isEmpty { out[n] = min(max(v, 0), 100 * sliceSeconds) } }
            return out
        }
        return data.split(separator: 10).compactMap { try? decoder.decode(UsageBucket.self, from: Data($0)) }
            .filter { $0.t >= 0 && $0.t <= latest && $0.t >= from - sliceSeconds }
            .map { UsageBucket(t: $0.t, c: tidy($0.c), f: tidy($0.f), e: tidy($0.e)) }
            .sorted { $0.t < $1.t }
    }

    /// Delete everything kept (Settings switch turned off).
    static func clear(url: URL = UsageLog.fileURL) { try? FileManager.default.removeItem(at: url) }

    static func clean(_ name: String) -> String {
        let t = plainText(name).trimmingCharacters(in: .whitespaces)
        return t.count > 80 ? String(t.prefix(80)) : t
    }

    private static func top(_ d: [String: Double], _ n: Int, atLeast min: Double) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: d.filter { $0.value >= min }.sorted { $0.value > $1.value }.prefix(n).map { ($0.key, Int($0.value.rounded())) })
    }
}
