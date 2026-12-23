import AppKit
import Combine
import SwiftUI

/// What the Activity window can ask for. The engine and the app decide again; these only carry out your request.
struct ActivityActions {
    var slow: (ActivityRow, Bool) -> Void       // job, you confirmed the warning
    var restore: (Int32) -> Void
    var protect: (String) -> Void
    var unprotect: (String) -> Void
    var clearLog: () -> Void
    var showMenu: (ActivityRow) -> Void         // opens the row's menu at the mouse
    var setStartup: (StartupItem, Bool) -> Void // switch a startup item of yours on or off for the next login
    var openLoginSettings: () -> Void           // System Settings > Login Items & Extensions
    var trashStorage: (StorageItem) -> Void     // move one item of the Storage tab to the Trash (you confirmed)
    var trashMany: ([StorageItem]) -> Void = { _ in }   // safe cleanup: several items to the Trash (you confirmed)
    var quitApp: (String) -> Void = { _ in }    // quit an app like Command-Q (its .app folder; you confirmed)
    var stopAgent: (AgentRef, Bool) -> Void = { _, _ in }   // switch an agent off for you; true = also stop it now (you confirmed)
    var revealStorage: (StorageItem) -> Void    // show it in Finder
    var removeDriver: (DriverItem) -> Void      // move a driver file to the backup folder, after you confirmed and gave your password
    var revealDriver: (DriverItem) -> Void      // show it in Finder
}

/// State of the Activity window. The engine feeds `rows`; the Mac's own status is read here every 5 seconds while the window is open.
final class ActivityModel: ObservableObject {
    enum Tab: Int { case processes, fans, battery, startup, storage, log, drivers, security }

    @Published var tab: Tab = .processes
    @Published var rows: [ActivityRow] = []
    @Published var ownCount = 0
    @Published var updated: Date?
    @Published var system: SystemStatus?
    @Published var logText = ""
    @Published var query = ""
    @Published var showLegend = false
    @Published var engineOn = false
    @Published var observeOnly = false
    @Published var language = ""        // changes when the app language changes, so the window redraws
    @Published var sortOrder = [KeyPathComparator(\ActivityRow.cpu, order: .reverse)]
    @Published var onlyActive = false   // hide jobs under 1% CPU
    @Published var pending: ActivityRow?        // a job waiting for your confirmation before it is slowed
    @Published var askClearLog = false
    @Published var startup: [StartupItem] = []
    @Published var startupLoading = false
    @Published var startupSort = [KeyPathComparator(\StartupItem.kindRank), KeyPathComparator(\StartupItem.name)]
    @Published var thermal: ThermalReadout?     // nil until the first read of the Fans tab
    @Published var showAllSensors = false       // list every sensor, not only the hottest of each group
    @Published var power: PowerHistory?         // nil until the power log has been read
    @Published var powerLoading = false
    @Published var security: SecurityReport?    // nil until the Security tab has been read
    @Published var securityLoading = false
    @Published var showAllSigned = false        // list every app and program, not only the ones worth a look
    @Published var openSessions: Set<Double> = []   // Battery sessions showing their details (by start time, which survives a refresh)
    @Published var boost: Boost?                // Game & AI mode, while it is on
    @Published var drivers: [DriverItem] = []
    @Published var driversLoading = false
    @Published var driversReadFailed = false    // macOS did not list the system extensions, so the list may be incomplete
    @Published var driversSort = [KeyPathComparator(\DriverItem.statusRank), KeyPathComparator(\DriverItem.name)]
    @Published var openBanners: Set<Tab> = []   // tabs whose explanation is expanded (it starts as one line)
    @Published var storage: [StorageItem] = []
    @Published var storageLoading = false
    @Published var storageSort = [KeyPathComparator(\StorageItem.sortBytes, order: .reverse)]
    @Published var hideSmall = true             // hide caches and logs under 1 MB (leftovers are always shown)
    @Published var adminActions = false          // Settings > Administrator actions
    @Published var pendingDriverRemoval: DriverItem?   // a driver waiting for your confirmation before it is moved away
    @Published var pendingTrash: StorageItem?   // an item waiting for your confirmation before it goes to the Trash
    @Published var pendingQuit: String?         // an app (its .app folder) waiting for your confirmation before it is asked to quit
    @Published var pendingAgentOff: AgentRef?   // an agent that restarts its app, waiting for your choice before it is switched off
    @Published var showCleanup = false          // the safe-cleanup sheet
    @Published var cleanupKinds: Set<Int> = []  // the groups ticked in it (StorageKind raw values)
    @Published var notice: String?              // result of your last action, shown for a few seconds
    @Published var noticeIsError = false
    private var noticeToken = UUID()

    var logProvider: () -> String = { "" }
    private var timer: Timer?
    var isRefreshing: Bool { timer != nil }
    private let reader = SystemReader()
    private let queue = DispatchQueue(label: "bgopt.system")
    private let thermalQueue = DispatchQueue(label: "bgopt.thermal")
    private let powerQueue = DispatchQueue(label: "bgopt.power")
    private var powerToken = UUID()
    private lazy var thermalReader = ThermalReader()    // only used on thermalQueue; opens the SMC the first time the Fans tab is shown

    init() {}

    /// For snapshots only.
    init(rows: [ActivityRow], system: SystemStatus, engineOn: Bool, tab: Tab = .processes, log: String = "", startup: [StartupItem] = [],
         storage: [StorageItem] = [], drivers: [DriverItem] = [], thermal: ThermalReadout? = nil, power: PowerHistory? = nil,
         boost: Boost? = nil, openSessions: Set<Double> = [], security: SecurityReport? = nil) {
        self.security = security
        self.boost = boost
        self.openSessions = openSessions
        self.thermal = thermal
        self.power = power
        self.startup = startup
        self.storage = storage
        self.drivers = drivers
        self.rows = rows
        self.ownCount = 312
        self.updated = Date()
        self.system = system
        self.engineOn = engineOn
        self.tab = tab
        self.logText = log
    }

    var filtered: [ActivityRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var list = rows
        if !q.isEmpty { list = list.filter { $0.name.lowercased().contains(q) } }
        if onlyActive { list = list.filter { $0.cpu >= 1 || $0.status == .slowed } }
        return list.sorted(using: sortOrder)
    }

    func showNotice(_ text: String, error: Bool) {
        notice = text
        noticeIsError = error
        let token = UUID()
        noticeToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.noticeToken == token { self?.notice = nil }
        }
    }

    func start() {
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh() }   // the first CPU reading needs two samples
        timer?.invalidate()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        queue.async {
            let s = self.reader.read()
            DispatchQueue.main.async { self.system = s }
        }
        if tab == .log { logText = logProvider() }
        if tab == .fans { refreshThermal() }
    }

    /// Fans and temperatures are read only while their tab is showing (a few milliseconds), so nothing is polled otherwise.
    func refreshThermal() {
        thermalQueue.async {
            let r = self.thermalReader.read()
            DispatchQueue.main.async { self.thermal = r }
        }
    }

    /// Reading the power log takes a couple of seconds (pmset), so it runs in the background and only when the tab is opened or Refresh is pressed.
    func refreshPower() {
        let token = UUID()
        powerToken = token
        powerLoading = true
        powerQueue.async {
            let history = PowerHistoryReader.read()
            DispatchQueue.main.async {
                guard self.powerToken == token else { return }          // a newer read is on its way
                self.power = history
                self.powerLoading = false
            }
        }
    }

    func toggleSession(_ s: PowerSession) {
        let key = s.start.timeIntervalSince1970
        if openSessions.contains(key) { openSessions.remove(key) } else { openSessions.insert(key) }
    }

    func toggleBanner(_ t: Tab) {
        if openBanners.contains(t) { openBanners.remove(t) } else { openBanners.insert(t) }
    }

    func select(_ t: Tab) {
        tab = t
        if t == .log { logText = logProvider() }
        if t == .fans { refreshThermal() }
        if t == .battery { refreshPower() }
        if t == .startup { refreshStartup() }
        if t == .storage { refreshStorage() }
        if t == .drivers { refreshDrivers() }
        if t == .security { refreshSecurity() }
    }

    private let securityQueue = DispatchQueue(label: "bgopt.security")
    private var securityToken = UUID()

    /// Reading the Security tab takes a few seconds (every app's signature is checked), so it runs in the background, when the tab
    /// is opened or Refresh is pressed.
    func refreshSecurity() {
        let token = UUID()
        securityToken = token
        securityLoading = true
        securityQueue.async {
            let report = SecurityReport.read()
            DispatchQueue.main.async {
                guard self.securityToken == token else { return }
                self.security = report
                self.securityLoading = false
            }
        }
    }

    private let driversQueue = DispatchQueue(label: "bgopt.drivers")
    private var driversToken = UUID()

    /// Reading the drivers takes a second or two (systemextensionsctl), so it runs in the background and only when the tab is opened or Refresh is pressed.
    func refreshDrivers() {
        let token = UUID()
        driversToken = token
        driversLoading = true
        driversQueue.async {
            let read = DriverScanner.read()
            DispatchQueue.main.async {
                guard self.driversToken == token else { return }        // a newer read is on its way
                self.drivers = read.items
                self.driversReadFailed = !read.extensionsRead
                self.driversLoading = false
            }
        }
    }

    var filteredDrivers: [DriverItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? drivers : drivers.filter { $0.name.lowercased().contains(q) || $0.identifier.lowercased().contains(q) }
        return list.sorted(using: driversSort)
    }

    private let startupQueue = DispatchQueue(label: "bgopt.startup")

    /// Reading the startup list takes a few seconds (sfltool), so it runs in the background and only when asked for.
    func refreshStartup() {
        startupLoading = true
        startupQueue.async {
            let items = StartupReader.read()
            DispatchQueue.main.async { self.startup = items; self.startupLoading = false }
        }
    }

    private let storageQueue = DispatchQueue(label: "bgopt.storage")
    private var storageToken = UUID()

    /// Looking through the Library takes a few seconds, so it runs in the background and only when the tab is opened or Refresh is pressed.
    func refreshStorage() {
        let token = UUID()
        storageToken = token
        storageLoading = true
        storageQueue.async {
            let items = StorageScanner.scan(ctx: StorageScanner.currentContext())
            DispatchQueue.main.async {
                guard self.storageToken == token else { return }       // a newer read is on its way
                self.storage = items
                self.storageLoading = false
            }
        }
    }

    var filteredStorage: [StorageItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var list = storage
        if !q.isEmpty { list = list.filter { $0.name.lowercased().contains(q) } }
        if hideSmall { list = list.filter { $0.kind == .leftover || ($0.bytes ?? 0) >= 1_000_000 } }
        return list.sorted(using: storageSort)
    }

    /// Show a switch's new position at once, before the slower re-read finishes.
    func setStartupEnabled(_ id: String, _ on: Bool) {
        if let i = startup.firstIndex(where: { $0.id == id }) { startup[i].enabled = on }
    }

    var filteredStartup: [StartupItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? startup : startup.filter { $0.name.lowercased().contains(q) || $0.label.lowercased().contains(q) }
        return list.sorted(using: startupSort)
    }
}

