import Foundation

/// What a click on the "…" button of a row does. Kept separate from the menu drawing so it can be tested.
enum RowMenuAction {
    case restore
    case slow            // allowed without a warning
    case askToSlow       // show the warning first
    case protect(String)
    case unprotect(String)
    case alwaysSlow(String)       // add the app to "always slow in the background"
    case stopAlwaysSlow(String)   // take it off that list
    case quit(String)             // ask to quit the app (its .app folder); a confirmation comes first
    case showStartup(String)      // open the Startup tab filtered to this app, to switch off its start at login
    case stopRestarting(AgentRef) // its agent restarts it when quit: offer to switch the agent off (a confirmation comes first)
    case none
}

enum RowMenuEntry {
    case item(title: String, enabled: Bool, action: RowMenuAction)
    case separator
}

/// The items of a row's menu. Only what is allowed is enabled; a locked job says why. (The engine checks again when you act.)
/// `keptAliveBy`: the agent that restarts this process when it is quit, if any (looked up when the menu opens).
func rowMenuEntries(_ row: ActivityRow, keptAliveBy agent: AgentRef? = nil) -> [RowMenuEntry] {
    var out: [RowMenuEntry] = []
    if row.canRestore {
        out.append(.item(title: tr("Restore normal priority"), enabled: true, action: .restore))
    }
    switch row.access {
    case .ok: out.append(.item(title: tr("Slow down now"), enabled: true, action: .slow))
    case .confirm: out.append(.item(title: tr("Slow down now…"), enabled: true, action: .askToSlow))
    case .locked:
        if !row.canRestore {
            // A reason that is already a full instruction ("Turn off Observe only to change jobs") stands alone.
            let instruction = row.lockReason == tr("Turn off Observe only to change jobs") || row.lockReason == tr("Switch the app on to change jobs")
            out.append(.item(title: instruction ? (row.lockReason ?? "") : tr("Cannot change: %@", row.lockReason ?? ""), enabled: false, action: .none))
        }
    }
    if let entry = row.userEntry {
        out.append(.separator)
        out.append(.item(title: tr("Remove “%@” from the protected list", entry), enabled: true, action: .unprotect(entry)))
    } else if row.canProtect {
        out.append(.separator)
        out.append(.item(title: tr("Never slow “%@”", row.protectName), enabled: true, action: .protect(row.protectName)))
    }
    // What uses the battery: keep it slow while you are not using it, quit it, or stop it from starting by itself.
    var energy: [RowMenuEntry] = []
    if let entry = row.stickyEntry {
        energy.append(.item(title: tr("Stop always slowing “%@” in the background", entry), enabled: true, action: .stopAlwaysSlow(entry)))
    } else if let name = row.stickyName {
        energy.append(.item(title: tr("Always slow “%@” in the background", name), enabled: true, action: .alwaysSlow(name)))
    }
    if let bundle = row.quitBundle {
        let app = AppControl.displayName(bundle)
        energy.append(.item(title: tr("Quit “%@”…", app), enabled: true, action: .quit(bundle)))
        energy.append(.item(title: tr("Does “%@” start by itself?", app), enabled: true, action: .showStartup(app)))
    }
    if let a = agent {
        energy.append(.item(title: tr("Stop “%@” from restarting itself…", a.name), enabled: true, action: .stopRestarting(a)))
    }
    if !energy.isEmpty { out.append(.separator); out += energy }
    return out
}
