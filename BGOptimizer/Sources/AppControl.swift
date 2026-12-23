import Foundation

// "Quit app" from the Processes tab: the same polite quit as ⌘Q (the app may ask to save), never a forced kill, only after you
// confirm, and only for an ordinary app. The decision is made from the program's path here, and again by the app at the moment
// you confirm (the app must still be running from that bundle).

enum AppControl {
    /// The app a process belongs to: the OUTERMOST .app folder in its path ("/Applications/Microsoft Edge.app" for every Edge helper).
    static func appBundle(of path: String) -> String? {
        var parts: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            parts.append(c)
            if c.hasSuffix(".app") { return "/" + parts.joined(separator: "/") }
        }
        return nil
    }

    /// The bundle you may quit from this process, or nil: not inside an app, part of macOS (under /System, /usr, /Library/Apple),
    /// a security tool, or this app itself.
    static func quittableBundle(path: String, ownBundle: String) -> String? {
        guard let bundle = appBundle(of: path), !bundle.isEmpty else { return nil }
        let macOS = ["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"].contains { bundle.hasPrefix($0) }
        guard !macOS, bundle != ownBundle, !Policy.isSecurityTool(bundle) else { return nil }
        return bundle
    }
}
