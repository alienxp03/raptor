import XCTest
@testable import RaptorCatalog

final class LauncherHostsTests: XCTestCase {
    private let mac = "mac"
    private let remote = "watchdog"

    private func rows() -> [LauncherItem] {
        [
            LauncherItem(kind: "session", id: "pinned", sessionID: "pinned", host: mac, pinned: true),
            LauncherItem(kind: "session", id: "origin", sessionID: "origin", host: remote, active: true),
            LauncherItem(kind: "session", id: "mac-1", sessionID: "mac-1", host: mac),
            LauncherItem(kind: "session", id: "remote-1", sessionID: "remote-1", host: remote),
            LauncherItem(kind: "dir", id: "/Users/me/a", path: "/Users/me/a", host: mac),
            LauncherItem(kind: "dir", id: "/home/me/b", path: "/home/me/b", host: remote),
            LauncherItem(kind: "dir", id: "/Users/me/c", path: "/Users/me/c", host: mac),
            LauncherItem(kind: "dir", id: "/home/me/d", path: "/home/me/d", host: remote),
        ]
    }

    func testOriginHostIsTheOriginSessionsHost() {
        XCTAssertEqual(Catalog.launcherOriginHost(rows(), "origin"), remote)
        XCTAssertEqual(Catalog.launcherOriginHost(rows(), "mac-1"), mac)
        XCTAssertEqual(Catalog.launcherOriginHost(rows(), ""), "")
        XCTAssertEqual(Catalog.launcherOriginHost(rows(), "missing"), "")
    }

    func testRemoteOriginListsRemoteRowsFirstAfterTheLead() {
        let ordered = Catalog.originHostFirst(rows(), remote, keepLead: true)
        XCTAssertEqual(ordered.map(\.id), [
            "pinned", "origin", "remote-1", "mac-1", "/home/me/b", "/home/me/d", "/Users/me/a", "/Users/me/c",
        ])
    }

    func testLocalOriginListsLocalRowsFirst() {
        let ordered = Catalog.originHostFirst(rows(), mac, keepLead: false)
        XCTAssertEqual(ordered.map(\.id), [
            "pinned", "mac-1", "origin", "remote-1", "/Users/me/a", "/Users/me/c", "/home/me/b", "/home/me/d",
        ])
    }

    func testUnknownOriginKeepsOrder() {
        XCTAssertEqual(Catalog.originHostFirst(rows(), "", keepLead: true).map(\.id), rows().map(\.id))
    }

    func testCapKeepsRecentSessionsAndEachMachinesTopFolders() {
        var items = rows()
        items.append(LauncherItem(kind: "dir", id: "/Users/me/pin", path: "/Users/me/pin", host: mac, pinned: true))
        let capped = Catalog.capLauncherRows(items, sessions: 2, foldersPerHost: 1)
        XCTAssertEqual(capped.map(\.id), [
            "pinned", "origin", "mac-1", "/Users/me/a", "/home/me/b", "/Users/me/pin",
        ])
        XCTAssertEqual(Catalog.capLauncherRows(rows(), sessions: 3, foldersPerHost: 5).count, rows().count)
    }

    func testFilterKeepsOneMachine() {
        XCTAssertEqual(Catalog.filterLauncherHost(rows(), remote).map(\.id),
                       ["origin", "remote-1", "/home/me/b", "/home/me/d"])
        XCTAssertEqual(Catalog.filterLauncherHost(rows(), "").count, rows().count)
        XCTAssertTrue(Catalog.filterLauncherHost(rows(), "elsewhere").isEmpty)
    }
}
