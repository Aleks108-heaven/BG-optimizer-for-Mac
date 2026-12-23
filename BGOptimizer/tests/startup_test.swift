// Startup items: parsing (with fixed sample text), scanning, the rules for changing, and a real read of this Mac.
// The change tests use a temporary folder and a unique test label; launchd keeps a tiny "enabled" note for that label afterwards.
import Foundation
var failures = 0
// Name recognition is tested on made-up paths, so treat every program as signed by its maker here; tests/security_test.swift checks
// real signatures and look-alikes.
Policy.signatureCheck = { _ in true }
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }

// ---- parsing
let btmSample = """
========================
 Records for UID 501 : AAAA
========================
   #1:
        Name: Microsoft OneDrive
        Developer Name: Microsoft OneDrive
        Type: developer (0x20)
        Disposition: [disabled, allowed, not notified] (0x2)
        Identifier: Microsoft OneDrive
        URL: (null)
   #2:
        Name: OneDrive
        Developer Name: Microsoft OneDrive
        Type: legacy daemon (0x10010)
        Disposition: [enabled, disallowed, notified] (0x9)
        Identifier: 16.com.microsoft.OneDriveUpdaterDaemon
        URL: /Library/LaunchDaemons/com.microsoft.OneDriveUpdaterDaemon.plist
        Executable Path: /Applications/OneDrive.app/Contents/MacOS/OneDriveUpdaterDaemon
   #3:
        Name: ollama
        Developer Name: (null)
        Type: legacy agent (0x10008)
        Disposition: [enabled, allowed, notified] (0xb)
        Identifier: 8.homebrew.mxcl.ollama
        URL: /Users/501/Library/LaunchAgents/homebrew.mxcl.ollama.plist
   #4:
        Name: BG Optimizer
        Type: app (0x2)
        Disposition: [enabled, allowed, notified] (0xb)
        Identifier: 2.com.alexxxela.bgoptimizer
"""
let recs = StartupParsers.parseBTM(btmSample)
check(recs.count == 4, "BTM: four records found")
check(recs[1].allowed == false, "BTM: 'disallowed' is read as switched off (not confused with 'allowed')")
check(recs[2].allowed == true && recs[2].developer == nil, "BTM: allowed agent, '(null)' developer becomes nil")
check(recs[1].type == "legacy daemon" && recs[3].type == "app", "BTM: types are read without the hex code")
check(StartupParsers.labelFromBTMIdentifier("16.com.microsoft.OneDriveUpdaterDaemon") == "com.microsoft.OneDriveUpdaterDaemon", "BTM: identifier prefix removed")
check(StartupParsers.labelFromBTMIdentifier("homebrew.mxcl.ollama") == "homebrew.mxcl.ollama", "BTM: a label that does not start with a number is left alone")

let disabledSample = "\n\tdisabled services = {\n\t\t\"com.a.one\" => disabled\n\t\t\"com.b.two\" => enabled\n\t\t\"com.c.three\" => true\n\t}\n"
let dis = StartupParsers.parsePrintDisabled(disabledSample)
check(dis["com.a.one"] == true && dis["com.b.two"] == false && dis["com.c.three"] == true && dis.count == 3, "print-disabled parsed")

let listSample = "PID\tStatus\tLabel\n942\t0\tcom.microsoft.wdav.tray\n-\t0\tcom.openssh.ssh-agent\n-\t78\tcom.openai.atlas.update-helper\n"
let lst = StartupParsers.parseLaunchList(listSample)
check(lst["com.microsoft.wdav.tray"] == .some(942), "launchctl list: running agent has a pid")
check(lst["com.openssh.ssh-agent"] != nil && lst["com.openssh.ssh-agent"]! == nil, "launchctl list: loaded but not running")

