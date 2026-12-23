// The log: private permissions, one line per entry, Clear log. Uses BGOPT_LOG_DIR so the real log is never touched.
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  pass" : "  FAIL", what); if !ok { failures += 1 } }
func mode(_ p: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: p)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }
let log = ActionLog()
log.write("TEST", "line one\nFAKE   forged second line\r\u{1B}[31m injected")
log.flush()
let text = (try? String(contentsOf: ActionLog.fileURL)) ?? ""
check(mode(ActionLog.dir.path) == 0o700, "log folder is private (700)")
check(mode(ActionLog.fileURL.path) == 0o600, "log file is private (600)")
check(text.split(separator: "\n").count == 1, "a multi-line message stays one line")
check(!text.unicodeScalars.contains { $0.value == 0x1B }, "escape characters are removed")
log.write("TEST", "name \u{202E}gpj.exe \u{200B}zero \u{2028}break")
log.flush()
let text2 = (try? String(contentsOf: ActionLog.fileURL)) ?? ""
check(!text2.unicodeScalars.contains { [0x202E, 0x200B, 0x2028].contains($0.value) }, "direction-changing, zero-width and line-separator characters are removed")
check(text2.split(separator: "\n").count == 2, "  ... and each message is still exactly one line")
log.clear(); log.flush()
check(log.tail(10).split(separator: "\n").count == 1 && log.tail(10).contains("log cleared"), "Clear log leaves only the 'log cleared' line")

// A link put in the log's place must not redirect writing or clearing into another file (SECURITY-REVIEW S-46).
let fm = FileManager.default
let victim = ActionLog.dir.appendingPathComponent("victim.txt")
try? "keep me\n".write(to: victim, atomically: true, encoding: .utf8)
try? fm.removeItem(at: ActionLog.fileURL)
try? fm.createSymbolicLink(at: ActionLog.fileURL, withDestinationURL: victim)
log.write("TEST", "should not land in the victim"); log.flush()
check((try? String(contentsOf: victim)) == "keep me\n", "a symbolic link in place of the log: nothing is written through it")
log.clear(); log.flush()
check((try? String(contentsOf: victim)) == "keep me\n", "a symbolic link in place of the log: Clear log does not empty the file it points at")
check(log.tail(10).isEmpty, "a symbolic link in place of the log: the Log tab does not show the other file")
try? fm.removeItem(at: ActionLog.fileURL)
try? fm.linkItem(at: victim, to: ActionLog.fileURL)               // a hard link: the same file under a second name
log.write("TEST", "should not land in the victim either"); log.flush()
log.clear(); log.flush()
check((try? String(contentsOf: victim)) == "keep me\n", "a hard link in place of the log: not written, not emptied")
try? fm.removeItem(at: ActionLog.fileURL)
log.write("TEST", "back to normal"); log.flush()
check(log.tail(10).contains("back to normal") && mode(ActionLog.fileURL.path) == 0o600, "with the link gone, the log is created again, private (600)")

print(failures == 0 ? "LOG: ALL PASSED" : "LOG: \(failures) FAILED"); exit(failures == 0 ? 0 : 1)