// MARK: - pieces

private struct StatusChip: View {
    let status: JobStatus

    private var look: (icon: String, label: String, bg: Color, ink: Color) {
        switch status {
        case .slowed: return ("arrow.down", trkey("Slowed"), .slowBg, .slowInk)
        case .watching: return ("clock", trkey("Watching"), .neuBg, .neuInk)
        case .wouldSlow: return ("eye", trkey("Would slow"), .slowBg, .slowInk)
        case .leftAlone: return ("minus.circle", trkey("Skipped"), .neuBg, .neuInk)
        case .protected_: return ("lock", trkey("Protected"), .protBg, .protInk)
        case .normal: return ("checkmark", trkey("Normal job"), .neuBg, .neuInk)
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: look.icon).font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
            Text(tr(look.label)).font(.caption.bold())
        }
        .foregroundStyle(look.ink)
        .padding(.horizontal, 9).padding(.vertical, 2)
        .background(Capsule().fill(look.bg))
    }
}

private extension View {
    /// A Table fills the room under its last row with empty striped rows, which look like rows that failed to load. With few rows
    /// the stripes are off; once the rows fill the window they are back, because they help the eye follow a wide row.
    @ViewBuilder func stripesOnlyWhenFull(_ rows: Int) -> some View {
        if #available(macOS 14.0, *) { alternatingRowBackgrounds(rows < 12 ? .disabled : .enabled) } else { self }
    }
}

private enum Level { case ok, attention, alert }

private struct Tile: View {
    let title: String
    let value: String
    let caption: String
    var extra: String? = nil        // more detail, in the tooltip
    var level: Level = .ok
    var meter: Double? = nil        // 0...1: a thin bar under the value (how full or how busy)
    var stripValue: String? = nil   // what the one-line strip shows, if not the value (the battery adds the time left)

    fileprivate var glyph: (String, Color) {
        switch level {
        case .ok: return ("checkmark.circle", .calmInk)
        case .attention: return ("exclamationmark.triangle", .slowInk)
        case .alert: return ("exclamationmark.octagon", .warnInk)
        }
    }

    private var barColor: Color {
        switch level {
        case .ok: return Color.primary.opacity(0.45)
        case .attention: return .slowInk
        case .alert: return .warnInk
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased(with: L10n.locale)).font(.caption2.bold()).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 5) {
                Image(systemName: glyph.0).font(.callout).foregroundStyle(glyph.1).accessibilityHidden(true)
                Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            if let m = meter {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(nsColor: .quaternaryLabelColor))
                        Capsule().fill(barColor).frame(width: max(3, g.size.width * CGFloat(min(max(m, 0), 1))))
                    }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
        .help([caption, extra].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}

/// An explanation that takes one line until you ask for more: it teaches a tab once, and must not keep taking the table's room.
private struct InfoBanner<Trailing: View>: View {
    let summary: String
    let details: String
    let open: Bool
    let toggle: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Label(open ? details : summary, systemImage: "info.circle")       // the full text replaces the summary, so nothing is said twice
                .font(.callout).foregroundStyle(Color.neuInk).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(open ? tr("Less") : tr("More"), action: toggle)
                .buttonStyle(.link)
                .accessibilityLabel(open ? tr("Hide details") : tr("Show details"))
            trailing()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.neuBg))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
}

/// One reading of the status strip: a symbol (so the state is not only a colour), the name, the value; the details in the tooltip.
private struct StatusPill: View {
    let tile: Tile

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: tile.glyph.0).foregroundStyle(tile.glyph.1).accessibilityHidden(true)
            (Text(tile.title).foregroundColor(.secondary) + Text(" " + (tile.stripValue ?? tile.value)).bold())
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
        .help([tile.caption, tile.extra].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
        .accessibilityElement(children: .combine)
    }
}

private func duration(_ minutes: Int) -> String {
    minutes >= 60 ? tr("%d h %d min", minutes / 60, minutes % 60) : tr("%d min", minutes)
}

private func gb(_ v: Double) -> String { v >= 100 ? tr("%.0f GB", v) : tr("%.1f GB", v) }

/// Battery health words come from System Information in English; show ours when we know them.
private let knownHealth = [trkey("health.Good"), trkey("health.Normal"), trkey("health.Fair"), trkey("health.Poor"),
                           trkey("health.Check Battery"), trkey("health.Service Recommended"),
                           trkey("health.Replace Soon"), trkey("health.Replace Now")]

private func healthText(_ h: String) -> String {
    let key = "health." + h
    let t = L10n.string(key)
    return t == key ? h : t
}

// MARK: - window

struct ActivityView: View {
    @ObservedObject var model: ActivityModel
    let actions: ActivityActions

