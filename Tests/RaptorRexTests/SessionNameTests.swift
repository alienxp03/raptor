import Foundation
import XCTest
@testable import RaptorRex

final class SessionNameTests: XCTestCase {
    func testSessionNameReadsTheCheckout() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("raptor-name-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        let repo = root + "/lendtracker"
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: repo + "/sub", withIntermediateDirectories: true)
        func git(_ args: String...) throws {
            let r = try Rex.runCmd(dir: repo, timeout: 15, name: "git", args: ["-c", "user.name=t", "-c", "user.email=t@t"] + args)
            XCTAssertEqual(r.code, 0, r.stderr)
        }
        try git("init", "-q", "-b", "main")
        try git("commit", "-q", "--allow-empty", "-m", "init")
        try git("worktree", "add", "-q", "-b", "gnat", root + "/lendtracker.gnat")
        XCTAssertEqual(Rex.sessionName("", repo + "/sub"), "lendtracker-main")
        XCTAssertEqual(Rex.sessionName("", root + "/lendtracker.gnat"), "lendtracker-gnat")
        XCTAssertEqual(Rex.sessionName("", root), (root as NSString).lastPathComponent)
    }

    /// The checkout, not its Git metadata, names the session: a primary
    /// checkout made with --separate-git-dir, and a bare repository's worktree.
    func testSessionNameUsesTheCheckoutNotItsMetadata() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("raptor-name-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/ledger", withIntermediateDirectories: true)
        func git(_ dir: String, _ args: String...) throws {
            let r = try Rex.runCmd(dir: dir, timeout: 15, name: "git",
                                   args: ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args)
            XCTAssertEqual(r.code, 0, r.stderr)
        }
        try git(root + "/ledger", "init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata")
        try git(root + "/ledger", "commit", "-q", "--allow-empty", "-m", "init")
        XCTAssertEqual(Rex.sessionName("", root + "/ledger"), "ledger-main")

        try git(root, "clone", "-q", "--bare", root + "/ledger", root + "/shop.git")
        try git(root + "/shop.git", "worktree", "add", "-q", "-b", "feature", root + "/shop.feature")
        XCTAssertEqual(Rex.sessionName("", root + "/shop.feature"), "shop-feature")
    }

    func testMainCheckout() {
        XCTAssertEqual(Rex.mainCheckout(top: "/src/ledger", common: "/meta", gitDir: "/meta"), "/src/ledger")
        XCTAssertEqual(Rex.mainCheckout(top: "/src/shop.otter", common: "/src/shop/.git", gitDir: "/src/shop/.git/worktrees/otter"), "/src/shop")
        XCTAssertEqual(Rex.mainCheckout(top: "/src/shop.x", common: "/src/shop.git", gitDir: "/src/shop.git/worktrees/x"), "/src/shop.git")
        // Older checkout scripts reported no Git dir: keep the common-dir rule.
        XCTAssertEqual(Rex.mainCheckout(top: "/src/shop", common: "/src/shop/.git", gitDir: ""), "/src/shop")
    }
}
