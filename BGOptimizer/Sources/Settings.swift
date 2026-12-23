import Foundation

let enabledKey = "enabled"

/// What you can change in the Settings window. Saved in UserDefaults.
struct Settings: Codable, Equatable {
    var threshold = 50.0            // % of one core
    var sustainSeconds = 60         // how long a job must stay busy before it is slowed
    var protectedApps: [String] = []
    var observeOnly = false          // report what would be slowed, change nothing
    var language: AppLanguage = .system
    /// Allow the few changes that ask for your administrator password (remove a driver, switch a daemon). NEVER saved: it is off every
    /// time the app starts, so another program of yours cannot switch it on behind your back by editing the preferences.
    var adminActions = false

    /// What is saved. `adminActions` is left out on purpose (see above).
    enum CodingKeys: String, CodingKey {
        case threshold, sustainSeconds, protectedApps, observeOnly, language, boost, boostApps, slowLocalAI, recordUsage
        case stricterOnBattery, drainAlerts, backgroundApps
    }
    var boost = true                 // Game & AI mode
    var boostApps: [TrustedApp] = [] // the apps that turn it on, bound to their code signature
    var slowLocalAI = false          // local AI hosts may be slowed in the background like other jobs
    var recordUsage = true           // remember which apps were busy (for the Battery tab's sessions)
    var stricterOnBattery = true     // on battery, slow jobs sooner
    var drainAlerts = true           // warn when the battery goes down fast
    var backgroundApps: [String] = []   // apps you want slowed whenever they are not in front

    init() {}

    /// Tolerant: a settings file saved by an older version (missing newer fields) keeps what it has and defaults the rest.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threshold = try c.decodeIfPresent(Double.self, forKey: .threshold) ?? 50
        sustainSeconds = try c.decodeIfPresent(Int.self, forKey: .sustainSeconds) ?? 60
        protectedApps = try c.decodeIfPresent([String].self, forKey: .protectedApps) ?? []
        observeOnly = try c.decodeIfPresent(Bool.self, forKey: .observeOnly) ?? false
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        boost = try c.decodeIfPresent(Bool.self, forKey: .boost) ?? true
        boostApps = try c.decodeIfPresent([TrustedApp].self, forKey: .boostApps) ?? []
        slowLocalAI = try c.decodeIfPresent(Bool.self, forKey: .slowLocalAI) ?? false
        recordUsage = try c.decodeIfPresent(Bool.self, forKey: .recordUsage) ?? true
        stricterOnBattery = try c.decodeIfPresent(Bool.self, forKey: .stricterOnBattery) ?? true
        drainAlerts = try c.decodeIfPresent(Bool.self, forKey: .drainAlerts) ?? true
        backgroundApps = try c.decodeIfPresent([String].self, forKey: .backgroundApps) ?? []
    }

    private static let key = "settings"

    static func load() -> Settings {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Settings.self, from: d) else { return Settings() }
        return s.clamped()
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    /// The lists are read from the preferences, which another program of yours could edit: a list of 200,000 names would make
    /// every 5-second pass of the engine take longer than 5 seconds. Each list keeps its first 200 entries of up to 200 characters.
    static let maxListEntries = 200

    static func tidyList(_ list: [String]) -> [String] {
        Array(list.map { plainText($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.count <= 200 }.prefix(maxListEntries))
    }

    func clamped() -> Settings {
        var s = self
        s.threshold = min(max(threshold, 20), 95)
        s.sustainSeconds = min(max(sustainSeconds, 30), 600)
        s.protectedApps = Self.tidyList(protectedApps)
        s.backgroundApps = Self.tidyList(backgroundApps)
        s.boostApps = Array(boostApps.prefix(Self.maxListEntries))
        return s
    }

    var config: Config {
        var c = Config()
        c.threshold = threshold
        c.sustain = max(1, Int((Double(sustainSeconds) / c.interval).rounded(.up)))
        c.dryRun = observeOnly
        c.boost = boost
        c.boostApps = boostApps
        c.allowAI = slowLocalAI
        c.recordUsage = recordUsage
        c.stricterOnBattery = stricterOnBattery
        c.drainAlerts = drainAlerts
        c.backgroundApps = Self.tidyList(backgroundApps).map { $0.lowercased() }
        c.boostApps = Array(boostApps.prefix(Self.maxListEntries))
        return c
    }
}