// ---- scanning plists
let tmp = NSTemporaryDirectory() + "bgopt-startup-\(UUID().uuidString)"
let agents = tmp + "/LaunchAgents"
try! FileManager.default.createDirectory(atPath: agents, withIntermediateDirectories: true)
func writePlist(_ name: String, _ dict: [String: Any]) {
    (dict as NSDictionary).write(toFile: agents + "/" + name, atomically: true)
}
let testLabel = "com.example.bgopt.selftest.\(UUID().uuidString.prefix(8))"
writePlist("a.plist", ["Label": testLabel, "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": true, "KeepAlive": true])
writePlist("b.plist", ["Label": "com.example.sched", "Program": "/Applications/Foo.app/Contents/MacOS/foo", "StartInterval": 3600])
writePlist("c.plist", ["Label": "com.example.demand", "ProgramArguments": ["/usr/bin/true"]])
writePlist("d.plist", ["Label": "com.apple.fake", "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": true])
writePlist("e.plist", ["Label": "com.eset.fake", "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": true])
writePlist("f.plist", ["Label": "com.example.off", "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": true, "Disabled": true])
let scanned = StartupReader.scan(agents)
func when(_ l: String) -> String { scanned.first { $0.label == l }?.startsWhen ?? "?" }
check(scanned.count == 6, "scan: all six plists read")
check(when(testLabel) == "At login, kept running", "scan: RunAtLoad + KeepAlive")
check(when("com.example.sched") == "On a schedule", "scan: StartInterval")
check(when("com.example.demand") == "On demand", "scan: none of the start keys")
check(scanned.first { $0.label == "com.example.off" }?.plistDisabled == true, "scan: Disabled key read")
check(StartupReader.displayName(btmName: nil, program: "/Applications/Foo.app/Contents/MacOS/foo", label: "com.example.sched") == "Foo", "display name from the app the program lives in")
check(StartupReader.displayName(btmName: "OneDrive", program: nil, label: "com.microsoft.x") == "OneDrive", "display name from System Settings when it is a real name")
check(StartupReader.displayName(btmName: "com.adobe.thing", program: "/usr/bin/true", label: "com.adobe.thing") == "true", "a label-like name is not used")

// ---- the rules for changing
func state(_ label: String) -> Bool? { StartupParsers.parsePrintDisabled(StartupReaderShell.run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]))[label] }
func refused(_ label: String, _ file: String, dir: String = agents) -> Bool {
    do { try StartupControlAction.setEnabled(label: label, plistPath: file, enable: false, agentsDir: dir); return false } catch { return true }
}
let hasGUIDomain = !StartupReaderShell.run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]).isEmpty
if !hasGUIDomain { print("  skipped: this machine has no per-user launchd domain, so switching cannot be tested here") }
check(!hasGUIDomain || state(testLabel) == nil, "before: no override recorded for the test label")
if hasGUIDomain { do { try StartupControlAction.setEnabled(label: testLabel, plistPath: agents + "/a.plist", enable: false, agentsDir: agents); check(state(testLabel) == true, "switch OFF: launchd now lists it as disabled (read back)") }
catch { check(false, "switch OFF should work, got \(error)") }
do { try StartupControlAction.setEnabled(label: testLabel, plistPath: agents + "/a.plist", enable: true, agentsDir: agents); check(state(testLabel) == false, "switch ON: launchd lists it as enabled again (read back)") }
catch { check(false, "switch ON should work, got \(error)") } }
check(refused("com.apple.fake", agents + "/d.plist"), "refused: a macOS (com.apple.) item")
check(state("com.apple.fake") == nil, "  ... and nothing was recorded for it")
check(refused("com.eset.fake", agents + "/e.plist"), "refused: a security tool")
Policy.signatureCheck = { _ in false }
check(!refused("com.eset.fake", agents + "/e.plist") || !hasGUIDomain, "1.9.0: the same name with a program not signed by a developer is a look-alike: not protected")
_ = ToolRunner.run("/bin/launchctl", ["enable", "gui/\(getuid())/com.eset.fake"], timeout: 8)
Policy.signatureCheck = { _ in true }
check(refused("com.alexxxela.bgoptimizer", agents + "/a.plist"), "refused: this app itself")
check(refused(testLabel, agents + "/b.plist"), "refused: the plist names a different label")
check(refused("com.example.demand", "/Library/LaunchDaemons/com.example.demand.plist"), "refused: a daemon's plist (daemons run as root)")
check(refused("com.example.demand", "/Library/LaunchAgents/com.example.not-there.plist"), "refused: a system-wide agent entry that does not exist or names another label")
check(refused("com.example.demand", agents + "/../LaunchAgents/../../etc/hosts"), "refused: path tricks")
check(refused("bad label; rm -rf /", agents + "/c.plist"), "refused: a label with spaces or shell characters")
let link = tmp + "/LaunchAgents/link.plist"
try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Library/LaunchAgents/com.microsoft.update.agent.plist")
check(refused("com.microsoft.update.agent", link), "refused: a symbolic link pointing out of your folder")

