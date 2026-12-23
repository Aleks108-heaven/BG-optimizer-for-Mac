// Who may be slowed: a security tool's name must start a word. A plain substring test took "eset" inside "UpdateSettings",
// "Preset" and "Reset" for the ESET security tool, so ordinary programs were never slowed and were labelled "Security tool".
import Foundation
var failures = 0
// Name recognition is tested on made-up paths, so treat every program as signed by its maker here; tests/security_test.swift checks
// real signatures and look-alikes.
Policy.signatureCheck = { _ in true }
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }
func verdict(_ path: String) -> Verdict { Policy.classify(path: path).verdict }

// Real security tools in the ways they are named: app folders, reverse-DNS labels, program names with a suffix.
let tools = [
    "/Applications/ESET Endpoint Security.app/Contents/MacOS/esets_daemon",
    "/Library/Application Support/ESET/esets/bin/esets_daemon",
    "/Applications/Microsoft Defender.app/Contents/MacOS/wdavdaemon",
    "/Applications/Microsoft Defender.app/Contents/MacOS/Microsoft Defender Helper.app/Contents/MacOS/Microsoft Defender Helper",
    "/Library/SystemExtensions/ABC/com.microsoft.wdav.epsext.systemextension/Contents/MacOS/com.microsoft.wdav.epsext",
    "/Applications/Malwarebytes.app/Contents/MacOS/Malwarebytes",
    "/Library/Application Support/Malwarebytes/MBAM/Engine.bundle/Contents/MacOS/RTProtectionDaemon",
    "/Applications/Falcon.app/Contents/Resources/falconctl",
    "/Library/CS/falcond",
    "/Applications/CrowdStrike Falcon.app/Contents/MacOS/Falcon",
    "/Library/Sentinel/sentinel-agent.bundle/Contents/MacOS/sentineld",
    "/Library/Little Snitch/Little Snitch Agent.app/Contents/MacOS/Little Snitch Agent",
    "/Applications/Norton 360.app/Contents/MacOS/NortonSecurity",
    "/Library/Sophos Anti-Virus/SophosScanD.app/Contents/MacOS/SophosScanD",
    "/Applications/Avast.app/Contents/MacOS/Avast",
    "/Library/Jamf/Jamf.app/Contents/MacOS/JamfDaemon",
    "/usr/local/McAfee/AntiMalware/VShieldScanner",
    "/Applications/Bitdefender/AntiVirusforMac.app/Contents/MacOS/Bitdefender",
]
for t in tools { check(Policy.isSecurityTool(t), "still a security tool: \(t.split(separator: "/").suffix(2).joined(separator: "/"))") }
check(Policy.isSecurityTool("com.eset.fake") && Policy.isSecurityTool("com.crowdstrike.falcon.Agent") && Policy.isSecurityTool("ESET"), "labels and bare names still match (start, after a dot)")
check(["com.microsoft.wdav.tray", "at.obdev.little snitch daemon", "com.malwarebytes.mbam.rtprotection.daemon"].allSatisfy { Policy.isSecurityTool($0) }, "dotted labels still match")

// Programs that only contain a security tool's name inside another word, taken from the processes of a real Mac and from common names.
let ordinary = [
    "/System/Library/ExtensionKit/Extensions/SoftwareUpdateSettingsExtensionIntents.appex/Contents/MacOS/SoftwareUpdateSettingsExtensionIntents",
    "/System/Library/ExtensionKit/Extensions/StorageSettingsIntentsExtension.appex/Contents/MacOS/StorageSettingsIntentsExtension",
    "/System/Library/PrivateFrameworks/CascadeSets.framework/Versions/A/XPCServices/SetStoreUpdateService.xpc/Contents/MacOS/SetStoreUpdateService",
    "/Users/me/dev/reset-db/node_modules/.bin/node",
    "/Applications/Lightroom.app/Contents/Presets/preset-helper",
    "/Applications/Photo Tool.app/Contents/MacOS/OffsetRenderer",
    "/Users/me/tools/ClockSettingsHelper",
    "/Users/me/Library/Application Support/Preset/worker",
]
for o in ordinary { check(!Policy.isSecurityTool(o), "not a security tool: \(o.split(separator: "/").last ?? "")") }

