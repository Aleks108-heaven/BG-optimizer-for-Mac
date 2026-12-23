import AppKit
import SwiftUI

/// Tiny holder for view-local text. (@State needs a compiler macro plugin that only Xcode ships.)
final class TextBox: ObservableObject { @Published var text = "" }

struct SettingsActions {
    var setLogin: (Bool) -> Void
    var giveBack: () -> Void
}

/// Language names are always shown in their own language, so you can find yours even when the app is in the wrong one.
struct LanguagePicker: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Picker(tr("Language"), selection: $model.settings.language) {
            Text(tr("System default")).tag(AppLanguage.system)
            Text("English").tag(AppLanguage.english)
            Text("Українська").tag(AppLanguage.ukrainian)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let actions: SettingsActions

    var body: some View {
        TabView {
            GeneralTab(model: model, actions: actions).tabItem { Label(tr("General"), systemImage: "speedometer") }
            GamesTab(model: model).tabItem { Label(tr("Games and local AI"), systemImage: "gamecontroller") }
            ProtectedTab(model: model).tabItem { Label(tr("Protected apps"), systemImage: "lock.shield") }
        }
        .frame(width: 520, height: 580)
    }
}

private struct GeneralTab: View {
    @ObservedObject var model: AppModel
    let actions: SettingsActions
    private let cores = ProcessInfo.processInfo.processorCount

