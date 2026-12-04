import XCTest
@testable import RaptorPaths

final class PathsTests: XCTestCase {
    func testExpandHome() {
        let home = String(cString: getenv("HOME"))
        XCTAssertEqual(RaptorPaths.expandHome("~"), home)
        XCTAssertEqual(RaptorPaths.expandHome("~/x/y"), home + "/x/y")
        XCTAssertEqual(RaptorPaths.expandHome("/tmp/x"), "/tmp/x")
        XCTAssertEqual(RaptorPaths.expandHome("not/~home"), "not/~home")
    }

    func testHomeRelative() {
        let home = String(cString: getenv("HOME"))
        XCTAssertEqual(RaptorPaths.homeRelative(home + "/a/b"), "~/a/b")
        XCTAssertEqual(RaptorPaths.homeRelative("/opt/x"), "/opt/x")
        XCTAssertEqual(RaptorPaths.homeRelative(""), "")
    }

    func testSessionNameIsRepoDashWorktree() {
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/lendtracker", worktree: "/src/lendtracker.gnat", branch: "gnat"), "lendtracker-gnat")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/lendtracker", worktree: "/src/lendtracker/", branch: "main"), "lendtracker-main")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/App", worktree: "/src/App.feat-x", branch: "feat/x"), "app-feat-x")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/app", worktree: "/wt/review", branch: "fix/a b"), "app-review")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/app", worktree: "/src/app", branch: ""), "app-main")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/app.git", worktree: "/src/app.oak", branch: "oak"), "app-oak")
        XCTAssertEqual(RaptorPaths.sessionName(main: "/src/my.app", worktree: "/src/my.app.v1.2", branch: "v1"), "my.app-v1.2")
        // Unverified main checkout: the checkout's own folder, nothing borrowed.
        XCTAssertEqual(RaptorPaths.sessionName(main: "", worktree: "/src/Ledger.Otter/", branch: "otter"), "ledger.otter")
        XCTAssertEqual(RaptorPaths.sessionName(main: "", worktree: "", branch: "otter"), "otter")
    }

    func testBasenameTrimsTrailingSlash() {
        XCTAssertEqual(RaptorPaths.basename("/a/b/"), "b")
        XCTAssertEqual(RaptorPaths.basename("/a/b"), "b")
        XCTAssertEqual(RaptorPaths.basename("/"), "/")
        XCTAssertEqual(RaptorPaths.basename("plain"), "plain")
    }

    func testCanonicalReturnsAbsolutePath() {
        let dir = NSTemporaryDirectory() + "raptor-paths-\(UUID().uuidString)"
        try! FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        XCTAssertEqual(RaptorPaths.canonical(dir + "/sub"), (dir + "/sub" as NSString).standardizingPath)
        XCTAssertEqual(RaptorPaths.canonical(""), "")
        try! FileManager.default.removeItem(atPath: dir)
    }

    func testPanelSocketUnderCache() {
        XCTAssertTrue(RaptorPaths.panelSocket().hasSuffix("/raptor/panel.sock"))
    }
}