    /// Below this height the tiles would leave the table too little room (the window can be made about 600 x 440).
    private static let roomyHeight: CGFloat = 520

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                if model.tab == .processes && geo.size.height >= Self.roomyHeight { tiles.padding(.horizontal, 16).padding(.top, 14) }
                else { statusStrip.padding(.horizontal, 16).padding(.top, 12) }
                toolbar.padding(.horizontal, 16).padding(.vertical, 10)
                if let text = model.notice { noticeBar(text) }
                switch model.tab {
                case .processes: processes
                case .fans: fansView
                case .battery: batteryView
                case .startup: startupView
                case .drivers: driversView
                case .storage: storageView
                case .log: logView
                case .security: securityView
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .id(model.language)
        .confirmationDialog(tr("Slow down %@?", model.pending?.name ?? ""),
                            isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
                            titleVisibility: .visible, presenting: model.pending) { row in
            Button(tr("Slow down anyway"), role: .destructive) { actions.slow(row, true); model.pending = nil }
            Button(tr("Cancel"), role: .cancel) { model.pending = nil }
        } message: { row in
            Text(row.confirmText ?? "")
        }
        .confirmationDialog(tr("Move “%@” to the Trash?", model.pendingTrash?.name ?? ""),
                            isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.pendingTrash = nil } }),
                            titleVisibility: .visible, presenting: model.pendingTrash) { item in
            Button(tr("Move to Trash"), role: .destructive) { actions.trashStorage(item); model.pendingTrash = nil }
            Button(tr("Cancel"), role: .cancel) { model.pendingTrash = nil }
        } message: { item in
            Text(trashMessage(item))
        }
        .confirmationDialog(tr("Remove “%@”?", model.pendingDriverRemoval?.name ?? ""),
                            isPresented: Binding(get: { model.pendingDriverRemoval != nil }, set: { if !$0 { model.pendingDriverRemoval = nil } }),
                            titleVisibility: .visible, presenting: model.pendingDriverRemoval) { item in
            Button(tr("Remove (asks for your password)"), role: .destructive) { actions.removeDriver(item); model.pendingDriverRemoval = nil }
            Button(tr("Cancel"), role: .cancel) { model.pendingDriverRemoval = nil }
        } message: { item in
            Text(removeDriverMessage(item))
        }
        .confirmationDialog(tr("Quit “%@”?", appName(model.pendingQuit)),
                            isPresented: Binding(get: { model.pendingQuit != nil }, set: { if !$0 { model.pendingQuit = nil } }),
                            titleVisibility: .visible, presenting: model.pendingQuit) { bundle in
            Button(tr("Quit"), role: .destructive) { actions.quitApp(bundle); model.pendingQuit = nil }
            Button(tr("Cancel"), role: .cancel) { model.pendingQuit = nil }
        } message: { _ in
            Text(tr("It quits the way Command-Q does: it can ask you to save first. Nothing is forced, and you can open it again at any time."))
        }
        .confirmationDialog(tr("Stop “%@” from restarting itself?", model.pendingAgentOff?.name ?? ""),
                            isPresented: Binding(get: { model.pendingAgentOff != nil }, set: { if !$0 { model.pendingAgentOff = nil } }),
                            titleVisibility: .visible, presenting: model.pendingAgentOff) { agent in
            Button(tr("Switch off and stop it now"), role: .destructive) { actions.stopAgent(agent, true); model.pendingAgentOff = nil }
            if agent.fromStartupTab {
                Button(tr("Only from the next login")) { actions.stopAgent(agent, false); model.pendingAgentOff = nil }
            }
            Button(tr("Cancel"), role: .cancel) { model.pendingAgentOff = nil }
        } message: { agent in
            Text(tr("macOS starts it again whenever it is quit, because its startup agent “%@” asks to be kept running. Switching the agent off stops that for you only: nothing is deleted, the app still opens when you open it, and you can switch it back on in the Startup tab.", plainText(agent.label)))
        }
        .sheet(isPresented: $model.showCleanup) { cleanupSheet }
        .confirmationDialog(tr("Clear the activity log?"), isPresented: $model.askClearLog, titleVisibility: .visible) {
            Button(tr("Clear log"), role: .destructive) { actions.clearLog() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("All lines are deleted. This cannot be undone."))
        }
    }

    private func appName(_ bundle: String?) -> String {
        guard let b = bundle else { return "" }
        return AppControl.displayName(b)
    }

    private func noticeBar(_ text: String) -> some View {
        Label(text, systemImage: model.noticeIsError ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(model.noticeIsError ? Color.warnBg : Color.calmBg))
            .foregroundStyle(model.noticeIsError ? Color.warnInk : Color.calmInk)
            .padding(.horizontal, 16).padding(.bottom, 8)
            .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: tiles

    /// One row of compact tiles (two rows of three in a narrow window). The longer wording of each is in its tooltip.
    @ViewBuilder private var tiles: some View {
        if let s = model.system {
            let all = allTiles(s)
            let half = (all.count + 1) / 2
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) { ForEach(Array(all.enumerated()), id: \.offset) { _, t in t } }
                    .fixedSize(horizontal: false, vertical: true)       // all take the height of the tallest
                    .frame(minWidth: 128 * CGFloat(all.count))
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 8) { ForEach(Array(all.prefix(half).enumerated()), id: \.offset) { _, t in t } }
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .top, spacing: 8) { ForEach(Array(all.dropFirst(half).enumerated()), id: \.offset) { _, t in t } }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text(tr("Reading this Mac's status…")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    /// CPU, graphics (if macOS says), memory, thermal state, battery (if there is one), storage.
    private func allTiles(_ s: SystemStatus) -> [Tile] {
        var list = [Tile(title: tr("CPU load"), value: String(format: "%.0f%%", s.cpuLoad), caption: tr("across %d cores", s.cores),
                         level: s.cpuLoad >= 90 ? .attention : .ok, meter: s.cpuLoad / 100)]
        if let g = s.gpuLoad {
            list.append(Tile(title: tr("Graphics"), value: String(format: "%.0f%%", g), caption: g >= 80 ? tr("Working hard") : tr("Graphics chip"),
                             extra: tr("How busy the graphics chip is. Games and local AI models mostly use it."),
                             level: g >= 90 ? .attention : .ok, meter: g / 100))
        }
        list.append(Tile(title: tr("Memory"), value: tr(s.pressure.label), caption: tr("%@ of %@ in use", gb(s.memoryUsedGB), gb(s.memoryTotalGB)),
                         extra: s.pressure == .normal ? nil : tr("macOS is working to free memory"),
                         level: s.pressure == .normal ? .ok : (s.pressure == .elevated ? .attention : .alert),
                         meter: s.memoryTotalGB > 0 ? s.memoryUsedGB / s.memoryTotalGB : nil))
        list.append(thermalTile(s))
        if let b = s.battery { list.append(batteryTile(b, s)) }
        list.append(Tile(title: tr("Storage"), value: tr("%@ free", gb(s.storageFreeGB)), caption: tr("of %@", gb(s.storageTotalGB)),
                         level: s.storageFreeGB < 20 ? .attention : .ok,
                         meter: s.storageTotalGB > 0 ? 1 - s.storageFreeGB / s.storageTotalGB : nil))
        return list
    }

    /// The same readings in one line (two when the window is narrow), for when the tiles would push the table out of view.
    @ViewBuilder private var statusStrip: some View {
        if let s = model.system {
            let pills = allTiles(s)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { ForEach(Array(pills.enumerated()), id: \.offset) { _, t in StatusPill(tile: t) }; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 16) { ForEach(Array(pills.prefix(3).enumerated()), id: \.offset) { _, t in StatusPill(tile: t) }; Spacer(minLength: 0) }
                    HStack(spacing: 16) { ForEach(Array(pills.dropFirst(3).enumerated()), id: \.offset) { _, t in StatusPill(tile: t) }; Spacer(minLength: 0) }
                }
            }
        } else {
            Text(tr("Reading this Mac's status…")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func thermalTile(_ s: SystemStatus) -> Tile {
        let title = tr("Thermal state")
        switch s.thermal {
        case .nominal: return Tile(title: title, value: tr("Nominal"), caption: tr("Not throttled"))
        case .fair: return Tile(title: title, value: tr("Fair"), caption: tr("Slightly warm"), level: .attention)
        case .serious: return Tile(title: title, value: tr("Serious"), caption: tr("Hot: macOS is reducing performance"), level: .alert)
        case .critical: return Tile(title: title, value: tr("Critical"), caption: tr("Very hot: performance is cut hard"), level: .alert)
        @unknown default: return Tile(title: title, value: tr("Unknown"), caption: "")
        }
    }

    private func batteryTile(_ b: BatteryStatus, _ s: SystemStatus) -> Tile {
        let state: String
        if b.charging { state = b.minutesRemaining.map { tr("%@ to full", duration($0)) } ?? tr("Charging") }
        else if b.onAC { state = tr("Plugged in") }
        else { state = b.minutesRemaining.map { tr("%@ left", duration($0)) } ?? tr("On battery") }
        var more: [String] = []
        if s.lowPowerMode { more.append(tr("Low Power Mode on")) }
        if let h = healthLine(b) { more.append(h) }
        let low = !b.onAC && b.percent <= 20
        let poor = b.health.map { $0 != "Good" && $0 != "Normal" } ?? false
        let left = (!b.onAC && !b.charging) ? b.minutesRemaining.map { " · " + duration($0) } : nil
        return Tile(title: tr("Battery"), value: "\(b.percent)%", caption: state,
                    extra: more.isEmpty ? nil : more.joined(separator: "\n"), level: (low || poor) ? .attention : .ok, meter: Double(b.percent) / 100,
                    stripValue: "\(b.percent)%" + (left ?? ""))
    }

    /// "Health: Good, 85% of original capacity, 670 cycles", or nil if System Information has not said.
    private func healthLine(_ b: BatteryStatus) -> String? {
        guard let h = b.health else { return nil }
        return tr("Health: %@", healthText(h)) + (b.maxCapacity.map { tr(", %@ of original capacity", $0) } ?? "")
            + (b.cycles.map { tr(", %d cycles", $0) } ?? "")
    }

    // MARK: toolbar

    @ViewBuilder private var tabItems: some View {
        Text(tr("Processes")).tag(ActivityModel.Tab.processes)
        Text(tr("Fans")).tag(ActivityModel.Tab.fans)
        Text(tr("Battery")).tag(ActivityModel.Tab.battery)
        Text(tr("Startup")).tag(ActivityModel.Tab.startup)
        Text(tr("Drivers")).tag(ActivityModel.Tab.drivers)
        Text(tr("Storage")).tag(ActivityModel.Tab.storage)
        Text(tr("Security")).tag(ActivityModel.Tab.security)
        Text(tr("Log")).tag(ActivityModel.Tab.log)
    }

    private var tabSelection: Binding<ActivityModel.Tab> { Binding(get: { model.tab }, set: { model.select($0) }) }

    private var viewPicker: some View {
        Picker(tr("View"), selection: tabSelection) { tabItems }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()                    // its natural width, so it lines up with the content below instead of floating in a wider frame
    }

    /// The same choice as a pop-up menu, for a window too narrow for seven segments (more so in Ukrainian).
    private var viewMenu: some View {
        Picker(tr("View"), selection: tabSelection) { tabItems }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
    }

    /// The hide-idle switch and the filter. They go on a second line when the window is too narrow for everything on one.
    @ViewBuilder private var viewOptions: some View {
        if model.tab != .log && model.tab != .fans && model.tab != .battery && model.tab != .security {
            if model.tab == .processes { Toggle(tr("Hide idle processes"), isOn: $model.onlyActive).toggleStyle(.checkbox) }
            TextField(tr("Filter by name"), text: $model.query)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 110, maxWidth: 200)
                .accessibilityLabel(tr("Filter by name"))
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack { viewPicker; Spacer(); viewOptions }
            VStack(alignment: .leading, spacing: 8) {
                viewPicker
                HStack { Spacer(); viewOptions }
            }
            HStack { viewMenu; Spacer(); viewOptions }
            VStack(alignment: .leading, spacing: 8) {
                viewMenu
                HStack { Spacer(); viewOptions }
            }
        }
    }

    // MARK: processes

    private var banner: String? {
        if !model.engineOn { return tr("BG Optimizer is switched off, so jobs are not being watched. Switch it on in the menu-bar panel.") }
        if model.observeOnly { return tr("Observe only: nothing is being slowed. Jobs marked \"Would slow\" are what it would have changed.") }
        return nil
    }

    private var processes: some View {
        VStack(spacing: 0) {
            if let text = banner {
                Label(text, systemImage: "info.circle")
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.neuBg))
                    .foregroundStyle(Color.neuInk)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if let b = model.boost, model.engineOn { boostBanner(b) }
            if model.filtered.isEmpty {
                Text(emptyMessage).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.filtered, sortOrder: $model.sortOrder) {
                    TableColumn(tr("Process"), value: \.name) { row in
                        Text(row.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail).help(row.name)
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn(tr("CPU (of one core)"), value: \.cpu) { row in
                        HStack(spacing: 8) {
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(nsColor: .quaternaryLabelColor)).frame(width: 52, height: 6)
                                Capsule().fill(Color.secondary).frame(width: CGFloat(min(row.cpu, 100)) / 100 * 52, height: 6)
                            }
                            .accessibilityHidden(true)
                            Text(String(format: "%.0f%%", row.cpu)).monospacedDigit()
                        }
                    }
                    .width(min: 100, ideal: 110)
                    TableColumn(tr("Memory"), value: \.memBytes) { row in
                        Text(row.memBytes == 0 ? "—" : sizeText(Int64(row.memBytes))).monospacedDigit()
                    }
                    .width(min: 70, ideal: 85)
                    TableColumn(tr("Energy"), value: \.watts) { row in
                        Text(wattsText(row.watts)).monospacedDigit().foregroundStyle(row.watts >= 1 ? .primary : .secondary)
                            .help(row.pShare.map { tr("On the performance cores: %d%% of its processor time. The rest ran on the efficiency cores, which use less energy.", Int(($0 * 100).rounded())) } ?? "")
                    }
                    .width(min: 60, ideal: 70)
                    TableColumn(tr("Status"), value: \.statusRank) { row in StatusChip(status: row.status) }
                        .width(min: 105, ideal: 120)
                    TableColumn(tr("Details")) { row in
                        Text(row.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(row.detail)
                    }
                    TableColumn("") { row in actionMenu(row) }
                        .width(34)
                }
                .stripesOnlyWhenFull(model.filtered.count)
            }
            footer
        }
    }

    /// Watts as a person reads them: "—" for nothing measured, then 0.05 W, 0.4 W, 2.3 W.
    private func wattsText(_ w: Double) -> String {
        if w < 0.005 { return "—" }
        return tr("%@ W", String(format: w < 0.1 ? "%.2f" : "%.1f", locale: L10n.locale, w))
    }

    /// Game & AI mode is on: say why, and what it changes.
    private func boostBanner(_ b: Boost) -> some View {
        Label(tr("Game & AI mode: %@. Other background jobs are slowed sooner (over %d%% of a core for %d seconds); %@ itself is never slowed.",
                 tr("%@ is in front", b.name), Int(Config.boostThreshold), Config.boostSamples * 5, b.name),
              systemImage: "gamecontroller")
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.protBg))
            .foregroundStyle(Color.protInk)
            .padding(.horizontal, 16).padding(.bottom, 8)
    }

    /// The "…" button of a row. The menu itself is a native popup opened at the mouse (see AppDelegate.showRowMenu);
    /// a SwiftUI Menu inside a Table cell opened far away from the row.
    private func actionMenu(_ row: ActivityRow) -> some View {
        Button { actions.showMenu(row) } label: { Image(systemName: "ellipsis.circle") }
            .buttonStyle(.borderless)
            .accessibilityLabel(tr("Actions for %@", row.name))
            .help(tr("Actions for %@", row.name))
    }

    private var emptyMessage: String {
        if !model.query.trimmingCharacters(in: .whitespaces).isEmpty { return tr("No job matches that name.") }
        if !model.engineOn { return tr("Nothing to show while it is switched off.") }
        if model.updated == nil { return tr("Collecting the first sample (a few seconds)…") }
        return tr("Nothing is using much CPU right now.")
    }

    private var footer: some View {
        HStack {
            Text(model.engineOn
                 ? tr("Your processes: %d. Updated every 5 seconds. Click Energy to see what uses the battery; the … button can slow, quit or stop one.", model.ownCount)
                 : tr("Updated every 5 seconds while it is on."))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(tr("What do the statuses mean?")) { model.showLegend.toggle() }
                .buttonStyle(.link)
                .popover(isPresented: $model.showLegend) { legend }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 8) {
            legendRow(.slowed, tr("Running at low priority until it calms down or you open it."))
            legendRow(.watching, tr("Busy, but not for long enough yet."))
            legendRow(.wouldSlow, tr("Observe only: it would be slowed."))
            legendRow(.leftAlone, tr("Never slowed automatically: browsers, calls, audio, editors, the app in front, or anything keeping the Mac awake. You can still slow one yourself, after a warning."))
            legendRow(.protected_, tr("System, security, local AI, or an app on your list. Cannot be slowed, even by you."))
            legendRow(.normal, tr("Below the busy threshold."))
        }
        .padding(14)
        .frame(width: 460)
    }

    private func legendRow(_ s: JobStatus, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            StatusChip(status: s).frame(width: 110, alignment: .leading)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: startup

    private func kindChip(_ k: StartupKind) -> some View {
        let label: String
        switch k {
        case .userAgent: label = tr("Your agent")
        case .systemAgent: label = tr("System agent")
        case .systemDaemon: label = tr("System daemon")
        case .loginItem: label = tr("Login item")
        }
        return Text(label).font(.caption.bold()).foregroundStyle(Color.neuInk)
            .padding(.horizontal, 9).padding(.vertical, 2).background(Capsule().fill(Color.neuBg))
    }

    @ViewBuilder private func startupControl(_ item: StartupItem) -> some View {
        switch item.control {
        case .toggle:
            Toggle("", isOn: Binding(get: { item.enabled ?? true }, set: { on in
                // switching off something that restarts itself while it runs: ask whether to stop it now as well
                if !on, item.restartsItself, item.running == true, let path = item.plistPath {
                    model.pendingAgentOff = AgentRef(name: item.name, label: item.label, plistPath: path, fromStartupTab: true)
                } else {
                    actions.setStartup(item, on)
                }
            }))
                .toggleStyle(.switch).labelsHidden()
                .help(item.kind == .systemAgent ? tr("Installed for every user of this Mac; switching it here changes it for you only") : "")
                .accessibilityLabel(tr("Start “%@” at login", item.name))
        case .settingsOnly where item.kind == .systemDaemon && model.adminActions && item.plistPath != nil && item.enabled != nil:
            Toggle("", isOn: Binding(get: { item.enabled ?? true }, set: { actions.setStartup(item, $0) }))
                .toggleStyle(.switch).labelsHidden()
                .help(tr("Asks for your password"))
                .accessibilityLabel(tr("Start “%@” at startup (asks for your password)", item.name))
        case .settingsOnly(let why):
            HStack(spacing: 8) {
                Text(item.enabled.map { $0 ? tr("On") : tr("Off") } ?? "—").font(.caption.bold()).foregroundStyle(.secondary).frame(minWidth: 26, alignment: .leading)
                Button(tr("Settings…"), action: actions.openLoginSettings).buttonStyle(.link).help(tr(why))
            }
        case .locked(let why):
            HStack(spacing: 4) {
                Image(systemName: "lock").accessibilityHidden(true)
                Text(item.enabled.map { $0 ? tr("On") : tr("Off") } ?? "—").font(.caption.bold())
            }
            .foregroundStyle(Color.protInk).padding(.horizontal, 9).padding(.vertical, 2).background(Capsule().fill(Color.protBg))
            .help(tr(why))
        }
    }

    private var startupView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Switch agents off or on for yourself here. Ones that restart themselves when quit are marked."),
                       details: tr("Agents run in your session, so you can switch them here, for you only and without a password: your own and the ones apps install for every user (in /Library/LaunchAgents). Switching one off stops it from starting at the next login; nothing is deleted and you can switch it back on. An agent marked “Restarts itself” is started again by macOS whenever it is quit: switching it off is the only way to make quitting stick, and you can stop it at the same time. Daemons run as root, so they need an administrator; login-item apps are changed in System Settings."),
                       open: model.openBanners.contains(.startup), toggle: { model.toggleBanner(.startup) }) {
                Button(tr("Open Login Items settings"), action: actions.openLoginSettings)
            }
            if model.startup.isEmpty {
                Text(model.startupLoading ? tr("Reading startup items (a few seconds)…") : tr("Nothing starts by itself."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.filteredStartup, sortOrder: $model.startupSort) {
                    TableColumn(tr("Item"), value: \.name) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                            Text(item.developer.map { plainText($0) + " · " + plainText(item.label) } ?? plainText(item.label))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .help(plainText(item.label))
                    }
                    .width(min: 170, ideal: 250)
                    TableColumn(tr("Starts")) { item in
                        if item.lookAlike {
                            Label(tr("Look-alike security tool"), systemImage: "exclamationmark.octagon")
                                .foregroundStyle(Color.warnInk).lineLimit(1)
                                .help(tr("Named like a security tool, but not signed by an identified developer: real ones are. This app does not protect it."))
                        } else if item.restartsItself {
                            Label(tr("Restarts itself"), systemImage: "arrow.clockwise")
                                .foregroundStyle(Color.slowInk).lineLimit(1)
                                .help(tr("macOS starts it again whenever it is quit (KeepAlive). Switch it off here to stop that."))
                        } else {
                            Text(tr(item.startsWhen)).lineLimit(1).truncationMode(.tail).help(tr(item.startsWhen))
                        }
                    }
                        .width(min: 110, ideal: 190)
                    TableColumn(tr("Kind"), value: \.kindRank) { item in kindChip(item.kind) }
                        .width(min: 100, ideal: 130)
                    TableColumn(tr("Now")) { item in
                        Text(item.running.map { $0 ? tr("Running") : tr("Not running") } ?? "—").foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn(tr("Start at login")) { item in startupControl(item) }
                        .width(min: 120, ideal: 160)
                }
                .stripesOnlyWhenFull(model.filteredStartup.count)
            }
            HStack {
                Text(tr("Startup items: %d. Switching one off stops what is running only if you choose that.", model.startup.count))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.startupLoading { ProgressView().controlSize(.small) }
                Button(tr("Refresh")) { model.refreshStartup() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    // MARK: drivers

    private func driverKindChip(_ k: DriverKind) -> some View {
        let label: String
        switch k {
        case .systemExtension: label = tr("System extension")
        case .kernelExtension: label = tr("Kernel extension")
        case .helperTool: label = tr("Helper tool")
        }
        return Text(label).font(.caption.bold()).foregroundStyle(Color.neuInk)
            .padding(.horizontal, 9).padding(.vertical, 2).background(Capsule().fill(Color.neuBg))
    }

    private func driverStatusChip(_ s: DriverStatus) -> some View {
        let look: (icon: String, label: String, bg: Color, ink: Color)
        switch s {
        case .probablyUnused: look = ("exclamationmark.triangle", trkey("Probably not in use"), .slowBg, .slowInk)
        case .makerAppMissing: look = ("questionmark.circle", trkey("Maker's app not found"), .slowBg, .slowInk)
        case .switchedOff: look = ("power", trkey("Switched off"), .neuBg, .neuInk)
        case .pending: look = ("clock", trkey("Waiting"), .neuBg, .neuInk)
        case .legacy: look = ("clock.arrow.circlepath", trkey("Old type"), .slowBg, .slowInk)
        case .enabled: look = ("checkmark", trkey("Enabled"), .calmBg, .calmInk)
        case .installed: look = ("shippingbox", trkey("Installed"), .neuBg, .neuInk)
        }
        return HStack(spacing: 4) {
            Image(systemName: look.icon).font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
            Text(tr(look.label)).font(.caption.bold())
        }
        .foregroundStyle(look.ink)
        .padding(.horizontal, 9).padding(.vertical, 2)
        .background(Capsule().fill(look.bg))
    }

    private func removeDriverMessage(_ item: DriverItem) -> String {
        var text = tr("It is moved, not deleted, to a backup folder (%@), so you can move it back. Software that still needs it may stop working.", AdminActions.backupRoot)
        if item.kind == .kernelExtension { text += " " + tr("A kernel extension is gone after the next restart.") }
        return text
    }

    @ViewBuilder private func driverActions(_ item: DriverItem) -> some View {
        HStack(spacing: 10) {
            if item.path != nil {
                Button { actions.revealDriver(item) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help(tr("Show in Finder")).accessibilityLabel(tr("Show %@ in Finder", item.name))
            } else {
                Button(action: actions.openLoginSettings) { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).help(tr("Open System Settings: Login Items & Extensions")).accessibilityLabel(tr("Open System Settings for %@", item.name))
            }
            if model.adminActions && AdminActions.canRemove(item) {
                Button { model.pendingDriverRemoval = item } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help(tr("Remove… (asks for your password)")).accessibilityLabel(tr("Remove %@", item.name))
            }
        }
    }

    private func driverDetail(_ item: DriverItem) -> String {
        item.detailArg.map { tr(item.detail, $0) } ?? tr(item.detail)
    }

    private var driversView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Drivers are listed here. Removing one needs Administrator actions (Settings) and your password."),
                       details: tr("This app lists drivers and, only if you switch on Administrator actions in Settings, can move a helper tool or kernel extension that looks unused into a backup folder. macOS asks for your password each time; the app never sees it. “Probably not in use” means it is switched off and no app from the same maker is installed. A system extension cannot be removed by an app: use the gear button to open System Settings, or the maker's uninstaller. Only the maker can say whether a driver is out of date, so compare the version with the maker's website. Kernel extensions are the old kind of driver, and Apple silicon Macs load them only with reduced security."),
                       open: model.openBanners.contains(.drivers), toggle: { model.toggleBanner(.drivers) }) {
                Button(tr("Open Login Items settings"), action: actions.openLoginSettings)
            }
            if model.driversReadFailed && !model.driversLoading {
                Label(tr("macOS did not list the system extensions (the read failed or timed out), so some drivers may be missing here."), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Color.slowInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if model.filteredDrivers.isEmpty {
                Text(model.driversLoading ? tr("Reading drivers (a few seconds)…")
                     : (model.query.trimmingCharacters(in: .whitespaces).isEmpty ? tr("No third-party drivers found.") : tr("No driver matches that name.")))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.filteredDrivers, sortOrder: $model.driversSort) {
                    TableColumn(tr("Item"), value: \.name) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                            Text(item.identifier).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .help(item.identifier)
                    }
                    .width(min: 160, ideal: 210)
                    TableColumn(tr("Status"), value: \.statusRank) { item in driverStatusChip(item.status) }
                        .width(min: 150, ideal: 170)
                    TableColumn(tr("Kind"), value: \.kindRank) { item in driverKindChip(item.kind) }
                        .width(min: 110, ideal: 120)
                    TableColumn(tr("Version or date")) { item in
                        Text(item.info ?? "—").monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(item.info ?? "")
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn(tr("Details")) { item in
                        Text(driverDetail(item)).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail).help(driverDetail(item))
                    }
                    TableColumn("") { item in driverActions(item) }
                        .width(62)
                }
                .stripesOnlyWhenFull(model.filteredDrivers.count)
            }
            HStack {
                Text(tr("Drivers: %d. Nothing is changed unless you remove one.", model.drivers.count))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.driversLoading { ProgressView().controlSize(.small) }
                Button(tr("Refresh")) { model.refreshDrivers() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    // MARK: fans and temperatures

    private func tempText(_ c: Double) -> String { tr("%.0f °C", c) }

    private func cardStyle<V: View>(_ content: V) -> some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
    }

    /// A symbol and a word, so the state is never only a colour.
    private func levelLabel(_ level: TempLevel) -> some View {
        let look: (icon: String, text: String, ink: Color)
        switch level {
        case .ok: look = ("checkmark.circle", trkey("Normal"), .calmInk)
        case .warm: look = ("exclamationmark.triangle", trkey("Warm"), .slowInk)
        case .hot: look = ("exclamationmark.octagon", trkey("Hot"), .warnInk)
        }
        return HStack(spacing: 4) {
            Image(systemName: look.icon).accessibilityHidden(true)
            Text(tr(look.text)).font(.caption.bold())
        }
        .foregroundStyle(look.ink)
    }

    private func fanCard(_ fan: FanReading, of count: Int) -> some View {
        let name = count == 1 ? tr("Fan") : tr("Fan %d", fan.index + 1)
        let stopped = fan.rpm < 1
        return cardStyle(VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "fan").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(name).fontWeight(.semibold)
                if fan.manual {
                    Label(tr("Not automatic"), systemImage: "hand.raised")
                        .font(.caption.bold()).foregroundStyle(Color.slowInk)
                        .help(tr("The fan is not in automatic mode: an app such as a fan controller may be setting its speed. macOS does not control it until that is switched off."))
                }
                Spacer()
                Text(stopped ? tr("Stopped") : tr("%d rpm", Int(fan.rpm.rounded()))).font(.title3.bold()).monospacedDigit()
            }
            ProgressView(value: min(max(fan.rpm / fan.maxRPM, 0), 1))
                .accessibilityLabel(name)
                .accessibilityValue(stopped ? tr("Stopped") : tr("%d rpm", Int(fan.rpm.rounded())))
            HStack {
                Text(tr("Range: %d to %d rpm", Int(fan.minRPM.rounded()), Int(fan.maxRPM.rounded()))).font(.caption).foregroundStyle(.secondary)
                if fan.manual, let target = fan.targetRPM {
                    Text(tr("Target: %d rpm", Int(target.rounded()))).font(.caption).foregroundStyle(.secondary)
                }
            }
        })
    }

    private func groupCard(_ g: SensorGroupSummary) -> some View {
        cardStyle(VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(tr(g.group.title)).fontWeight(.semibold)
                Text(trPlural("sensors", g.sensors.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                levelLabel(g.level)
                Text(tempText(g.hottest)).font(.title3.bold()).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            if model.showAllSensors {
                ForEach(g.sensors) { sensor in
                    HStack {
                        Text(sensor.name).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(tempText(sensor.celsius)).font(.caption).monospacedDigit()
                    }
                    .padding(.leading, 12)
                    .accessibilityElement(children: .combine)
                }
            }
        })
    }

    private func emptyNote(_ text: String) -> some View {
        cardStyle(Label(text, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true))
    }

    private var fansView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Read only: fan speed and temperatures are shown here; this app does not change them."),
                       details: tr("Read only: this app shows what the sensors report and does not change the fan speed. macOS runs the fans itself. Setting a fan's speed needs administrator rights, and this app asks for none. Apple does not publish safe temperature limits, so the colors are rough guides; the Thermal state reading above shows when macOS is actually slowing the chip down. A few sensors report fixed or impossible values and are left out."),
                       open: model.openBanners.contains(.fans), toggle: { model.toggleBanner(.fans) }) { EmptyView() }
            if let t = model.thermal {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Fans")).font(.headline).padding(.top, 2)
                        if !t.smcAvailable {
                            emptyNote(tr("Could not read the fan sensor on this Mac."))
                        } else if t.fans.isEmpty {
                            emptyNote(t.fanCount == 0 ? tr("This Mac reports no fan. Some models, such as the MacBook Air, are built without one.")
                                                      : tr("The fans did not answer, so none are shown."))
                        } else {
                            ForEach(t.fans) { fanCard($0, of: t.fans.count) }
                        }
                        Text(tr("Temperatures")).font(.headline).padding(.top, 10)
                        if t.summaries.isEmpty {
                            emptyNote(tr("No temperature sensors answered on this Mac."))
                        } else {
                            Text(tr("The hottest reading in each group."))
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(t.summaries) { groupCard($0) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
            } else {
                Text(tr("Reading sensors…")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Toggle(tr("Show every sensor"), isOn: $model.showAllSensors).toggleStyle(.checkbox)
                Spacer()
                Text(tr("Updated every 5 seconds. Nothing is changed here.")).font(.caption).foregroundStyle(.secondary)
                Button(tr("Refresh")) { model.refreshThermal() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    // MARK: battery history

    private func rateText(_ perHour: Double) -> String {
        tr("%@%% per hour", String(format: perHour == 0 ? "%.0f" : (perHour < 1 ? "%.2f" : "%.1f"), locale: L10n.locale, perHour))
    }

    /// Hours as a person reads them: minutes, hours and minutes, or days.
    private func spanText(_ hours: Double) -> String {
        if hours >= 48 { return tr("%.1f days", hours / 24) }
        let minutes = Int((hours * 60).rounded())
        return minutes >= 60 && minutes % 60 == 0 ? tr("%d h", minutes / 60) : duration(minutes)
    }

    private func shortSpan(_ seconds: Double) -> String { seconds < 60 ? tr("%d s", Int(seconds.rounded())) : spanText(seconds / 3600) }

    private func stamp(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(L10n.locale)) }
    private func clock(_ d: Date) -> String { d.formatted(.dateTime.hour().minute().locale(L10n.locale)) }

    /// One half of the summary: the drain while awake or while asleep.
    private func drainHalf(awake: Bool, _ summary: DrainSummary?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: awake ? "sun.max" : "moon.zzz").foregroundStyle(.secondary).accessibilityHidden(true)
                Text((awake ? tr("Awake, on battery") : tr("Asleep, on battery")).uppercased(with: L10n.locale)).font(.caption2.bold()).foregroundStyle(.secondary)
            }
            if let m = summary {
                Text(rateText(m.perHour)).font(.title3.bold()).monospacedDigit()
                Text(m.hoursFromFull.map { tr("A full battery: about %@", spanText($0)) } ?? tr("No battery was lost in these sessions."))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Text(trPlural("power sessions", m.sessions, spanText(m.hours))).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("—").font(.title3.bold())
                Text(tr("Nothing measured yet: no stretch of at least 5 minutes on battery.")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func batterySummary(_ h: PowerHistory) -> some View {
        cardStyle(VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                drainHalf(awake: true, h.awake)
                Divider()
                drainHalf(awake: false, h.asleep)
            }
            .fixedSize(horizontal: false, vertical: true)
            let slower: String? = {
                guard let a = h.awake, let z = h.asleep, a.points >= 3, z.points >= 3, z.perHour > 0, a.perHour / z.perHour >= 2 else { return nil }
                return trPlural("times slower", Int((a.perHour / z.perHour).rounded()))
            }()
            let health = model.system?.battery.flatMap { healthLine($0) }
            if slower != nil || health != nil {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    if let t = slower { Label(t, systemImage: "moon.zzz").font(.caption).foregroundStyle(.secondary) }
                    if let t = health { Label(t, systemImage: "heart").font(.caption).foregroundStyle(.secondary) }
                }
            }
        })
    }

    private func sessionChip(_ s: PowerSession) -> some View {
        let awake = s.state == .awake
        return HStack(spacing: 4) {
            Image(systemName: awake ? "sun.max" : "moon.zzz").font(.system(size: 10, weight: .bold)).accessibilityHidden(true)
            Text(awake ? tr("Awake") : tr("Asleep")).font(.caption.bold())
        }
        .foregroundStyle(awake ? Color.neuInk : Color.protInk)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Capsule().fill(awake ? Color.neuBg : Color.protBg))
        .frame(width: 84, alignment: .leading)
    }

    /// Joules as a share of a full battery ("4%"), or as watt-hours if the battery's size is unknown.
    private func energyText(_ joules: Double) -> String {
        let wh = joules / 3600
        if let full = model.power?.batteryWh, full > 0 {
            let pct = wh / full * 100
            return pct < 1 ? tr("<1%% of the battery") : tr("%d%% of the battery", Int(pct.rounded()))
        }
        return tr("%@ Wh", String(format: "%.2f", locale: L10n.locale, wh))
    }

    /// "Contacts sync (AddressBookSourceSync)" for a macOS process we know; the name as it is otherwise.
    private func processName(_ n: String) -> String {
        if n == PowerAnalysis.unverified { return tr("Other programs (no longer running, so not checked)") }
        return PowerAnalysis.knownProcess(n).map { tr($0) + " (" + n + ")" } ?? n
    }

    private func timesList(_ list: [NamedAmount], plain: Bool = false) -> String {
        list.map { (plain ? $0.name : processName($0.name)) + " " + shortSpan($0.amount) }.joined(separator: " · ")
    }

    private func detailLine(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).font(.caption).foregroundStyle(.secondary).frame(width: 14).accessibilityHidden(true)
            (Text(title).bold() + Text("  ") + Text(text).foregroundColor(.secondary))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// What happened inside a session, shown when you open it.
    @ViewBuilder private func sessionDetails(_ s: PowerSession) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if s.state == .awake {
                if !s.drained.isEmpty {
                    detailLine("bolt", tr("Used the most energy"), s.drained.map { $0.name + " " + energyText($0.amount) }.joined(separator: " · "))
                }
                if !s.busiest.isEmpty {
                    detailLine("cpu", tr("Processor work"), timesList(s.busiest, plain: true))
                }
                if !s.inFront.isEmpty {
                    detailLine("macwindow", tr("In front"), timesList(s.inFront, plain: true))
                }
                if !s.keptAwake.isEmpty {
                    detailLine("cup.and.saucer", tr("Kept it from sleeping"), timesList(s.keptAwake))
                }
                if s.busiest.isEmpty && s.inFront.isEmpty {
                    detailLine("info.circle", tr("Apps"), model.power?.usageRecorded == true || s.ongoing
                               ? tr("No app record for this time: BG Optimizer was switched off, or the record is off in Settings.")
                               : tr("Which apps were busy is recorded from now on, while BG Optimizer is switched on (Settings can turn it off)."))
                }
                if s.keptAwake.isEmpty {
                    detailLine("moon", tr("Sleep"), tr("Nothing held it awake: it could sleep as soon as it was idle."))
                }
            } else {
                if s.briefWakes == 0 {
                    detailLine("moon.zzz", tr("Woke by itself"), tr("Never: it slept the whole time."))
                } else {
                    let causes = s.wakeCauses.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                        .map { tr($0.key) + " ×" + String($0.value) }.joined(separator: " · ")
                    detailLine("alarm", tr("Woke by itself"), trPlural("wake count", s.briefWakes, shortSpan(s.briefWakeSeconds)) + (causes.isEmpty ? "" : " " + causes))
                    if !s.wokenBy.isEmpty {
                        detailLine("person.2", tr("Most often for"), s.wokenBy.map { processName($0.name) + " ×" + String(Int($0.amount)) }.joined(separator: " · "))
                    }
                }
            }
            if s.beginsBeforeLog { detailLine("clock.arrow.circlepath", tr("Note"), tr("Longer than shown: the log starts in the middle of it.")) }
            if s.rough && s.drainPerHour != nil {
                detailLine("plusminus", tr("Note"), tr("Rough: the battery changed by only %d points, and it shows whole percent.", s.points ?? 0))
            }
        }
    }

    private func sessionRow(_ s: PowerSession) -> some View {
        let open = model.openSessions.contains(s.start.timeIntervalSince1970)
        let sameDay = Calendar.current.isDate(s.start, inSameDayAs: s.end)
        let range = tr("%@ – %@", clock(s.start), s.ongoing ? tr("now") : (sameDay ? clock(s.end) : stamp(s.end)))
        var parts = [spanText(s.hours)]
        if let why = s.startedBy { parts.append(tr(why)) }
        if s.state == .asleep && s.briefWakes > 0 { parts.append(trPlural("wakes", s.briefWakes)) }
        let drain: String
        if let r = s.drainPerHour { drain = (s.rough ? "~" : "") + rateText(r) }
        else if s.pluggedIn { drain = tr("Plugged in") }
        else if (s.points ?? 0) < 0 { drain = tr("Charged in between") }
        else if s.hours < PowerSession.minHours { drain = tr("Too short") }
        else { drain = "—" }
        let level = (s.startPercent != nil && s.endPercent != nil) ? tr("%d%% → %d%%", s.startPercent!, s.endPercent!) : "—"
        return VStack(alignment: .leading, spacing: 0) {
            Button { model.toggleSession(s) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10).accessibilityHidden(true)
                    sessionChip(s)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(range).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                        Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(drain).font(.callout.weight(.semibold)).monospacedDigit()
                        Text(level).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(open ? tr("Hide details") : tr("Show details"))
            if open {
                sessionDetails(s).padding(.leading, 20).padding(.top, 8).padding(.bottom, 2)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }

    /// Sessions by the day they started, newest first.
    private func sessionDays(_ h: PowerHistory) -> [(day: Date, title: String, sessions: [PowerSession])] {
        let cal = Calendar.current
        let recent = Array(h.sessions.reversed().prefix(300))
        var order: [Date] = []
        var byDay: [Date: [PowerSession]] = [:]
        for s in recent {
            let d = cal.startOfDay(for: s.start)
            if byDay[d] == nil { order.append(d) }
            byDay[d, default: []].append(s)
        }
        return order.map { d in
            let title = cal.isDateInToday(d) ? tr("Today") : (cal.isDateInYesterday(d) ? tr("Yesterday")
                        : d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(L10n.locale)))
            return (d, title, byDay[d] ?? [])
        }
    }

    private var batteryView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Read only: battery use while the Mac is awake and asleep. Open a session to see what happened in it."),
                       details: tr("Read only: this reads the power log that macOS keeps itself (about the last week), so it also shows nights from before this tab existed. A session is the time from a wake to the next sleep, or from a sleep to the next wake. Open one to see what happened: while awake, which apps used the processor and which were in front (recorded by this app while it is on), and what kept the Mac from sleeping by itself; while asleep, why it woke for a moment and for which part of macOS. Drain is the change in battery percentage divided by the hours, counted only for sessions on battery from start to end. The battery shows whole percent, so short sessions are rough."),
                       open: model.openBanners.contains(.battery), toggle: { model.toggleBanner(.battery) }) { EmptyView() }
            if let h = model.power, h.logRead, !h.sessions.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        batterySummary(h)
                        ForEach(sessionDays(h), id: \.day) { day in
                            Text(day.title.uppercased(with: L10n.locale)).font(.caption2.bold()).foregroundStyle(.secondary)
                                .padding(.top, 8).padding(.leading, 2)
                            ForEach(day.sessions) { sessionRow($0) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
            } else {
                Text(batteryEmptyText)
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text(tr("Sessions: %d. From macOS's power log, about the last week. Nothing is changed here.", model.power?.sessions.count ?? 0))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.powerLoading { ProgressView().controlSize(.small) }
                Button(tr("Refresh")) { model.refreshPower() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private var batteryEmptyText: String {
        if model.system != nil && model.system?.battery == nil { return tr("This Mac has no battery.") }
        guard let h = model.power else { return tr("Reading the power log (a few seconds)…") }
        if !h.logRead { return tr("macOS did not give its power log (the read failed or timed out), so there is no history to show.") }
        return tr("The power log holds no sleep or wake yet.")
    }

    // MARK: storage

    private func sizeText(_ b: Int64) -> String {
        let v = Double(b)
        if v >= 1e9 { return tr("%.1f GB", v / 1e9) }
        if v >= 1e6 { return tr("%.0f MB", v / 1e6) }
        return tr("%.0f KB", max(v, 1) / 1e3)
    }

    private func storageDetail(_ item: StorageItem) -> String {
        if let lock = item.lock { return tr(lock) }
        return item.noteArg.map { tr(item.note, $0) } ?? tr(item.note)
    }

    private func trashMessage(_ item: StorageItem) -> String {
        var parts: [String] = []
        if let b = item.bytes { parts.append(tr("Size: %@.", (item.approximate ? "≥ " : "") + sizeText(b))) }
        parts.append(storageDetail(item))
        parts.append(tr("It stays in the Trash until you empty it, so you can put it back."))
        return parts.joined(separator: "\n\n")
    }

    private func storageKindChip(_ k: StorageKind) -> some View {
        let label: String
        switch k {
        case .cache: label = tr("Cache")
        case .log: label = tr("Log files")
        case .developer: label = tr("Developer")
        case .leftover: label = tr("Possible leftover")
        }
        let leftover = k == .leftover
        return Text(label).font(.caption.bold()).foregroundStyle(leftover ? Color.slowInk : Color.neuInk)
            .padding(.horizontal, 9).padding(.vertical, 2).background(Capsule().fill(leftover ? Color.slowBg : Color.neuBg))
    }

    private func storageButtons(_ item: StorageItem) -> some View {
        let why: String? = model.observeOnly ? tr("Turn off Observe only to change files") : item.lock.map { tr($0) }
        return HStack(spacing: 8) {
            Button { actions.revealStorage(item) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help(tr("Reveal in Finder"))
                .accessibilityLabel(tr("Reveal “%@” in Finder", item.name))
            Button { model.pendingTrash = item } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(why != nil)
                .help(why ?? tr("Move to Trash…"))
                .accessibilityLabel(tr("Move “%@” to the Trash?", item.name))
        }
    }

    private var storageView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Nothing is deleted automatically: you choose each item, and the Trash can undo it."),
                       details: tr("Only your own Library is listed. Nothing is deleted automatically: you choose each item, and Move to Trash can be undone from the Trash. System-wide files in /Library are never touched here."),
                       open: model.openBanners.contains(.storage), toggle: { model.toggleBanner(.storage) }) {
                Toggle(tr("Hide items under 1 MB"), isOn: $model.hideSmall).toggleStyle(.checkbox)
                Button(tr("Safe cleanup…")) {
                    model.cleanupKinds = Set(SafeCleanup.plan(model.storage).filter { $0.tickedByDefault }.map { $0.id })
                    model.showCleanup = true
                }
                .disabled(model.observeOnly || SafeCleanup.plan(model.storage).isEmpty)
                .help(model.observeOnly ? tr("Turn off Observe only to change files") : tr("Logs, Xcode build files and, if you tick them, caches, to the Trash in one go"))
            }
            if model.observeOnly {
                Label(tr("Observe only: you can look, but not move anything. Turn it off in Settings to move items to the Trash."), systemImage: "eye")
                    .font(.callout).foregroundStyle(Color.neuInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if model.filteredStorage.isEmpty {
                Text(model.storageLoading ? tr("Reading storage (a few seconds)…")
                     : (model.query.trimmingCharacters(in: .whitespaces).isEmpty ? tr("Nothing to show here.") : tr("No item matches that name.")))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.filteredStorage, sortOrder: $model.storageSort) {
                    TableColumn(tr("Item"), value: \.name) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            Text((item.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .help(item.path)
                    }
                    .width(min: 170, ideal: 250)
                    TableColumn(tr("Kind"), value: \.kindRank) { item in storageKindChip(item.kind) }
                        .width(min: 110, ideal: 140)
                    TableColumn(tr("Size"), value: \.sortBytes) { item in
                        Text(item.bytes.map { (item.approximate ? "≥ " : "") + sizeText($0) } ?? "—")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .help(item.bytes == nil ? tr("Size not read: macOS keeps other apps' containers closed.") : "")
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn(tr("Details")) { item in
                        Text(storageDetail(item)).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail).help(storageDetail(item))
                    }
                    TableColumn("") { item in storageButtons(item) }
                        .width(56)
                }
                .stripesOnlyWhenFull(model.filteredStorage.count)
            }
            HStack {
                Text(tr("Items: %d, %@ in all. Nothing is deleted automatically.", model.storage.count,
                        sizeText(model.storage.compactMap { $0.bytes }.reduce(0, +))))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.storageLoading { ProgressView().controlSize(.small) }
                Button(tr("Refresh")) { model.refreshStorage() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    /// The safe-cleanup sheet: groups with their size, logs and Xcode ticked, caches not; Cancel is the default.
    private var cleanupSheet: some View {
        let groups = SafeCleanup.plan(model.storage)
        let chosen = groups.filter { model.cleanupKinds.contains($0.id) }
        let total = chosen.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 12) {
            Text(tr("Safe cleanup")).font(.title3.bold())
            Text(tr("These are things apps make again by themselves. They go to the Trash, so you can put them back. Possible leftovers of removed apps are never included: choose those one by one. This frees disk space; it does not make the Mac faster or the battery last longer."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(groups) { g in
                Toggle(isOn: Binding(get: { model.cleanupKinds.contains(g.id) },
                                     set: { if $0 { model.cleanupKinds.insert(g.id) } else { model.cleanupKinds.remove(g.id) } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(cleanupTitle(g.kind)) + Text("  " + trPlural("items", g.items.count) + ", " + sizeText(g.bytes)).foregroundColor(.secondary)
                        Text(cleanupNote(g.kind)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }
            HStack {
                Text(tr("To the Trash: %@", sizeText(total))).font(.callout.bold())
                Spacer()
                Button(tr("Cancel"), role: .cancel) { model.showCleanup = false }.keyboardShortcut(.cancelAction)
                Button(tr("Move to Trash"), role: .destructive) {
                    actions.trashMany(chosen.flatMap { $0.items })
                    model.showCleanup = false
                }
                .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func cleanupTitle(_ k: StorageKind) -> String {
        switch k {
        case .log: return tr("Log files")
        case .developer: return tr("Xcode build files")
        case .cache: return tr("App caches")
        case .leftover: return tr("Possible leftover")
        }
    }

    private func cleanupNote(_ k: StorageKind) -> String {
        switch k {
        case .log: return tr("Records apps wrote about what they did. Nothing needs them to run.")
        case .developer: return tr("Xcode builds them again the next time you build a project.")
        case .cache: return tr("Apps fill them again, which costs some time and energy the next time each app starts.")
        case .leftover: return ""
        }
    }

    // MARK: security

    private func protectionCard(_ p: Protection) -> some View {
        let look: (icon: String, ink: Color, word: String)
        switch p.state {
        case .on: look = ("checkmark.shield", .calmInk, trkey("On"))
        case .attention: look = ("exclamationmark.shield", .slowInk, trkey("Worth a look"))
        case .off: look = ("xmark.shield", .warnInk, trkey("Off"))
        case .unknown: look = ("questionmark.diamond", .neuInk, trkey("Unknown"))
        }
        return cardStyle(VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: look.icon).foregroundStyle(look.ink).accessibilityHidden(true)
                Text(tr(p.id)).fontWeight(.semibold)
                Spacer(minLength: 4)
                Text(tr(look.word)).font(.caption.bold()).foregroundStyle(look.ink)
            }
            Text(p.detailArg.map { tr(p.detail, $0) } ?? tr(p.detail)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if p.state != .on, let link = p.settings, let url = URL(string: link) {
                Button(tr("Open settings…")) { NSWorkspace.shared.open(url) }.buttonStyle(.link).font(.caption)
            }
        })
        .accessibilityElement(children: .combine)
    }

    private func signatureChip(_ item: SignedItem) -> some View {
        let look: (label: String, bg: Color, ink: Color)
        switch item.kind {
        case .apple: look = (tr("Apple"), .calmBg, .calmInk)
        case .appStore: look = (tr("App Store"), .calmBg, .calmInk)
        case .developerID: look = (item.team.map { tr("Developer ID %@", $0) } ?? tr("Developer ID"), .neuBg, .neuInk)
        case .adHoc: look = (tr("No developer ID"), .slowBg, .slowInk)
        case .unsigned: look = (tr("Not signed"), .warnBg, .warnInk)
        case .broken: look = (tr("Changed after signing"), .warnBg, .warnInk)
        case .lookAlike: look = (tr("Look-alike security tool"), .warnBg, .warnInk)
        }
        return Text(look.label).font(.caption.bold()).foregroundStyle(look.ink).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(look.bg))
    }

    private func signatureNote(_ k: SignatureKind) -> String {
        switch k {
        case .adHoc: return tr("Signed without a developer identity: built on a Mac (like this app) or made by hand. Fine if you know where it came from.")
        case .unsigned: return tr("Not signed at all: macOS cannot tell who made it or whether it was changed.")
        case .broken: return tr("Its program was changed after it was signed, or the signature does not check out. Reinstall it from its maker, or remove it.")
        case .lookAlike: return tr("Named like a security tool, but not signed by an identified developer: real ones are. This app does not protect it.")
        default: return ""
        }
    }

    private func signedRow(_ item: SignedItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
                Text(plainText(item.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if item.kind.needsALook {
                    Text(signatureNote(item.kind)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .help(plainText(item.path))
            Spacer(minLength: 8)
            Text(tr(item.place)).font(.caption).foregroundStyle(.secondary)
            signatureChip(item)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help(tr("Show in Finder")).accessibilityLabel(tr("Show %@ in Finder", item.name))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .combine)
    }

    private func netRow(_ n: NetUse) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(n.name).fontWeight(.semibold).lineLimit(1)
                if !n.remotes.isEmpty {
                    Text(tr("Talking to: %@", n.remotes.prefix(3).joined(separator: ", ") + (n.remotes.count > 3 ? " …" : "")))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(n.remotes.joined(separator: "\n"))
                }
            }
            Spacer(minLength: 8)
            if !n.listening.isEmpty {
                Label(tr("Accepts incoming: %@", n.listening.prefix(3).joined(separator: ", ")), systemImage: "arrow.down.to.line")
                    .font(.caption.bold()).foregroundStyle(Color.slowInk).lineLimit(1)
                    .help(tr("It waits for other devices to connect to it. Normal for sharing, AirPlay or a server you run; worth a look otherwise."))
            }
            Text("↓ " + sizeText(n.bytesIn) + "   ↑ " + sizeText(n.bytesOut)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 130, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .accessibilityElement(children: .combine)
    }

    private var securityView: some View {
        VStack(spacing: 0) {
            InfoBanner(summary: tr("Read only: macOS's own protections, who signed the apps on this Mac, and which programs use the network."),
                       details: tr("Read only: nothing here changes a setting, and nothing is sent anywhere; macOS's own tools are asked and their answers are shown. A signature says who made a program and that it was not changed since; it does not prove the program is harmless, so “Developer ID” is not a seal of approval. Programs worth a look are ones without an identified developer, changed after signing, or named like a security tool without being signed like one (malware sometimes hides behind a famous name). Network figures are what each program has received and sent since it started; the addresses it talks to and the ports it accepts connections on are shown for your own programs (macOS does not show other users’). Blocking connections needs a network filter from an identified developer, which this app is not; LuLu, free and open source, does that."),
                       open: model.openBanners.contains(.security), toggle: { model.toggleBanner(.security) }) { EmptyView() }
            if let r = model.security {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        Text(tr("macOS protections")).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(r.protections) { protectionCard($0) }
                        }
                        let worth = r.signed.filter { $0.kind.needsALook }
                        HStack {
                            Text(tr("Apps and startup programs")).font(.headline)
                            Spacer()
                            Toggle(tr("Show all"), isOn: $model.showAllSigned).toggleStyle(.checkbox)
                        }
                        .padding(.top, 10)
                        Text(tr("%d checked; %d worth a look.", r.signed.count, worth.count)).font(.caption).foregroundStyle(.secondary)
                        let shown = model.showAllSigned ? r.signed : worth
                        if shown.isEmpty {
                            emptyNote(tr("Every app and startup program is signed by Apple, the App Store or an identified developer."))
                        }
                        ForEach(shown) { signedRow($0) }
                        Text(tr("Network")).font(.headline).padding(.top, 10)
                        Text(tr("Received and sent since each program started. Addresses and incoming ports are shown for your own programs."))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(r.network.prefix(40)) { netRow($0) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
            } else {
                Text(tr("Checking protections, signatures and the network (a few seconds)…")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text(tr("Read only. Nothing here changes a setting or leaves this Mac.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.securityLoading { ProgressView().controlSize(.small) }
                Button(tr("Refresh")) { model.refreshSecurity() }.buttonStyle(.link)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    // MARK: log

    private var logView: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(model.logText.isEmpty ? tr("Nothing logged yet.") : model.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            .padding(.horizontal, 16)
            HStack {
                Text(tr("Kept in ~/Library/Logs/BGOptimizer, rolls over at 1 MB. Log lines are always in English."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tr("Clear log…")) { model.askClearLog = true }
                Button(tr("Open log file")) { NSWorkspace.shared.open(ActionLog.fileURL) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
    }
}
