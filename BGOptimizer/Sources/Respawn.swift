import Foundation

// "It comes back after you quit it": the launchd agent that restarts a program (KeepAlive), so the app can say which one and
// offer to switch it off. Read only here; switching off goes through StartupControlAction, with all its rules.

struct AgentRef: Equatable, Identifiable {
    var name: String          // the app, as you know it ("CCleaner")
    var label: String         // the agent ("com.piriform.CCleaner")
    var plistPath: String
    var fromStartupTab = false    // asked from the Startup tab's switch (then "only from the next login" is offered too)
    var id: String { label }
}

enum Respawn {
    /// The agent of your session that keeps this process running, if there is one: launchd says which job runs this process
    /// number, and that job's plist (in your LaunchAgents or the system-wide one) asks to be kept running. nil otherwise.
    static func keptAliveAgent(forPid pid: Int32, name: String,
                               agentDirs: [String] = [StartupReader.userAgentsDir, StartupReader.systemAgentsDir],
                               launchList: [String: Int32?]? = nil) -> AgentRef? {
        guard pid > 1 else { return nil }
        let list = launchList ?? StartupParsers.parseLaunchList(ToolRunner.run("/bin/launchctl", ["list"], timeout: 8).output)
        // only a plain label (a disguised one is never offered), never macOS's own, never a security tool's
        guard let label = list.first(where: { $0.value == pid })?.key, !label.hasPrefix("com.apple."),
              StartupControlAction.isPlainLabel(label) else { return nil }
        for dir in agentDirs {
            if let a = StartupReader.scan(dir).first(where: { $0.label == label && $0.keepAlive }),
               !Policy.isGenuineSecurityTool(label + " " + (a.program ?? ""), program: a.program) {     // a look-alike IS offered
                return AgentRef(name: plainText(name), label: label, plistPath: a.path)
            }
        }
        return nil
    }
}