// ---- 1.8.0: a system-wide agent (a link straight inside /Library/LaunchAgents, into its app, as CCleaner's are), stand-in folders
let sysAgents = tmp + "/SysLaunchAgents", fakeApp = tmp + "/Fake.app/Contents/scripts"
try! FileManager.default.createDirectory(atPath: sysAgents, withIntermediateDirectories: true)
try! FileManager.default.createDirectory(atPath: fakeApp, withIntermediateDirectories: true)
let sysLabel = "com.example.bgopt.sysagent.\(UUID().uuidString.prefix(8))"
(["Label": sysLabel, "ProgramArguments": ["/usr/bin/true"], "KeepAlive": true] as NSDictionary).write(toFile: fakeApp + "/agent.plist", atomically: true)
try? FileManager.default.createSymbolicLink(atPath: sysAgents + "/\(sysLabel).plist", withDestinationPath: fakeApp + "/agent.plist")
check(StartupReader.scan(sysAgents).first?.keepAlive == true, "scan: KeepAlive is read through the link (\"restarts itself\")")
func sysRefused(_ label: String, _ file: String) -> Bool {
    do { try StartupControlAction.setEnabled(label: label, plistPath: file, enable: false, agentsDir: agents, systemAgentsDir: sysAgents); return false } catch { return true }
}
if hasGUIDomain {
    do { try StartupControlAction.setEnabled(label: sysLabel, plistPath: sysAgents + "/\(sysLabel).plist", enable: false, agentsDir: agents, systemAgentsDir: sysAgents)
         check(state(sysLabel) == true, "a system-wide agent is switched off for you (read back from launchd)") }
    catch { check(false, "switching a system-wide agent off for you should work, got \(error)") }
    try? StartupControlAction.setEnabled(label: sysLabel, plistPath: sysAgents + "/\(sysLabel).plist", enable: true, agentsDir: agents, systemAgentsDir: sysAgents)
    check(state(sysLabel) == false, "...and on again")
}
check(sysRefused("com.apple.fake", sysAgents + "/x.plist") && sysRefused("com.eset.fake", sysAgents + "/x.plist"), "system-wide: macOS and security tools are still refused")
check(sysRefused(sysLabel, sysAgents + "/sub/../\(sysLabel).plist"), "system-wide: path tricks refused")
check(sysRefused(sysLabel, fakeApp + "/agent.plist"), "system-wide: the file inside the app, reached not through the agents folder, is refused")

// ---- 1.8.0: labels that are not plain are never offered or acted on (SECURITY-REVIEW S-60)
check(StartupControlAction.isPlainLabel("com.piriform.CCleaner") && !StartupControlAction.isPlainLabel("com.evil\u{202E}gpj") && !StartupControlAction.isPlainLabel("a b") && !StartupControlAction.isPlainLabel(""), "plain labels only: a direction override or a space is refused")
check(Respawn.keptAliveAgent(forPid: 4242, name: "x", agentDirs: [agents], launchList: ["com.evil\u{202E}gpj": 4242]) == nil, "a disguised label is never offered to switch off")
check(Respawn.keptAliveAgent(forPid: 4242, name: "x", agentDirs: [agents], launchList: ["com.objective-see.lulu": 4242]) == nil, "a security tool's agent is never offered to switch off")
check(Respawn.keptAliveAgent(forPid: 4242, name: "x", agentDirs: [agents], launchList: ["com.apple.Finder": 4242]) == nil, "macOS's own agents are never offered")

