import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UserNotifications

var signalSources: [DispatchSourceSignal] = []

/// Give everything back before the process dies, whatever kills it.
func installSignalHandlers(_ engine: Engine) {
    for sig in [SIGINT, SIGTERM, SIGHUP] {
        signal(sig, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        s.setEventHandler { engine.shutdownSync(); exit(0) }
        s.resume()
        signalSources.append(s)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { handler() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var item: NSStatusItem!
    private let log = ActionLog()
    private let model = AppModel()
    private var engine: Engine!
    private var window: NSWindow?
    private let activity = ActivityModel()
    private var activityWindow: NSWindow?
    private let firstRunDraft = FirstRunDraft()
    private var firstRunWindow: NSWindow?
    private let popover = NSPopover()
    private let menu = NSMenu()
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil); return            // one copy only
        }
        L10n.apply(model.settings.language)
        activity.language = L10n.code
        installMainMenu()
        engine = Engine(model.settings.config, log)
        engine.recoverFromCrash()
        engine.update(model.settings.config, protectedApps: model.settings.protectedApps)
        engine.onChange = { [weak self] list in self?.model.slowed = list }
        engine.onActivity = { [weak self] rows, total in
            self?.activity.rows = rows
            self?.activity.ownCount = total
            self?.activity.updated = Date()
        }
        activity.logProvider = { [weak self] in self?.log.tail(200) ?? "" }
        engine.onNotice = { [weak self] text, isError in self?.activity.showNotice(text, error: isError) }
        engine.onBoost = { [weak self] b in self?.model.boost = b; self?.activity.boost = b }
        engine.onDrain = { [weak self] alert in self?.model.drainAlert = alert; self?.postDrainNotification(alert) }
        model.onEnabled = { [weak self] on in
            guard let self = self else { return }
            if on { self.engine.start() } else { self.engine.stop(); self.model.slowed = [] }
        }
        model.onSettings = { [weak self] s in
            if L10n.resolve(s.language) != L10n.code { self?.applyLanguage(s.language) }
            self?.activity.adminActions = s.adminActions
            self?.engine.update(s.config, protectedApps: s.protectedApps)
            if s.observeOnly { self?.engine.releaseAll() }       // observing means changing nothing
        }
        activity.adminActions = model.settings.adminActions
        installSignalHandlers(engine)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        item.button?.target = self
        item.button?.action = #selector(statusClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let actions = PanelActions(
            restore: { [weak self] in self?.engine.release($0) },
            giveBack: { [weak self] in self?.engine.releaseAll() },
            openSettings: { [weak self] in self?.popover.performClose(nil); self?.showSettings() },
            openActivity: { [weak self] in self?.popover.performClose(nil); self?.showActivity() },
            quit: { NSApp.terminate(nil) },
            openBatterySettings: { [weak self] in self?.popover.performClose(nil); Self.openBatterySettings() },
            showEnergy: { [weak self] in self?.popover.performClose(nil); self?.showEnergy() },
            dismissDrain: { [weak self] in self?.model.drainAlert = nil })
        let host = NSHostingController(rootView: PanelView(model: model, actions: actions))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        Publishers.CombineLatest(model.$enabled, model.$slowed).receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.refreshIcon() }.store(in: &bag)
        Publishers.CombineLatest(model.$enabled, model.$settings).receive(on: RunLoop.main)
            .sink { [weak self] on, settings in
                self?.activity.engineOn = on
                self?.activity.observeOnly = settings.observeOnly
            }.store(in: &bag)
        refreshLogin()
        if model.enabled { engine.start() }
        if CommandLine.arguments.contains("--open-settings") { showSettings() }
        if CommandLine.arguments.contains("--open-activity") { showActivity() }
        if CommandLine.arguments.contains("--selftest-window") { runWindowSelfTest() }
        if CommandLine.arguments.contains("--open-activity-minimized") {       // dev aid for measuring the cost of a minimized window
            showActivity()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.activityWindow?.miniaturize(nil) }
        }
        let firstTime = !UserDefaults.standard.bool(forKey: "didOnboard") && UserDefaults.standard.object(forKey: enabledKey) == nil
        if firstTime || CommandLine.arguments.contains("--first-run") { showFirstRun() }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            snapshotSettings(to: CommandLine.arguments[i + 1])
        }
    }

    /// Dev aid: draw the Settings window to a PNG (needs no screen-recording permission) and quit.
    private func snapshotSettings(to path: String) {
        showSettings()
        guard let w = window, let view = w.contentView else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ note: Notification) { engine.shutdownSync() }

    private func refreshIcon() {
        let img = NSImage(systemSymbolName: model.enabled ? "speedometer" : "pause.circle", accessibilityDescription: "BG Optimizer")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.title = img == nil ? "BG" : (model.slowed.isEmpty ? "" : " \(model.slowed.count)")
        let n = model.slowed.count
        item.button?.setAccessibilityLabel("BG Optimizer")
        item.button?.setAccessibilityValue(!model.enabled ? tr("off") : (model.settings.observeOnly ? tr("observing only")
            : (n == 0 ? tr("on, nothing slowed") : trPlural("on, jobs slowed", n))))
    }

    /// Left click: the panel. Right click or control click: the plain menu (also a way in if the icon is crowded out).
    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            item.menu = menu
            item.button?.performClick(nil)
        } else if popover.isShown {
            popover.performClose(nil)
        } else if let button = item.button {
            model.objectWillChange.send()                 // refresh "slowed 4 minutes ago"
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func menuDidClose(_ menu: NSMenu) { item.menu = nil }

    /// Switch a startup item of yours on or off for the next login. The checks are made again inside StartupControlAction.
    /// Move a driver file to the backup folder. Only with Administrator actions on; macOS asks for the password and every rule is checked again inside.
    private func removeDriver(_ item: DriverItem) {
        guard model.settings.adminActions else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let backup = try AdminActions.removeDriver(item)
                self?.log.write("DRIVER", "\(item.path ?? item.identifier) moved to \(backup) by you, with your administrator password")
                DispatchQueue.main.async {
                    self?.activity.drivers.removeAll { $0.id == item.id }
                    self?.activity.showNotice(tr("Moved “%@” to %@.", item.name, backup), error: false)
                    self?.activity.refreshDrivers()
                }
            } catch {
                var key = "Nothing changed: the password was not given, or macOS refused."
                if let e = error as? AdminError { switch e { case .notAllowed(let k), .failed(let k): key = k } }
                self?.log.write("REFUSED", "driver \(item.identifier): \(key)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(tr("Could not remove “%@”: %@", item.name, tr(key)), error: true)
                    self?.activity.refreshDrivers()
                }
            }
        }
    }

    /// A third-party launch daemon on or off for the next start; needs Administrator actions and your password.
    private func setDaemon(_ item: StartupItem, _ on: Bool) {
        guard model.settings.adminActions, let path = item.plistPath else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try AdminActions.setDaemonEnabled(label: item.label, plistPath: path, enable: on)
                self?.log.write("STARTUP", "\(item.label) daemon \(on ? "switched on" : "switched off") by you, with your administrator password (applies at the next start)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(on ? tr("“%@” will start again at the next start.", item.name)
                                                 : tr("“%@” will not start at the next start. What is running now keeps running.", item.name), error: false)
                    self?.activity.refreshStartup()
                }
            } catch {
                var key = "Nothing changed: the password was not given, or macOS refused."
                if let e = error as? AdminError { switch e { case .notAllowed(let k), .failed(let k): key = k } }
                self?.log.write("REFUSED", "daemon \(item.label): \(key)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(tr("Could not change “%@”: %@", item.name, tr(key)), error: true)
                    self?.activity.refreshStartup()          // puts the switch back to the real state
                }
            }
        }
    }

    private func setStartup(_ item: StartupItem, _ on: Bool) {
        if item.kind == .systemDaemon { setDaemon(item, on); return }
        guard let path = item.plistPath else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try StartupControlAction.setEnabled(label: item.label, plistPath: path, enable: on)
                self?.log.write("STARTUP", "\(item.label) \(on ? "switched on" : "switched off") by you (applies at the next login)")
                DispatchQueue.main.async {
                    self?.activity.setStartupEnabled(item.id, on)
                    self?.activity.showNotice(on ? tr("“%@” will start at the next login again.", item.name)
                                                 : tr("“%@” will not start at the next login. What is running now keeps running.", item.name), error: false)
                    self?.activity.refreshStartup()
                }
            } catch {
                var key = "macOS did not accept the change."
                if let e = error as? StartupError { switch e { case .notAllowed(let k), .failed(let k): key = k } }
                self?.log.write("REFUSED", "startup \(item.label): \(key)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(tr("Could not change “%@”: %@", item.name, tr(key)), error: true)
                    self?.activity.refreshStartup()          // puts the switch back to the real state
                }
            }
        }
    }

    /// Move one Storage item to the Trash. The checks are made again inside StorageAction, with a fresh look at what is running.
    private func trashStorage(_ item: StorageItem) {
        let observeOnly = model.settings.observeOnly
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let bytes = try StorageAction.moveToTrash(path: item.path, observeOnly: observeOnly, ctx: StorageScanner.currentContext())
                self?.log.write("STORAGE", "\(item.path) moved to the Trash by you (\(bytes.map { "\($0) bytes" } ?? "size not read"))")
                DispatchQueue.main.async {
                    self?.activity.storage.removeAll { $0.id == item.id }
                    self?.activity.showNotice(tr("Moved “%@” to the Trash.", item.name), error: false)
                    self?.activity.refreshStorage()
                }
            } catch {
                var key = "That item cannot be moved here."
                if let e = error as? StorageError { switch e { case .notAllowed(let k), .failed(let k): key = k } }
                self?.log.write("REFUSED", "storage \(item.path): \(key)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(tr("Could not move “%@”: %@", item.name, tr(key)), error: true)
                    self?.activity.refreshStorage()
                }
            }
        }
    }

    /// The menu of a row's "…" button, opened at the mouse.
    private func showRowMenu(_ row: ActivityRow) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Is it kept alive by an agent of your session? (Asked of launchd when the menu opens: one quick `launchctl list`.)
        let agent = Respawn.keptAliveAgent(forPid: row.pid, name: row.quitBundle.map { AppControl.displayName($0) } ?? row.protectName)
        for entry in rowMenuEntries(row, keptAliveBy: agent) {
            switch entry {
            case .separator: menu.addItem(.separator())
            case let .item(title, enabled, action):
                let item = ClosureMenuItem(title: title) { [weak self] in
                    guard let self = self else { return }
                    switch action {
                    case .restore: self.engine.release(row.pid)
                    case .slow: self.engine.slowManually(pid: row.pid, start: row.start, confirmedInteractive: false)
                    case .askToSlow: self.activity.pending = row
                    case .protect(let name): self.protectApp(name)
                    case .unprotect(let name): self.unprotectApp(name)
                    case .alwaysSlow(let name): self.setAlwaysSlow(name, true)
                    case .stopAlwaysSlow(let name): self.setAlwaysSlow(name, false)
                    case .quit(let bundle): self.activity.pendingQuit = bundle
                    case .showStartup(let name): self.activity.select(.startup); self.activity.query = name
                    case .stopRestarting(let a): self.activity.pendingAgentOff = a
                    case .none: break
                    }
                }
                item.isEnabled = enabled
                menu.addItem(item)
            }
        }
        // Open to the left of the button, so the menu stays over the window instead of hanging off its right edge.
        let mouse = NSEvent.mouseLocation
        menu.popUp(positioning: nil, at: NSPoint(x: mouse.x - menu.size.width + 22, y: mouse.y + 2), in: nil)
    }

    /// "Never slow this app": adds it to your protected list (Settings > Protected apps). The engine releases it if it was slowed.
    /// Add an app to, or take it off, "always slow in the background".
    private func setAlwaysSlow(_ name: String, _ on: Bool) {
        var s = model.settings
        if on {
            guard !name.isEmpty, !s.backgroundApps.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            s.backgroundApps.append(name)
        } else {
            s.backgroundApps.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        model.settings = s
        log.write("ALWAYS", "\(name) \(on ? "added to" : "removed from") the always-slow-in-the-background list")
        activity.showNotice(on ? tr("“%@” will be slowed whenever it is not in front.", name) : tr("“%@” is no longer slowed in the background.", name), error: false)
    }

    /// Quit an app the way ⌘Q does (it may ask to save), after you confirmed. Never forced. Checked again here: it must still be
    /// running from that bundle, and the bundle must still be one this app lets you quit.
    private func quitApp(_ bundle: String) {
        let own = Bundle.main.bundleURL.path
        guard AppControl.quittableBundle(path: bundle + "/Contents", ownBundle: own) == bundle,
              let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == bundle }) else {
            activity.showNotice(tr("That app is not running any more, or cannot be quit from here."), error: true); return
        }
        let name = plainText(app.localizedName ?? AppControl.displayName(bundle))
        log.write("QUIT", "asked \(name) to quit, like Command-Q (you confirmed)")
        let oldPid = app.processIdentifier
        guard app.terminate() else { activity.showNotice(tr("macOS did not pass the request on to “%@”.", name), error: true); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if app.isTerminated { self?.checkRespawn(bundle: bundle, oldPid: oldPid, name: name, triesLeft: 2) }
            else { self?.activity.showNotice(tr("“%@” is still open: it may be asking you to save something.", name), error: false) }
        }
    }

    /// After a quit: did the app come back by itself? launchd may wait up to 10 seconds before it restarts a job, so look twice more.
    private func checkRespawn(bundle: String, oldPid: Int32, name: String, triesLeft: Int) {
        let again = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL.path == bundle && $0.processIdentifier != oldPid }
        guard let back = again else {
            if triesLeft > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.checkRespawn(bundle: bundle, oldPid: oldPid, name: name, triesLeft: triesLeft - 1) }
            } else {
                activity.showNotice(tr("Quit “%@”.", name), error: false)
            }
            return
        }
        let pid = back.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let agent = Respawn.keptAliveAgent(forPid: pid, name: name)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.log.write("RESPAWN", "\(name) came back by itself after you quit it\(agent.map { "; restarted by \($0.label)" } ?? "")")
                if let a = agent { self.activity.pendingAgentOff = a }
                else { self.activity.showNotice(tr("“%@” started again by itself; macOS did not say what restarted it.", name), error: true) }
            }
        }
    }

    /// Switch an agent off for you, and stop it now if you asked: the same rules as the Startup tab's switch, checked again.
    private func stopAgent(_ a: AgentRef, stopNow: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try StartupControlAction.setEnabled(label: a.label, plistPath: a.plistPath, enable: false, stopNow: stopNow)
                self?.log.write("STARTUP", "\(a.label) switched off by you\(stopNow ? " and stopped now" : " (applies at the next login)")")
                DispatchQueue.main.async {
                    self?.activity.showNotice(stopNow ? tr("“%@” is switched off and stopped. It will not start by itself again until you switch it back on.", a.name)
                                                      : tr("“%@” will not start at the next login. What is running now keeps running.", a.name), error: false)
                    self?.activity.refreshStartup()
                }
            } catch {
                var key = "macOS did not accept the change."
                if let e = error as? StartupError { switch e { case .notAllowed(let k), .failed(let k): key = k } }
                self?.log.write("REFUSED", "startup \(a.label): \(key)")
                DispatchQueue.main.async {
                    self?.activity.showNotice(tr("Could not change “%@”: %@", a.name, tr(key)), error: true)
                    self?.activity.refreshStartup()
                }
            }
        }
    }

    /// Several Storage items to the Trash, one by one; each goes through every rule again. Then one summary.
    private func trashStorageItems(_ items: [StorageItem]) {
        let observeOnly = model.settings.observeOnly
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ctx = StorageScanner.currentContext()
            var moved = 0, skipped = 0, bytes: Int64 = 0
            for item in items {
                do {
                    let b = try StorageAction.moveToTrash(path: item.path, observeOnly: observeOnly, ctx: ctx)
                    moved += 1; bytes += b ?? 0
                    self?.log.write("STORAGE", "\(item.path) moved to the Trash by you (safe cleanup)")
                } catch {
                    skipped += 1
                    self?.log.write("REFUSED", "storage \(item.path): safe cleanup skipped it")
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                self.activity.showNotice(skipped == 0 ? tr("Moved %d items (%@) to the Trash.", moved, size)
                                                      : tr("Moved %d items (%@) to the Trash; %d skipped (in use or changed).", moved, size, skipped), error: skipped > 0 && moved == 0)
                self.activity.refreshStorage()
            }
        }
    }

    /// System Settings > Battery, where Low Power Mode is switched on (this app never changes it itself).
    static func openBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    /// The Processes tab, busiest by energy first.
    private func showEnergy() {
        showActivity()
        activity.select(.processes)
        activity.sortOrder = [KeyPathComparator(\ActivityRow.watts, order: .reverse)]
    }

    /// The fast-drain warning as a macOS notification too (asked for once; if you say no, the panel still shows it).
    private func postDrainNotification(_ alert: DrainAlert) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let c = UNMutableNotificationContent()
            c.title = tr("Battery going down fast")
            c.body = tr("About %d%% an hour.", Int(alert.perHour.rounded())) + (alert.topApps.isEmpty ? "" : " " + tr("Most energy: %@.", alert.topApps.joined(separator: ", ")))
            center.add(UNNotificationRequest(identifier: "bgopt.drain", content: c, trigger: nil))
        }
    }

    private func protectApp(_ name: String) {
        var s = model.settings
        guard !name.isEmpty, !s.protectedApps.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        s.protectedApps.append(name)
        model.settings = s
        log.write("PROTECT", "\(name) added to the protected list")
        activity.showNotice(tr("“%@” will never be slowed.", name), error: false)
    }

    private func unprotectApp(_ name: String) {
        var s = model.settings
        s.protectedApps.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        model.settings = s
        log.write("PROTECT", "\(name) removed from the protected list")
        activity.showNotice(tr("“%@” removed from the protected list.", name), error: false)
    }

    /// Switch the language live: the SwiftUI windows redraw themselves; titles, the menu-bar item and menu are updated here.
    private func applyLanguage(_ language: AppLanguage) {
        L10n.apply(language)
        activity.language = L10n.code
        activityWindow?.title = tr("Activity")
        firstRunWindow?.title = tr("Welcome to BG Optimizer")
        installMainMenu()
        refreshIcon()
    }

    private func refreshLogin() { model.loginEnabled = SMAppService.mainApp.status == .enabled }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshLogin()
        menu.removeAllItems()
        let head = NSMenuItem(title: model.enabled ? tr("BG Optimizer is on") : tr("BG Optimizer is off"), action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)

        let toggle = NSMenuItem(title: tr("Optimize background jobs"), action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = model.enabled ? .on : .off
        menu.addItem(toggle)
        menu.addItem(.separator())

        if model.enabled {
            let line = NSMenuItem(title: model.slowed.isEmpty ? tr("Nothing slowed down") : tr("Slowed down (low priority):"), action: nil, keyEquivalent: "")
            line.isEnabled = false
            menu.addItem(line)
            for s in model.slowed.prefix(8) {
                let row = NSMenuItem(title: "   \(s.name)", action: nil, keyEquivalent: "")
                row.isEnabled = false
                menu.addItem(row)
            }
            if !model.slowed.isEmpty {
                let give = NSMenuItem(title: tr("Give everything back now"), action: #selector(giveBack), keyEquivalent: "")
                give.target = self
                menu.addItem(give)
            }
            menu.addItem(.separator())
        }

        let activityItem = NSMenuItem(title: tr("Activity…"), action: #selector(showActivity), keyEquivalent: "y")
        activityItem.target = self
        menu.addItem(activityItem)
        let settings = NSMenuItem(title: tr("Settings…"), action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let login = NSMenuItem(title: tr("Launch at login"), action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = model.loginEnabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: tr("Quit BG Optimizer"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleEnabled() { model.enabled.toggle() }
    @objc private func giveBack() { engine.releaseAll() }
    @objc private func toggleLogin() { setLogin(SMAppService.mainApp.status != .enabled) }

    private func setLogin(_ on: Bool) {
        let svc = SMAppService.mainApp
        guard on != (svc.status == .enabled) else { return }
        do {
            log.write("LOGIN", "launch at login \(on ? "on" : "off") (changed in the app)")
            if on { try svc.register() } else { try svc.unregister() }
        } catch {
            let a = NSAlert()
            a.messageText = tr("Could not change Launch at login")
            a.informativeText = "\(error.localizedDescription)\n\n" + tr("Tip: run the app from ~/Applications (see README).")
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
        if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refreshLogin()
    }

    @objc private func showActivity() {
        if activityWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = tr("Activity")
            let actions = ActivityActions(
                slow: { [weak self] row, confirmed in self?.engine.slowManually(pid: row.pid, start: row.start, confirmedInteractive: confirmed) },
                restore: { [weak self] pid in self?.engine.release(pid) },
                protect: { [weak self] name in self?.protectApp(name) },
                unprotect: { [weak self] name in self?.unprotectApp(name) },
                clearLog: { [weak self] in
                    self?.log.clear()
                    self?.activity.logText = ""
                    self?.activity.showNotice(tr("Log cleared."), error: false)
                },
                showMenu: { [weak self] row in self?.showRowMenu(row) },
                setStartup: { [weak self] item, on in self?.setStartup(item, on) },
                openLoginSettings: { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) },
                trashStorage: { [weak self] item in self?.trashStorage(item) },
                trashMany: { [weak self] items in self?.trashStorageItems(items) },
                quitApp: { [weak self] bundle in self?.quitApp(bundle) },
                stopAgent: { [weak self] agent, stopNow in self?.stopAgent(agent, stopNow: stopNow) },
                revealStorage: { item in
                    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
                    if item.path.hasPrefix(home + "/") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                },
                removeDriver: { [weak self] item in self?.removeDriver(item) },
                revealDriver: { item in
                    // only a file this app listed (inside the two driver folders), shown in Finder; nothing is opened or run
                    guard let path = item.path, [AdminActions.kextDir, AdminActions.helperDir].contains(URL(fileURLWithPath: path).deletingLastPathComponent().path) else { return }
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                })
            w.contentView = NSHostingView(rootView: ActivityView(model: activity, actions: actions))
            w.contentMinSize = NSSize(width: 600, height: 440)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            activityWindow = w
        }
        resumeActivity()
        showDockPresence()
        activityWindow?.makeKeyAndOrderFront(nil)
    }

    private func showFirstRun() {
        if firstRunWindow == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = tr("Welcome to BG Optimizer")
            w.contentView = NSHostingView(rootView: FirstRunView(draft: firstRunDraft, model: model, onStart: { [weak self] in self?.finishFirstRun() }))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            firstRunWindow = w
        }
        showDockPresence()
        firstRunWindow?.makeKeyAndOrderFront(nil)
    }

    /// Applies the welcome choices. Closing the window without choosing leaves everything off and does not ask again.
    private func finishFirstRun() {
        var s = model.settings
        s.observeOnly = firstRunDraft.observeOnly
        model.settings = s
        model.enabled = true
        if firstRunDraft.openAtLogin { setLogin(true) }
        log.write("WELCOME", "started in \(s.observeOnly ? "observe-only" : "optimizing") mode")
        firstRunWindow?.close()
    }

    /// Dev aid: opens the Activity window, visits every tab, minimizes it, restores it and closes it, writing what the app does at each
    /// step to the log. Each step waits until the one before has really happened (a tab's data arrived, the window changed state, the
    /// app went back to menu-bar-only) and then a moment more, so a slow or busy machine only makes the test longer. It cannot run a
    /// check before the thing it checks has happened (fixed clock times did exactly that on a slow shared CI runner).
    private func runWindowSelfTest() {
        func state(_ label: String) {
            let w = activityWindow
            let policy = NSApp.activationPolicy() == .regular ? "regular (Dock icon)" : "accessory (menu bar only)"
            log.write("SELFTEST", "\(label): \(policy), minimized=\(w?.isMiniaturized ?? false), visible=\(w?.isVisible ?? false), "
                      + "refreshTimer=\(activity.isRefreshing), engineBuildsRows=\(engine.activityEnabled), startupItems=\(activity.startup.count), storageItems=\(activity.storage.count), driverItems=\(activity.drivers.count), thermalRead=\(activity.thermal != nil), thermalSensors=\(activity.thermal?.sensors.count ?? -1), thermalFans=\(activity.thermal?.fans.count ?? -1), powerRead=\(activity.power != nil), powerLogRead=\(activity.power?.logRead ?? false), powerSessions=\(activity.power?.sessions.count ?? -1), mainMenuTitles=\(NSApp.mainMenu?.items.map { $0.title } ?? [])")
        }
        let a = activity
        var steps: [(wait: Double, action: () -> Void, until: () -> Bool)] = []
        func step(_ wait: Double, _ action: @escaping () -> Void, until: @escaping () -> Bool = { true }) { steps.append((wait, action, until)) }
        step(0.5) { state("start (nothing open)") }
        step(0.5) { self.showActivity() }
        step(0.3, { a.select(.startup) }, until: { !a.startupLoading })                    // reads the real startup list (about 3 s)
        step(0.3) { state("Startup tab loaded") }
        step(0.1, { a.select(.storage) }, until: { !a.storageLoading })                    // reads your Library (read only)
        step(0.3) { state("Storage tab loaded") }
        step(0.1, { a.select(.drivers) }, until: { !a.driversLoading })                    // lists system extensions and helper tools (read only)
        step(0.3) { state("Drivers tab loaded") }
        step(0.1, { a.select(.fans) }, until: { a.thermal != nil })                        // reads the fans and sensors (read only)
        step(0.3) { state("Fans tab loaded") }
        step(0.1, { a.select(.battery) }, until: { !a.powerLoading && a.power != nil })    // reads macOS's power log with pmset (about 2 s, read only)
        step(0.3) { state("Battery tab loaded") }
        step(0.3, { self.activityWindow?.miniaturize(nil) }, until: { (self.activityWindow?.isMiniaturized ?? false) && !a.isRefreshing })
        step(0.5) { state("window minimized") }
        step(0.3, { self.activityWindow?.deminiaturize(nil) }, until: { !(self.activityWindow?.isMiniaturized ?? true) && a.isRefreshing })
        step(0.5) { state("window restored") }
        step(0.3, { self.activityWindow?.close() }, until: { NSApp.activationPolicy() != .regular })
        step(0.5) { state("window closed") }
        step(0.3) { NSApp.terminate(nil) }
        func run(_ i: Int) {
            guard i < steps.count else { return }
            let s = steps[i]
            DispatchQueue.main.asyncAfter(deadline: .now() + s.wait) {
                s.action()
                let giveUp = Date().addingTimeInterval(20)                                  // a step that never completes is reported by its check, not waited on forever
                func poll() {
                    if s.until() || Date() > giveUp { run(i + 1) } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll) }
                }
                poll()
            }
        }
        run(0)
    }

    // MARK: Dock icon, menu bar and window lifecycle

    /// While one of our windows is open (or minimized) the app behaves like a normal app: Dock icon, menu bar, ⌘-Tab,
    /// and the minimized window carries the app icon. With no window left it goes back to a menu-bar-only app.
    private func showDockPresence() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateDockPresence() {
        let open = [window, activityWindow, firstRunWindow].contains { $0.map { $0.isVisible || $0.isMiniaturized } ?? false }
        if !open, NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }

    /// The Activity window only works (samples, rows, timers) while it can be seen.
    private func resumeActivity() {
        activity.start()
        engine.setActivity(true)
    }

    private func pauseActivity() {
        activity.stop()
        engine.setActivity(false)
    }

    func windowDidMiniaturize(_ n: Notification) { if (n.object as? NSWindow) === activityWindow { pauseActivity() } }
    func windowDidDeminiaturize(_ n: Notification) { if (n.object as? NSWindow) === activityWindow { resumeActivity() } }

    /// Covered by other windows or on another Space: nothing to draw, so nothing to compute.
    func windowDidChangeOcclusionState(_ n: Notification) {
        guard let w = n.object as? NSWindow, w === activityWindow, !w.isMiniaturized else { return }
        if w.occlusionState.contains(.visible) { resumeActivity() } else { pauseActivity() }
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        if w === activityWindow {
            pauseActivity()
        } else if w === firstRunWindow {
            UserDefaults.standard.set(true, forKey: "didOnboard")
        }
        DispatchQueue.main.async { self.updateDockPresence() }
    }

    /// A real main menu. Without one, ⌘C ⌘V ⌘A do not work in the text fields, and ⌘W ⌘M ⌘Q do nothing.
    private func installMainMenu() {
        let name = "BG Optimizer"
        let main = NSMenu()
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "", mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            menu.addItem(item)
        }
        func submenu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenuItem {
            let menu = NSMenu(title: title)
            build(menu)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        main.addItem(submenu(name) { m in
            add(m, tr("About %@", name), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
            m.addItem(.separator())
            add(m, tr("Settings…"), #selector(showSettings), ",", target: self)
            m.addItem(.separator())
            add(m, tr("Hide %@", name), #selector(NSApplication.hide(_:)), "h", target: NSApp)
            add(m, tr("Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", mods: [.command, .option], target: NSApp)
            add(m, tr("Show All"), #selector(NSApplication.unhideAllApplications(_:)), target: NSApp)
            m.addItem(.separator())
            add(m, tr("Quit %@", name), #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        })
        main.addItem(submenu(tr("Edit")) { m in
            add(m, tr("Undo"), Selector(("undo:")), "z")
            add(m, tr("Redo"), Selector(("redo:")), "z", mods: [.command, .shift])
            m.addItem(.separator())
            add(m, tr("Cut"), #selector(NSText.cut(_:)), "x")
            add(m, tr("Copy"), #selector(NSText.copy(_:)), "c")
            add(m, tr("Paste"), #selector(NSText.paste(_:)), "v")
            add(m, tr("Select All"), #selector(NSText.selectAll(_:)), "a")
        })
        main.addItem(submenu(tr("View")) { m in
            add(m, tr("Activity…"), #selector(showActivity), "y", target: self)
        })
        let windowItem = submenu(tr("Window")) { m in
            add(m, tr("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, tr("Zoom"), #selector(NSWindow.performZoom(_:)))
            add(m, tr("Close"), #selector(NSWindow.performClose(_:)), "w")
            m.addItem(.separator())
            add(m, tr("Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)), target: NSApp)
        }
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowItem.submenu
    }

    @objc private func showSettings() {
        if window == nil {
            let actions = SettingsActions(
                setLogin: { [weak self] in self?.setLogin($0) },
                giveBack: { [weak self] in self?.engine.releaseAll() })
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "BG Optimizer"
            w.contentView = NSHostingView(rootView: SettingsView(model: model, actions: actions))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        refreshLogin()
        showDockPresence()
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Dev aid: draw the panel in each state to PNG files (<prefix>-<state>.png), then exit. Starts no engine and touches no saved settings,
/// so it is safe to run while the real app is running.
func snapshotPanel(prefix: String) -> Never {
    let jobs = [Slowed(pid: 4182, start: 0, name: "HandBrakeCLI", since: Date().addingTimeInterval(-240), cpu: 96),
                Slowed(pid: 4190, start: 0, name: "ffmpeg", since: Date().addingTimeInterval(-420), cpu: 88)]
    let noop = PanelActions(restore: { _ in }, giveBack: {}, openSettings: {}, openActivity: {}, quit: {})
    let cases: [(String, AppModel, NSAppearance.Name)] = [
        ("active-light", AppModel(previewEnabled: true, slowed: jobs), .aqua),
        ("active-dark", AppModel(previewEnabled: true, slowed: jobs), .darkAqua),
        ("calm-light", AppModel(previewEnabled: true), .aqua),
        ("off-light", AppModel(previewEnabled: false), .aqua),
        ("observe-light", AppModel(previewEnabled: true, observeOnly: true), .aqua),
        ("boost-light", { let m = AppModel(previewEnabled: true, slowed: jobs); m.boost = Boost(name: "Baldur's Gate 3"); return m }(), .aqua),
        ("boost-dark", { let m = AppModel(previewEnabled: true); m.boost = Boost(name: "LM Studio"); return m }(), .darkAqua),
        ("drain-light", { let m = AppModel(previewEnabled: true); m.drainAlert = DrainAlert(perHour: 24, topApps: ["Microsoft Edge", "Code"], date: Date()); return m }(), .aqua),
    ]
    for (name, model, appearance) in cases {
        let host = NSHostingView(rootView: PanelView(model: model, actions: noop))
        let size = host.fittingSize
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: appearance)
        w.backgroundColor = .windowBackgroundColor
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        // The captured view has no background of its own (it would be white, unreadable in dark mode),
        // so give it the window color resolved for this appearance.
        var bg = NSColor.windowBackgroundColor.cgColor
        w.effectiveAppearance.performAsCurrentDrawingAppearance { bg = NSColor.windowBackgroundColor.cgColor }
        host.wantsLayer = true
        host.layer?.backgroundColor = bg
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(name).png"))
            }
        }
    }
    exit(0)
}

/// Dev aid: draw the Activity window (three states) and the welcome screen to PNG files, then exit.
/// Uses sample data, starts no engine and touches no saved settings.
func snapshotActivityAndWelcome(prefix: String) -> Never {
    func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, to path: String) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: appearance)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        var bg = NSColor.windowBackgroundColor.cgColor
        w.effectiveAppearance.performAsCurrentDrawingAppearance { bg = NSColor.windowBackgroundColor.cgColor }
        host.wantsLayer = true
        host.layer?.backgroundColor = bg
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
    let noActions = ActivityActions(slow: { _, _ in }, restore: { _ in }, protect: { _ in }, unprotect: { _ in }, clearLog: {}, showMenu: { _ in }, setStartup: { _, _ in }, openLoginSettings: {},
                                  trashStorage: { _ in }, revealStorage: { _ in }, removeDriver: { _ in }, revealDriver: { _ in })
    let status = SystemStatus(cpuLoad: 38, cores: 8, memoryUsedGB: 9.8, memoryTotalGB: 16, pressure: .elevated, thermal: .nominal,
                              lowPowerMode: true,
                              battery: BatteryStatus(percent: 63, charging: false, onAC: false, minutesRemaining: 512, health: "Good",
                                                     maxCapacity: "85%", cycles: 670),
                              storageFreeGB: 608, storageTotalGB: 994, gpuLoad: 72)
    func row(_ pid: Int32, _ name: String, _ cpu: Double, _ status: JobStatus, _ detail: String,
             access: ManualAccess = .ok, lock: String? = nil, restore: Bool = false, protect: Bool = true, entry: String? = nil, mem: Double = 80) -> ActivityRow {
        ActivityRow(pid: pid, start: 1, name: name, protectName: name, userEntry: entry, cpu: cpu, status: status, detail: detail, access: access,
                    confirmText: nil, lockReason: lock, canRestore: restore, canProtect: protect, memBytes: UInt64(mem * 1e6),
                    watts: cpu / 40, pShare: cpu > 50 ? 0.85 : 0.2)
    }
    let rows = [
        row(1, "HandBrakeCLI", 96, .slowed, tr("Slowed %@", ago(Date().addingTimeInterval(-240))), access: .locked, restore: true),
        row(2, "ffmpeg", 88, .watching, tr("Busy for %d of %d seconds", 40, 60)),
        row(3, "Google Chrome Helper (Renderer)", 71, .leftAlone, tr("Never slowed: %@", tr("Browser")), access: .confirm),
        row(4, "ollama", 64, .protected_, tr("Local AI host"), access: .locked, lock: tr("Local AI host"), protect: false),
        row(5, "node", 52, .wouldSlow, tr("Would be slowed"), access: .locked, lock: tr("Turn off Observe only to change jobs")),
        row(6, "python3", 12, .normal, tr("Below the busy threshold")),
        row(7, "Blender", 3, .protected_, tr("On your protected list"), access: .locked, lock: tr("On your protected list"), protect: false, entry: "blender"),
        row(8, "Finder", 1, .protected_, tr("System or this app"), access: .locked, lock: tr("System or this app"), protect: false),
        row(9, "mdworker_shared", 0, .normal, tr("Below the busy threshold")),
    ]
    let log = "2:14:09 PM  SLOWED   HandBrakeCLI (pid 4182) 96%, busy for 60s\n2:11:02 PM  NORMAL   Xcode Build Service (pid 2950) now in the foreground\n1:52:40 PM  START    Apple M1, threshold 50% for 12x5s"
    let size = NSSize(width: 1040, height: 680)
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-light.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true), actions: noActions), size: size, appearance: .darkAqua, to: "\(prefix)-activity-dark.png")
    render(ActivityView(model: ActivityModel(rows: [], system: status, engineOn: false), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-off.png")
    func item(_ label: String, _ name: String, _ dev: String?, _ kind: StartupKind, _ when: String, _ on: Bool?, _ run: Bool?, _ control: StartupControl) -> StartupItem {
        StartupItem(label: label, name: name, developer: dev, kind: kind, startsWhen: when, enabled: on, running: run, control: control, plistPath: "/x")
    }
    let startup = [
        item("com.google.GoogleUpdater.wake", "GoogleUpdater", nil, .userAgent, trkey("On a schedule"), true, false, .toggle),
        item("com.openai.atlas.update-helper", "ChatGPT Atlas", nil, .userAgent, trkey("At login, then on a schedule"), true, false, .toggle),
        item("homebrew.mxcl.ollama", "ollama", nil, .userAgent, trkey("At login, kept running"), false, false, .toggle),
        item("com.grammarly.ProjectLlama.UpdateService", "Grammarly Desktop Update Service", nil, .userAgent, trkey("At login, kept running"), false, false,
             .settingsOnly(trkey("Switched off in System Settings: turn it back on there"))),
        { var c = item("com.piriform.CCleaner", "CCleaner", "Piriform Ltd", .systemAgent, trkey("At login, kept running"), true, true, .toggle); c.restartsItself = true; return c }(),
        item("com.microsoft.update.agent", "Microsoft AutoUpdate", "Microsoft AutoUpdate", .systemAgent, trkey("At login, then on a schedule"), true, nil,
             .settingsOnly(trkey("Needs an administrator: use System Settings"))),
        item("com.microsoft.fresno", "Microsoft Defender", "Microsoft Defender", .systemDaemon, trkey("At login, kept running"), true, nil, .locked(trkey("Security tool"))),
        item("com.piriform.ccleaner.services.xpc", "CCleaner", "Piriform Ltd", .systemDaemon, trkey("On demand"), true, nil,
             .settingsOnly(trkey("Needs an administrator: use System Settings"))),
        item("com.alexxxela.bgoptimizer", "BG Optimizer", nil, .loginItem, trkey("At login"), true, nil, .locked(trkey("This app: use Launch at login in Settings"))),
        item("com.reverso.launcher", "Reverso", nil, .loginItem, trkey("At login"), true, nil, .settingsOnly(trkey("Managed in System Settings"))),
    ]
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .startup, startup: startup), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-startup.png")
    func store(_ name: String, _ sub: String, _ kind: StorageKind, _ mb: Double?, _ note: String, _ arg: String? = nil, lock: String? = nil) -> StorageItem {
        StorageItem(name: name, path: "/Users/you/Library/\(sub)/\(name)", kind: kind, bytes: mb.map { Int64($0 * 1e6) }, note: note, noteArg: arg, lock: lock)
    }
    let storage = [
        store("net.protected.macos.TotalAV", "Application Support", .leftover, 275, StorageScanner.noteLeftover, "protected"),
        store("com.google.Chrome", "Caches", .cache, 812, StorageScanner.noteCache, lock: StorageScanner.lockRunning),
        store("MyApp-bkqvrnhxmq", "Developer/Xcode/DerivedData", .developer, 640, StorageScanner.noteDeveloper),
        store("Homebrew", "Caches", .cache, 188, StorageScanner.noteCache),
        store("Zoom", "Logs", .log, 21, StorageScanner.noteLog),
        store("com.malwarebytes.mbam", "Application Support", .leftover, 0.004, StorageScanner.noteLeftover, "malwarebytes"),
        store("com.eset.agent.finderextension", "Containers", .leftover, nil, StorageScanner.noteLeftover, "eset"),
        store("com.swiftlydetecting.agent.plist", "Preferences", .leftover, 0.004, StorageScanner.noteLeftover, "swiftlydetecting"),
    ]
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .storage, storage: storage), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-storage.png")
    func drv(_ name: String, _ id: String, _ kind: DriverKind, _ info: String?, _ status: DriverStatus, _ detail: String, _ arg: String? = nil) -> DriverItem {
        DriverItem(name: name, identifier: id, kind: kind, info: info, status: status, detail: detail, detailArg: arg,
                   path: kind == .systemExtension ? nil : (kind == .kernelExtension ? "/Library/Extensions/" : "/Library/PrivilegedHelperTools/") + id)
    }
    let drivers = [
        drv("Malwarebytes Engine", "com.malwarebytes.mbam.engine.sys.ext", .systemExtension, "5.26.1", .probablyUnused, DriverScanner.detailProbablyUnused, "malwarebytes"),
        drv("Mac Monitor Security Extension", "com.swiftlydetecting.agent.securityextension", .systemExtension, "2.1.0", .probablyUnused, DriverScanner.detailProbablyUnused, "swiftlydetecting"),
        drv("Acme Audio Driver", "com.acme.audio", .kernelExtension, "3.0", .legacy, DriverScanner.detailLegacy),
        drv("com.acme.updater.helper", "com.acme.updater.helper", .helperTool, "2024-12-04", .makerAppMissing, DriverScanner.detailMakerMissing, "acme"),
        drv("Karabiner VirtualHID", "org.pqrs.Karabiner-DriverKit-VirtualHIDDevice", .systemExtension, "1.0.0", .pending, DriverScanner.detailWaiting),
        drv("ProtonVPN WireGuard", "ch.protonvpn.mac.WireGuard-Extension", .systemExtension, "5.1.0", .enabled, DriverScanner.detailEnabled, "protonvpn"),
        drv("com.adobe.ARMDC.Communicator", "com.adobe.ARMDC.Communicator", .helperTool, "2024-12-04", .installed, DriverScanner.detailInstalled, "adobe"),
    ]
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .drivers, drivers: drivers), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-drivers.png")
    let adminDrivers = ActivityModel(rows: rows, system: status, engineOn: true, tab: .drivers, drivers: drivers)
    adminDrivers.adminActions = true
    render(ActivityView(model: adminDrivers, actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-drivers-admin.png")
    render(ActivityView(model: adminDrivers, actions: noActions), size: size, appearance: .darkAqua, to: "\(prefix)-activity-drivers-admin-dark.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .drivers, drivers: drivers), actions: noActions), size: size, appearance: .darkAqua, to: "\(prefix)-activity-drivers-dark.png")
    let expanded = ActivityModel(rows: rows, system: status, engineOn: true, tab: .drivers, drivers: drivers)
    expanded.openBanners = [.drivers]                // the explanation opened with "More"
    render(ActivityView(model: expanded, actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-drivers-expanded.png")
    func sensors(_ pairs: [(String, Double)]) -> [TempSensor] {
        pairs.enumerated().compactMap { ThermalAnalysis.sensor(id: $0.offset, name: $0.element.0, celsius: $0.element.1) }
    }
    let temps = sensors([("PMU tdie1", 62.4), ("PMU tdie2", 64.0), ("PMU2 tdie1", 63.1), ("pACC MTR Temp Sensor2", 71.2), ("pACC MTR Temp Sensor9", 88.1),
                         ("pACC MTR Temp Sensor10", 70.4), ("eACC MTR Temp Sensor0", 55.0), ("GPU MTR Temp Sensor1", 48.3), ("ANE MTR Temp Sensor1", 40.0),
                         ("SOC MTR Temp Sensor0", 52.0), ("gas gauge battery", 36.0), ("gas gauge battery", 36.5), ("NAND CH0 temp", 41.5),
                         ("PMU tdev1", 45.0), ("PMU TP3w", 47.2)])
    let oneFan = ThermalReadout(fans: [FanReading(index: 0, rpm: 3120, minRPM: 1199, maxRPM: 7199, targetRPM: 0, manual: false)],
                                sensors: temps, fanCount: 1, smcAvailable: true, sensorsAvailable: true)
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans, thermal: oneFan), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-fans.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans, thermal: oneFan), actions: noActions), size: size, appearance: .darkAqua, to: "\(prefix)-activity-fans-dark.png")
    let everySensor = ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans,
                                    thermal: ThermalReadout(fans: [FanReading(index: 0, rpm: 6400, minRPM: 1199, maxRPM: 7199, targetRPM: 6500, manual: true),
                                                                   FanReading(index: 1, rpm: 0, minRPM: 1199, maxRPM: 7199, targetRPM: 0, manual: false)],
                                                            sensors: temps + sensors([("PMU tdie3", 101.0), ("gas gauge battery", 47.0)]), fanCount: 2, smcAvailable: true, sensorsAvailable: true))
    everySensor.showAllSensors = true
    everySensor.openBanners = [.fans]
    render(ActivityView(model: everySensor, actions: noActions), size: NSSize(width: 760, height: 900), appearance: .aqua, to: "\(prefix)-activity-fans-everything.png")
    let fanless = ThermalReadout(fans: [], sensors: temps, fanCount: 0, smcAvailable: true, sensorsAvailable: true)
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans, thermal: fanless), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-fans-none.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans, thermal: ThermalReadout()), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-fans-unavailable.png")
    // A made-up week run through the real analysis: awake stretches on battery, nights asleep with dark wakes, nights on the charger.
    var week: [PowerEvent] = []
    let weekStart = Date().addingTimeInterval(-6 * 86_400)
    func evt(_ day: Int, _ hour: Double, _ kind: PowerEventKind, _ pct: Int, ac: Bool = false, _ reason: String = "") {
        week.append(PowerEvent(date: weekStart.addingTimeInterval(Double(day) * 86_400 + hour * 3600), kind: kind, percent: pct, onAC: ac, reason: reason))
    }
    for day in 0..<6 {
        let charged = day % 3 != 2                                   // two nights in three on the charger
        evt(day, 8, .wake, charged ? 100 : 97, ac: charged)
        evt(day, 12.5, .sleep, charged ? 100 : 68, ac: false, "Idle Sleep")
        evt(day, 13.5, .wake, charged ? 100 : 67)
        evt(day, 18, .sleep, charged ? 58 : 36, ac: charged, "Clamshell Sleep")
        for i in 0..<30 {                                            // dark wakes through the night
            evt(day, 18.25 + Double(i) * 0.5, .darkWake, charged ? 90 : 36, ac: charged)
            evt(day, 18.25 + Double(i) * 0.5 + 0.002, .sleep, charged ? 90 : 36, ac: charged, "Maintenance Sleep")
        }
    }
    for i in week.indices where week[i].kind == .darkWake {                  // why the Mac woke at night, as the log words it
        week[i].cause = ["NUB.SPMI0Sw3IRQ nub-spmi.0x02 rtc/SleepService", "NUB.SPMI0Sw3IRQ nub-spmi.0x02 rtc/Maintenance",
                         "smc.sysState.Wake(0x70070000) wifibt SMC.OutboxNotEmpty/"][i % 3]
    }
    for i in week.indices where week[i].kind == .wake { week[i].cause = "smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty/HID Activity" }
    let day5 = weekStart.addingTimeInterval(5 * 86_400)
    let holds = [PowerHold(process: "coreaudiod", start: day5.addingTimeInterval(14 * 3600), end: day5.addingTimeInterval(15.2 * 3600)),
                 PowerHold(process: "AddressBookSourceSync", start: day5.addingTimeInterval(16 * 3600), end: day5.addingTimeInterval(16.5 * 3600)),
                 PowerHold(process: PowerAnalysis.unverified, start: day5.addingTimeInterval(17 * 3600), end: day5.addingTimeInterval(17.2 * 3600))]
    let acts = (0..<60).map { PowerActivity(date: day5.addingTimeInterval(18.3 * 3600 + Double($0) * 600), process: ["mDNSResponder", "mDNSResponder", "cloudd", "apsd"][$0 % 4]) }
        + (0..<60).map { PowerActivity(date: weekStart.addingTimeInterval(4 * 86_400 + 18.3 * 3600 + Double($0) * 600), process: "mDNSResponder") }
    let usage = stride(from: 13.5, to: 18, by: 1.0 / 6).map { h -> UsageBucket in
        UsageBucket(t: Int(day5.addingTimeInterval(h * 3600).timeIntervalSince1970) / 600 * 600,
                    c: ["Xcode": 150, "Safari": 40, "ollama": h > 15 && h < 16 ? 420 : 0, "mds_stores": 12], f: ["Xcode": 420, "Safari": 180],
                    e: ["Xcode": 900, "Safari": 300, "ollama": h > 15 && h < 16 ? 2400 : 0])
    }
    var powerHistory = PowerAnalysis.history(events: week, now: (Date(), 83, false), logRead: true, holds: holds, activity: acts, usage: usage)
    powerHistory.batteryWh = 47.2
    let openTwo = Set(powerHistory.sessions.filter { $0.end > day5.addingTimeInterval(13 * 3600) && $0.start < day5.addingTimeInterval(19 * 3600) }
        .prefix(2).map { $0.start.timeIntervalSince1970 })
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .battery, power: powerHistory, openSessions: openTwo), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-battery.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .battery, power: powerHistory, openSessions: openTwo), actions: noActions), size: size, appearance: .darkAqua, to: "\(prefix)-activity-battery-dark.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, boost: Boost(name: "LM Studio")), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-boost.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .battery, power: PowerHistory(logRead: false)), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-battery-unavailable.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .battery, power: PowerHistoryReader.read()), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-battery-real.png")   // this Mac's own power log
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .security, security: SecurityReport.read()), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-security-real.png")   // this Mac, read only
    let small = NSSize(width: 600, height: 440)      // about the smallest size the window can be made: the table must still have room
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true), actions: noActions), size: small, appearance: .aqua, to: "\(prefix)-activity-small.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .drivers, drivers: drivers), actions: noActions), size: small, appearance: .aqua, to: "\(prefix)-activity-drivers-small.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .fans, thermal: oneFan), actions: noActions), size: small, appearance: .aqua, to: "\(prefix)-activity-fans-small.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .battery, power: powerHistory), actions: noActions), size: small, appearance: .aqua, to: "\(prefix)-activity-battery-small.png")
    render(ActivityView(model: ActivityModel(rows: rows, system: status, engineOn: true, tab: .log, log: log), actions: noActions), size: size, appearance: .aqua, to: "\(prefix)-activity-log.png")
    render(SettingsView(model: AppModel(previewEnabled: true), actions: SettingsActions(setLogin: { _ in }, giveBack: {})),
           size: NSSize(width: 520, height: 560), appearance: .aqua, to: "\(prefix)-settings-light.png")
    render(FirstRunView(draft: FirstRunDraft(), model: AppModel(previewEnabled: true), onStart: {}), size: NSSize(width: 540, height: 700), appearance: .aqua, to: "\(prefix)-welcome-light.png")
    render(FirstRunView(draft: FirstRunDraft(), model: AppModel(previewEnabled: true), onStart: {}), size: NSSize(width: 540, height: 700), appearance: .darkAqua, to: "\(prefix)-welcome-dark.png")
    exit(0)
}

// Headless mode (for testing from Terminal): BGOptimizer --headless [--threshold N] [--sustain N] [--interval S] [--seconds S] [--dry-run]
func runHeadless(_ args: [String]) -> Never {
    func value(_ flag: String) -> Double? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } }
    var cfg = Config()
    if let v = value("--threshold") { cfg.threshold = v }
    if let v = value("--sustain") { cfg.sustain = Int(v) }
    if let v = value("--interval") { cfg.interval = v }
    cfg.dryRun = args.contains("--dry-run")
    let engine = Engine(cfg, ActionLog(echo: true))
    engine.recoverFromCrash()
    installSignalHandlers(engine)
    engine.start()
    if let secs = value("--seconds") {
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { engine.shutdownSync(); exit(0) }
    }
    RunLoop.main.run()
    exit(0)
}

// Command line: BGOptimizer --login on|off|status   (same switch as "Launch at login" in the app)
if let i = CommandLine.arguments.firstIndex(of: "--login"), i + 1 < CommandLine.arguments.count {
    let svc = SMAppService.mainApp
    switch CommandLine.arguments[i + 1] {
    case "on": try? svc.register()
    case "off": try? svc.unregister()
    default: break
    }
    print("launch at login:", svc.status == .enabled ? "on" : "off")
    exit(0)
}

// Dev aid: --lang en|uk forces a language for the snapshot options below.
if let i = CommandLine.arguments.firstIndex(of: "--lang"), i + 1 < CommandLine.arguments.count {
    L10n.apply(AppLanguage(rawValue: CommandLine.arguments[i + 1]) ?? .system)
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot-windows"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    snapshotActivityAndWelcome(prefix: CommandLine.arguments[i + 1])
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot-panel"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    snapshotPanel(prefix: CommandLine.arguments[i + 1])
}

if CommandLine.arguments.contains("--headless") { runHeadless(CommandLine.arguments) }
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()