    var body: some View {
        Form {
            Section {
                Toggle(tr("Optimize background jobs"), isOn: $model.enabled)
                Toggle(tr("Launch at login"), isOn: Binding(get: { model.loginEnabled }, set: { actions.setLogin($0) }))
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Observe only"), isOn: $model.settings.observeOnly)
                    Text(tr("Report what would be slowed in the log, but change nothing."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Administrator actions"), isOn: $model.settings.adminActions)
                    Text(tr("Lets Drivers and Startup offer changes that need your Mac password. macOS asks for it each time; this app never sees or keeps it. Off again every time the app starts."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LanguagePicker(model: model)
            }
            Section(tr("Sensitivity")) {
                VStack(alignment: .leading) {
                    Text(tr("Slow a job when it uses more than %d%% of one core", Int(model.settings.threshold)))
                    Slider(value: $model.settings.threshold, in: 20...95, step: 5)
                    Text(tr("100%% is one full core. Cores in this Mac: %d. Lower values act sooner.", cores))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(tr("…and keeps doing it for"), selection: $model.settings.sustainSeconds) {
                    Text(trPlural("seconds", 30)).tag(30)
                    Text(trPlural("minutes", 1)).tag(60)
                    Text(trPlural("minutes", 2)).tag(120)
                    Text(trPlural("minutes", 5)).tag(300)
                }
            }
            Section(tr("On battery")) {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Slow jobs sooner on battery"), isOn: $model.settings.stricterOnBattery)
                    Text(tr("Off the charger, a job is slowed when it uses more than %d%% of a core for %d seconds (or your own setting, if it is stricter). On the charger, your setting applies.",
                            Int(Config.batteryThreshold), Config.batterySamples * 5))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Warn when the battery goes down fast"), isOn: $model.settings.drainAlerts)
                    Text(tr("When it loses %d%% an hour or more for %d minutes, the panel (and a notification, if you allow them) says so and names what used the most energy. At most every %d minutes.",
                            Int(DrainWatch().perHour), Int(DrainWatch().minutes), Int(DrainWatch().quietMinutes)))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(tr("History")) {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Remember which apps were busy"), isOn: $model.settings.recordUsage)
                    Text(tr("For the details of each Battery session: which apps used the processor and which were in front, in 10-minute slices. Only app names, kept on this Mac for 8 days. Switching it off deletes what was kept."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(tr("Right now")) {
                if !model.enabled {
                    Text(tr("Switched off. Nothing is being slowed.")).foregroundStyle(.secondary)
                } else if model.slowed.isEmpty {
                    Text(tr("Nothing slowed down.")).foregroundStyle(.secondary)
                } else {
                    ForEach(model.slowed, id: \.pid) { Text(tr("%@  (pid %d)", $0.name, Int($0.pid))) }
                    Button(tr("Give everything back now"), action: actions.giveBack)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct GamesTab: View {
    @ObservedObject var model: AppModel
    @StateObject private var problem = TextBox()       // why the last app you chose was refused

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Game & AI mode"), isOn: $model.settings.boost)
                    Text(tr("While one of the apps below is in front, other background jobs are slowed sooner: over %d%% of a core for %d seconds. The app itself is never slowed, so it gets more of the Mac.",
                            Int(Config.boostThreshold), Config.boostSamples * 5))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(tr("Apps that turn it on")) {
                if model.settings.boostApps.isEmpty {
                    Text(tr("None yet. Add a game, LM Studio, or the app you chat with a local model in."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.settings.boostApps) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                            Text(app.teamID.map { tr("Developer ID %@", $0) } ?? tr("This exact build only: add it again after an update"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .help(app.path)
                        Spacer()
                        Button { model.settings.boostApps.removeAll { $0.path == app.path } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help(tr("Remove")).accessibilityLabel(tr("Remove %@", app.name))
                    }
                }
                HStack {
                    Button(tr("Choose app…"), action: choose)
                    if !problem.text.isEmpty { Text(problem.text).font(.caption).foregroundStyle(Color.warnInk).fixedSize(horizontal: false, vertical: true) }
                }
                Text(tr("Only apps you choose here count, and only while their code signature still matches: a program cannot turn this on by calling itself a game or an AI tool."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(tr("Let local AI be slowed in the background"), isOn: $model.settings.slowLocalAI)
                    Text(tr("Off: local AI is never slowed. On: it is treated like other jobs, slowed when it stays busy and is not in front. The Mac stays cooler and quieter, but answers come more slowly. This mostly affects work on the processor; work on the graphics chip changes less."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(tr("What else lowers the load")) {
                tip("square.stack.3d.down.right", tr("A local model loads the graphics chip and memory in proportion to its size: a smaller or more compressed model (for example 4-bit) heats the Mac far less."))
                tip("memorychip", tr("Ollama keeps a model in memory for 5 minutes after the last answer, LM Studio until you eject it. Unload it when you are done to give the memory back."))
                tip("bolt.batteryblock", tr("On battery, Low Power Mode slows the chip for everything, games and AI included: cooler and quieter, but slower."))
            }
        }
        .formStyle(.grouped)
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        Label { Text(text).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
    }

    /// Pick an app (or a program file); its signature is checked before it is added.
    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application, .unixExecutable]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let made = TrustedApps.make(from: url)
        guard let app = made.app else { problem.text = tr(made.refusal ?? ""); return }
        problem.text = ""
        model.settings.boostApps.removeAll { $0.path == app.path }
        model.settings.boostApps.append(app)
    }
}

private struct ProtectedTab: View {
    @ObservedObject var model: AppModel
    @StateObject private var draft = TextBox()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Apps listed here are never slowed down, on top of the built-in protections (system, browsers, calls, audio, security tools, local AI, code editors, terminals)."))
                .font(.callout).foregroundStyle(.secondary)
            List {
                if model.settings.protectedApps.isEmpty {
                    Text(tr("No extra apps yet.")).foregroundStyle(.secondary)
                }
                ForEach(model.settings.protectedApps, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Button { model.settings.protectedApps.removeAll { $0 == name } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help(tr("Remove"))
                            .accessibilityLabel(tr("Remove"))
                    }
                }
            }
            HStack {
                TextField(tr("App name, e.g. HandBrake"), text: $draft.text).onSubmit(add)
                Button(tr("Add"), action: add).disabled(draft.text.trimmingCharacters(in: .whitespaces).isEmpty)
                Button(tr("Choose app…"), action: choose)
            }
            Text(tr("Always slowed in the background")).font(.headline).padding(.top, 6)
            Text(tr("Slowed as soon as you leave them, busy or not, and back to full speed when you bring them to the front. Never while they play sound or are in a call. Add one with the … button on the Processes tab."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                if model.settings.backgroundApps.isEmpty {
                    Text(tr("None yet.")).foregroundStyle(.secondary)
                }
                ForEach(model.settings.backgroundApps, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Button { model.settings.backgroundApps.removeAll { $0 == name } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help(tr("Remove")).accessibilityLabel(tr("Remove %@", name))
                    }
                }
            }
            .frame(maxHeight: 120)
        }
        .padding()
    }

    private func add() {
        let n = draft.text.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty, !model.settings.protectedApps.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) {
            model.settings.protectedApps.append(n)
        }
        draft.text = ""
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            draft.text = url.deletingPathExtension().lastPathComponent
            add()
        }
    }
}
