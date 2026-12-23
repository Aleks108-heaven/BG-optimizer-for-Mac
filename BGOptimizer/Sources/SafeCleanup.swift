import Foundation

// "Safe cleanup" on the Storage tab: the kinds of item that apps make again by themselves, moved to the Trash in one go, after
// you see the list and confirm. Each item still goes through every rule of Move to Trash at the moment it is moved (StorageAction).
//
// What it never includes: "possible leftovers" (those are a guess from a name, so you decide each one yourself), anything a
// running app is using, and anything under 1 MB (not worth it). Caches are offered but not ticked: an app whose cache is
// emptied rebuilds it, which costs some time and energy the next time it starts. Cleaning frees disk space; it does not make the
// Mac faster or the battery last longer.

enum SafeCleanup {
    struct Group: Identifiable, Equatable {
        var kind: StorageKind
        var items: [StorageItem]
        var bytes: Int64 { items.reduce(0) { $0 + ($1.bytes ?? 0) } }
        var id: Int { kind.rawValue }
        /// Ticked to begin with: logs and Xcode's build files are safe to lose; caches are your choice.
        var tickedByDefault: Bool { kind != .cache }
    }

    static let minimumBytes: Int64 = 1_000_000

    /// The groups offered, largest first, empty groups left out.
    static func plan(_ items: [StorageItem]) -> [Group] {
        let offered: [StorageKind] = [.log, .developer, .cache]
        return offered.compactMap { kind -> Group? in
            let list = items.filter { $0.kind == kind && $0.lock == nil && ($0.bytes ?? 0) >= minimumBytes }
                .sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
            return list.isEmpty ? nil : Group(kind: kind, items: list)
        }
    }
}
