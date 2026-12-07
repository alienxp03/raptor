import Foundation

/// Machine-aware launcher ordering and filtering. Rows carry their host badge
/// (the local machine's hostname or a Rex host label), so both the origin
/// machine and a chosen filter compare by that badge.
public extension Catalog {
    /// LauncherOriginHost is the host of the origin session, local or remote.
    /// An empty result means the origin is unknown and ordering is unchanged.
    static func launcherOriginHost(_ items: [LauncherItem], _ originSession: String) -> String {
        guard !originSession.isEmpty else { return "" }
        return items.first { $0.kind == "session" && $0.sessionID == originSession }?.host ?? ""
    }

    /// OriginHostFirst lists the origin machine's rows before other machines'.
    /// Sessions stay ahead of directories, and each group keeps its order.
    /// With keepLead, the leading pinned and origin rows of an unfiltered list
    /// keep their place.
    static func originHostFirst(_ items: [LauncherItem], _ host: String, keepLead: Bool) -> [LauncherItem] {
        guard !host.isEmpty else { return items }
        let lead = keepLead ? items.prefix { $0.pinned || $0.active }.count : 0
        let rest = Array(items[lead...])
        func hostFirst(_ rows: [LauncherItem]) -> [LauncherItem] {
            rows.filter { $0.host == host } + rows.filter { $0.host != host }
        }
        return Array(items[..<lead])
            + hostFirst(rest.filter { $0.kind == "session" })
            + hostFirst(rest.filter { $0.kind != "session" })
    }

    /// CapLauncherRows shortens the unfiltered list: the first `sessions`
    /// sessions (already in recency order) and each machine's first
    /// `foldersPerHost` folders. Pinned rows are never dropped or counted.
    static func capLauncherRows(_ items: [LauncherItem], sessions: Int, foldersPerHost: Int) -> [LauncherItem] {
        var sessionCount = 0
        var folderCounts: [String: Int] = [:]
        return items.filter { item in
            guard !item.pinned else { return true }
            switch item.kind {
            case "session":
                sessionCount += 1
                return sessionCount <= sessions
            case "dir":
                let count = folderCounts[item.host, default: 0] + 1
                folderCounts[item.host] = count
                return count <= foldersPerHost
            default:
                return true
            }
        }
    }

    /// FilterLauncherHost keeps one machine's rows; an empty host keeps all.
    static func filterLauncherHost(_ items: [LauncherItem], _ host: String) -> [LauncherItem] {
        host.isEmpty ? items : items.filter { $0.host == host }
    }
}
