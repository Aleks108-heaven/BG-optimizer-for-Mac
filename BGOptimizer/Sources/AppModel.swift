import Foundation

/// State shared by the menu and the Settings window.
final class AppModel: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: enabledKey)
            onEnabled?(enabled)
        }
    }
    @Published var settings: Settings {
        didSet { settings.save(); onSettings?(settings) }
    }
    @Published var slowed: [Slowed] = []
    @Published var loginEnabled = false
    @Published var boost: Boost?        // Game & AI mode, while it is on
    @Published var drainAlert: DrainAlert?   // the battery is going down fast (until you dismiss it, or 30 minutes pass)

    var onEnabled: ((Bool) -> Void)?
    var onSettings: ((Settings) -> Void)?

    /// For previews and snapshots only: does not touch saved settings.
    init(previewEnabled: Bool, observeOnly: Bool = false, slowed: [Slowed] = []) {
        enabled = previewEnabled
        settings = Settings()
        settings.observeOnly = observeOnly
        self.slowed = slowed
    }

    init() {
        enabled = UserDefaults.standard.bool(forKey: enabledKey)      // off until you switch it on
        settings = Settings.load()
    }
}
