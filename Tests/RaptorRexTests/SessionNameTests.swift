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

        let nestedBare = root + "/catalog/.git"
        try git(root, "clone", "-q", "--bare", root + "/ledger", nestedBare)
        try git(nestedBare, "worktree", "add", "-q", "-b", "fix", root + "/catalog.fix")
        XCTAssertEqual(Rex.sessionName("", root + "/catalog.fix"), "catalog-fix")
    }

    /// A linked worktree of a --separate-git-dir repository: Git lists the
    /// metadata folder as the main worktree, but the session is named after
    /// the verified sibling primary checkout, dots in either name included.
    /// The temp root is left unresolved (/var -> /private/var on macOS).
    func testSeparateGitDirLinkedWorktreeFindsTheSiblingPrimary() throws {
        let root = NSTemporaryDirectory() + "raptor-name-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        for dir in ["ledger", "my.app", "my"] {
            try FileManager.default.createDirectory(atPath: root + "/" + dir, withIntermediateDirectories: true)
        }
        try git(root + "/ledger", "init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata")
        try git(root + "/ledger", "commit", "-q", "--allow-empty", "-m", "init")
        try git(root + "/ledger", "worktree", "add", "-q", "-b", "otter", root + "/ledger.otter")
        XCTAssertEqual(Rex.sessionName("", root + "/ledger.otter"), "ledger-otter")
        XCTAssertEqual(Rex.sessionName("", root + "/ledger"), "ledger-main")

        // An unrelated repository named like a shorter prefix is not the primary.
        try git(root + "/my", "init", "-q", "-b", "main")
        try git(root + "/my", "commit", "-q", "--allow-empty", "-m", "init")
        try git(root + "/my.app", "init", "-q", "-b", "main", "--separate-git-dir", root + "/app.meta")
        try git(root + "/my.app", "commit", "-q", "--allow-empty", "-m", "init")
        try git(root + "/my.app", "worktree", "add", "-q", "-b", "feat", root + "/my.app.feat.x")
        XCTAssertEqual(Rex.sessionName("", root + "/my.app.feat.x"), "my.app-feat.x")
    }

    /// No verifiable primary: neither the metadata folder nor a same-named
    /// sibling (unrelated, or another linked worktree) names the session;
    /// the checkout's own folder does.
    func testUndiscoverablePrimaryFallsBackToTheCheckoutFolder() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("raptor-name-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/custom-primary", withIntermediateDirectories: true)
        try git(root + "/custom-primary", "init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata")
        try git(root + "/custom-primary", "commit", "-q", "--allow-empty", "-m", "init")
        // No core.worktree to recover the primary from (exits 5 when already unset).
        _ = try Rex.runCmd(dir: root + "/custom-primary", timeout: 15, name: "git", args: ["config", "--unset-all", "core.worktree"])
        // A linked worktree of the same repository sits where the primary would.
        try git(root + "/custom-primary", "worktree", "add", "-q", "-b", "tools", root + "/tools")
        try git(root + "/custom-primary", "worktree", "add", "-q", "-b", "otter", root + "/tools.otter")
        XCTAssertEqual(Rex.sessionName("", root + "/tools.otter"), "tools.otter")
        XCTAssertEqual(Rex.sessionName("", root + "/tools"), "tools")
        XCTAssertEqual(Rex.sessionName("", root + "/custom-primary"), "custom-primary-main")
    }

    /// core.worktree, when Git honours it for the main worktree, locates the
    /// primary even when it does not follow the naming convention.
    func testCoreWorktreeLocatesTheCustomPrimary() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("raptor-name-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/primary", withIntermediateDirectories: true)
        try git(root + "/primary", "init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata")
        try git(root + "/primary", "commit", "-q", "--allow-empty", "-m", "init")
        try git(root + "/primary", "config", "extensions.worktreeConfig", "true")
        try git(root + "/primary", "config", "--worktree", "core.worktree", root + "/primary")
        try git(root + "/primary", "worktree", "add", "-q", "-b", "otter", root + "/elsewhere")
        XCTAssertEqual(Rex.sessionName("", root + "/elsewhere"), "primary-elsewhere")
        XCTAssertEqual(Rex.sessionName("", root + "/primary"), "primary-main")
    }

    private func git(_ dir: String, _ args: String...) throws {
        let r = try Rex.runCmd(dir: dir, timeout: 15, name: "git",
                               args: ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args)
        XCTAssertEqual(r.code, 0, r.stderr)
    }

    func testCheckoutScriptLinesNameTheSession() {
        let saved = Rex.checkoutRunner
        defer { Rex.checkoutRunner = saved }
        Rex.checkoutRunner = { _, _ in "/src/shop.otter\n/src/shop\notter\n" }
        XCTAssertEqual(Rex.sessionName("", "/src/shop.otter"), "shop-otter")
        Rex.checkoutRunner = { _, _ in "/src/shop.x\n/src/shop.git\nx\n" }
        XCTAssertEqual(Rex.sessionName("", "/src/shop.x"), "shop-x")
        // Unverified main: the checkout's folder, never Git metadata.
        Rex.checkoutRunner = { _, _ in "/src/ledger.otter\n\notter\n" }
        XCTAssertEqual(Rex.sessionName("", "/src/ledger.otter"), "ledger.otter")
        Rex.checkoutRunner = { _, _ in nil }
        XCTAssertEqual(Rex.sessionName("", "/src/plain"), "plain")
    }
}
