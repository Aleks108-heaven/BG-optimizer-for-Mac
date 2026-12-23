import Foundation

/// "just now", "4 minutes ago" in the app's language. (RelativeDateTimeFormatter says "in 0 seconds" for something that happened a moment ago.)
func ago(_ date: Date) -> String {
    if Date().timeIntervalSince(date) < 10 { return tr("just now") }
    let f = RelativeDateTimeFormatter()
    f.locale = L10n.locale
    return f.localizedString(for: date, relativeTo: Date())
}

/// Text that comes from outside (a process name, a file name, a label) made safe to show and to log: control characters, line and
/// paragraph separators and invisible formatting characters (zero-width, right-to-left override) become a space, so a name cannot
/// forge a log line or disguise what it is (for example "gpj.exe" written backwards to look like a picture).
func plainText(_ s: String) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.map { u in
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return " "
        default: return u
        }
    }))
}

/// The app's own private files (the log, the usage record), written so that a symbolic or hard link put in their place cannot
/// redirect the write into another file: the path is opened without following a link, and the file must be a plain file of
/// yours with no other name. (Another program running as you could otherwise point the log at, say, a shell start-up file and
/// have this app append to it, or "Clear log" empty it.)
enum PrivateFile {
    private static func openChecked(_ url: URL, _ flags: Int32) -> Int32? {
        let fd = open(url.path, flags | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_nlink == 1 else { close(fd); return nil }
        return fd
    }

    /// Appends, creating the file (600) if it is missing. false if it was refused or failed.
    @discardableResult
    static func append(_ data: Data, to url: URL) -> Bool {
        guard let fd = openChecked(url, O_WRONLY | O_APPEND | O_CREAT) else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { buf in buf.count == 0 || write(fd, buf.baseAddress, buf.count) == buf.count }
    }

    /// Empties the file, checking it first (opening with O_TRUNC would empty whatever a link pointed at before any check).
    @discardableResult
    static func truncate(_ url: URL) -> Bool {
        guard let fd = openChecked(url, O_WRONLY | O_CREAT) else { return false }
        defer { close(fd) }
        return ftruncate(fd, 0) == 0
    }

    /// The text of the file, or nil if it is a link or not a plain file of yours.
    static func read(_ url: URL, limit: Int = 20_000_000) -> Data? {
        guard let fd = openChecked(url, O_RDONLY) else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try? h.read(upToCount: limit) ?? Data()
    }
}

/// A folder override used only by the automated tests (BGOPT_LOG_DIR, BGOPT_STATE_DIR). The real app, with its own bundle identifier,
/// ignores them, so nothing that can set an environment variable for it can move where it writes. The tests run copies under
/// another identifier.
func testFolderOverride(_ key: String) -> String? {
    guard Bundle.main.bundleIdentifier != "com.alexxxela.bgoptimizer", let v = ProcessInfo.processInfo.environment[key], v.hasPrefix("/") else { return nil }
    return v
}