// The same decision through classify: an ordinary user program is allowed (ok), not taken for a security tool.
check(verdict("/Users/me/dev/reset-db/node_modules/.bin/node") == .ok, "classify: a program in a folder called reset-db can be slowed")
check(verdict("/Applications/Photo Tool.app/Contents/MacOS/OffsetRenderer") == .ok, "classify: a program called OffsetRenderer can be slowed")
check(Policy.classify(path: "/Applications/ESET Endpoint Security.app/Contents/MacOS/esets_daemon").verdict == .never, "classify: ESET is never slowed")
check(Policy.classify(path: "/Applications/Microsoft Defender.app/Contents/MacOS/wdavdaemon").reason == "Security tool", "classify: Defender's reason says 'Security tool'")

// Words after a digit or a letter do not count as a start; punctuation and spaces do.
check(!Policy.isSecurityTool("2eset") && !Policy.isSecurityTool("xavast") && Policy.isSecurityTool("-eset") && Policy.isSecurityTool("my eset"), "boundary: a letter or digit before the name blocks it; '-' or a space allows it")
check(Policy.isSecurityTool("preset eset") && !Policy.isSecurityTool("preset resetsettings"), "boundary: a later real match is still found after a false one")
check(!Policy.isSecurityTool("") && !Policy.isSecurityTool("e"), "boundary: empty and tiny text")

// Local AI: protected by default; with "Let local AI be slowed" it is treated like any other job (still never if on your list).
let ollama = "/Applications/Ollama.app/Contents/Resources/ollama"
let lmHelper = "/Applications/LM Studio.app/Contents/Frameworks/LM Studio Helper.app/Contents/MacOS/LM Studio Helper"
check(Policy.classify(path: ollama).verdict == .never && Policy.classify(path: ollama).reason == "Local AI host", "local AI: protected by default")
check(Policy.classify(path: ollama, allowAI: true).verdict == .ok && Policy.classify(path: lmHelper, allowAI: true).verdict == .ok, "local AI: may be slowed when you allow it")
check(Policy.classify(path: ollama, extra: ["ollama"], allowAI: true).verdict == .never, "local AI: your protected list still wins")
check(Policy.classify(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", allowAI: true).verdict == .never, "allowing AI changes nothing for system processes")
// Game & AI mode's stricter rule never loosens your own.
var base = Config(); base.threshold = 50; base.sustain = 12
check(base.boosted.threshold == 25 && base.boosted.sustain == 3, "boost: 50% for 60 s becomes 25% for 15 s")
base.threshold = 20; base.sustain = 2
check(base.boosted.threshold == 20 && base.boosted.sustain == 2, "boost: a setting already stricter is kept")

// 1.8.0: agents can be switched off for you, so the common Mac security tools must all be recognised (SECURITY-REVIEW S-59)
for t in ["com.objective-see.lulu", "/Applications/LuLu.app/Contents/MacOS/LuLu", "com.objective-see.blockblock", "at.obdev.littlesnitch.agent",
          "com.intego.netupdate", "/Applications/VirusBarrier.app", "com.avira.antivirus", "com.trendmicro.tmsm", "com.f-secure.fsmac",
          "com.webroot.agent", "uk.co.canimaan.clamxav", "com.symantec.uiagent", "com.kandji.agent", "com.sentinelone.agent"] {
    check(Policy.isSecurityTool(t), "recognised as a security tool: \(t)")
}
for o in ["com.example.lula", "/Applications/Avgustin.app/Contents/MacOS/Avgustin", "com.piriform.CCleaner", "com.google.keystone.agent",
          "/Users/me/projects/trendy-microsite/node"] {
    check(!Policy.isSecurityTool(o), "not a security tool: \(o)")
}

// 1.9.0: a program named like a security tool but not signed by an identified developer is a look-alike (SECURITY-REVIEW S-62)
Policy.signatureCheck = { _ in false }
let fake = Policy.classify(path: "/Users/me/Downloads/LuLu.app/Contents/MacOS/LuLu")
check(fake.verdict == .ok && fake.reason == "Named like a security tool, but not signed by an identified developer", "a look-alike 'LuLu' is not protected, and says why")
check(!Policy.isGenuineSecurityTool("lulu", program: "/x/LuLu") && Policy.isLookAlikeSecurityTool("lulu", program: "/x/LuLu"), "look-alike: not genuine, flagged")
check(Policy.isGenuineSecurityTool("com.objective-see.lulu", program: nil), "with no program to check (a label only), the name counts: the safe side")
check(!Policy.isLookAlikeSecurityTool("com.example.app", program: "/x/y"), "an ordinary name is never a look-alike")
Policy.signatureCheck = { _ in true }
check(Policy.classify(path: "/Applications/LuLu.app/Contents/MacOS/LuLu").verdict == .never, "the real one (signed by its maker) stays protected")

print(failures == 0 ? "POLICY: ALL PASSED" : "POLICY: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