// ---- 1.8.0: an agent that restarts its program when it is quit, found and stopped for good (a harmless sleep, your session only)
if hasGUIDomain {
    let keepLabel = "com.example.bgopt.keepalive.\(UUID().uuidString.prefix(8))"
    let keepPlist = agents + "/keep.plist"
    (["Label": keepLabel, "ProgramArguments": ["/bin/sleep", "600"], "KeepAlive": true, "ThrottleInterval": 1] as NSDictionary).write(toFile: keepPlist, atomically: true)
    func pidOf(_ l: String) -> Int32? { StartupParsers.parseLaunchList(StartupReaderShell.run("/bin/launchctl", ["list"]))[l] ?? nil }
    func waitFor(_ secs: Double, _ cond: () -> Bool) -> Bool { let end = Date().addingTimeInterval(secs); while Date() < end { if cond() { return true }; usleep(200_000) }; return cond() }
    _ = ToolRunner.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", keepPlist], timeout: 8)
    let first = waitFor(5) { pidOf(keepLabel) != nil } ? pidOf(keepLabel)! : 0
    check(first > 0, "a kept-alive test agent runs (pid \(first))")
    if first > 0 {
        kill(first, SIGTERM)
        let back = waitFor(8) { (pidOf(keepLabel) ?? 0) > 0 && pidOf(keepLabel)! != first } ? pidOf(keepLabel)! : 0
        check(back > 0, "after it is stopped, macOS starts it again by itself (pid \(back)): the CCleaner behaviour")
        let found = Respawn.keptAliveAgent(forPid: back, name: "Test", agentDirs: [agents])
        check(found?.label == keepLabel && found?.plistPath == keepPlist, "the agent that restarts it is found from the process number")
        check(Respawn.keptAliveAgent(forPid: getpid(), name: "x", agentDirs: [agents]) == nil && Respawn.keptAliveAgent(forPid: 1, name: "x") == nil, "a process no agent keeps alive: none found")
        do { try StartupControlAction.setEnabled(label: keepLabel, plistPath: keepPlist, enable: false, stopNow: true, agentsDir: agents) } catch { check(false, "switch off and stop should work, got \(error)") }
        check(waitFor(5) { kill(back, 0) != 0 }, "switched off and stopped: the process ends")
        usleep(3_000_000)
        check(pidOf(keepLabel) == nil && state(keepLabel) == true, "...and does not come back (3 s later), and stays switched off")
    }
    _ = ToolRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(keepLabel)"], timeout: 8)
    _ = ToolRunner.run("/bin/launchctl", ["enable", "gui/\(getuid())/\(keepLabel)"], timeout: 8)
}

// ---- a program that hangs must not hang the app
let t0 = Date()
let hung = ToolRunner.run("/bin/sleep", ["30"], timeout: 2)
check(hung.timedOut && Date().timeIntervalSince(t0) < 6, "a hanging program is stopped after its time limit (took \(Int(Date().timeIntervalSince(t0))) s, not 30)")
let quick = ToolRunner.run("/bin/echo", ["hello"], timeout: 5)
check(!quick.timedOut && quick.status == 0 && quick.output.contains("hello"), "a normal program returns its output")
check(ToolRunner.run("/nonexistent/tool", [], timeout: 2).status == -1, "a missing program returns quietly")

// ---- reading this Mac for real
let items = StartupReader.read()
print("  (this Mac: \(items.count) startup items; \(items.filter { if case .toggle = $0.control { return true }; return false }.count) can be switched here)")
let onCI = ProcessInfo.processInfo.environment["CI"] != nil
check(!items.isEmpty || onCI, "real read: finds startup items (a CI machine may have none)")
check(!items.contains { $0.label.hasPrefix("com.apple.") }, "real read: no macOS items listed")
check(items.allSatisfy { i in if case .toggle = i.control { return i.kind == .userAgent || i.kind == .systemAgent } else { return true } }, "real read: only agents of your session can be toggled, never daemons or login items")
check(items.allSatisfy { i in if case .toggle = i.control { return !StartupReader.isSecurityTool(i.label + i.name) } else { return true } }, "real read: no security tool is toggleable")

try? FileManager.default.removeItem(atPath: tmp)
print(failures == 0 ? "STARTUP: ALL PASSED" : "STARTUP: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
