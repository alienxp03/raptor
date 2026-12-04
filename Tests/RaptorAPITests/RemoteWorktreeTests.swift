import Foundation
import RaptorExecx
import RaptorWorktree
import XCTest
@testable import RaptorAPI

/// The remote form runs its script through a login shell over SSH. These
/// tests run the same command line through local shells against a real repo.
final class RemoteWorktreeTests: APITestCase {
    private var savedRunner = RemoteWorktree.runner

    override func setUp() {
        super.setUp()
        savedRunner = RemoteWorktree.runner
    }

    override func tearDown() {
        RemoteWorktree.runner = savedRunner
        super.tearDown()
    }

    private func useShell(_ shell: String) {
        RemoteWorktree.runner = { host, arguments, timeout in
            XCTAssertEqual(host, "devbox")
            return try Execx.run(dir: "", timeout: timeout, name: shell, args: ["-c", RemoteWorktree.command(arguments)])
        }
    }

    private func shells() -> [String] {
        ["/bin/sh", "/bin/zsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func testFormPreviewCreateAndRemoveThroughLoginShells() throws {
        for shell in shells() {
            useShell(shell)
            let repo = try fixtureRepo(env)
            _ = try WorktreeKit.gitOut(dir: repo, args: ["branch", "feat/old"])
            let sub = repo + "/sub dir"
            try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: false)

            let (top, info) = try RemoteWorktree.form(host: "devbox", dir: sub)
            XCTAssertEqual(top, repo, shell)
            XCTAssertEqual(Set(info.branches), ["main", "feat/old"], shell)
            XCTAssertEqual(info.baseBranch, "main", shell)
            XCTAssertFalse(info.suggestedBranch.isEmpty, shell)

            let name = (repo as NSString).lastPathComponent
            let expected = (repo as NSString).deletingLastPathComponent + "/" + name + ".feat-it's"
            let preview = try RemoteWorktree.preview(host: "devbox", dir: repo, branch: "feat/it's", base: "main")
            XCTAssertEqual(preview.path, expected, shell)
            XCTAssertEqual(preview.error, "", shell)

            XCTAssertEqual(try RemoteWorktree.preview(host: "devbox", dir: repo, branch: "feat/old", base: "main").error,
                           "branch already exists: feat/old", shell)
            XCTAssertEqual(try RemoteWorktree.preview(host: "devbox", dir: repo, branch: "bad..name", base: "main").error,
                           "invalid branch name: bad..name", shell)
            XCTAssertEqual(try RemoteWorktree.preview(host: "devbox", dir: repo, branch: "x", base: "nope").error,
                           "local base branch not found: nope", shell)

            let created = try RemoteWorktree.create(host: "devbox", dir: sub, branch: "feat/it's", base: "main")
            XCTAssertEqual(created, expected, shell)
            XCTAssertTrue(WorktreeKit.list(repo: repo).contains { $0.path == expected && $0.branch == "feat/it's" }, shell)
            // The branch now exists, so another create is refused before git runs.
            XCTAssertThrowsError(try RemoteWorktree.create(host: "devbox", dir: repo, branch: "feat/it's", base: "main"))

            XCTAssertThrowsError(try RemoteWorktree.remove(host: "devbox", dir: repo, path: repo), "main checkout is protected")
            try RemoteWorktree.remove(host: "devbox", dir: repo, path: expected)
            XCTAssertFalse(WorktreeKit.list(repo: repo).contains { $0.path == expected }, shell)
        }
    }

    func testMissingFolderAndNonRepositoryReportErrors() throws {
        useShell("/bin/sh")
        XCTAssertThrowsError(try RemoteWorktree.form(host: "devbox", dir: "/nonexistent/raptor")) { error in
            XCTAssertTrue(String(describing: error).contains("folder not found"))
        }
        XCTAssertThrowsError(try RemoteWorktree.form(host: "devbox", dir: makeTempDir())) { error in
            XCTAssertTrue(String(describing: error).contains("not a git repository"))
        }
    }

    func testCreateUsesLocalBaseBranchWhenATagSharesItsName() throws {
        useShell("/bin/sh")
        let repo = try fixtureRepo(env)
        let git = WorktreeKit.gitOut
        _ = try git(repo, ["tag", "release"])
        _ = try git(repo, ["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                           "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "branch tip"])
        _ = try git(repo, ["branch", "release"])
        let path = try RemoteWorktree.create(host: "devbox", dir: repo, branch: "topic", base: "release")
        XCTAssertEqual(try git(path, ["rev-parse", "HEAD"]), try git(repo, ["rev-parse", "refs/heads/release"]))
    }

    func testUnreachableHostNamesSSH() {
        RemoteWorktree.runner = { _, _, _ in ExecResult(stdout: "", stderr: "Connection refused", code: 255) }
        XCTAssertThrowsError(try RemoteWorktree.form(host: "devbox", dir: "/repo")) { error in
            XCTAssertEqual(String(describing: error), "cannot reach devbox over SSH: Connection refused")
        }
    }

    func testValidationOrderAndExistingWorktreeDestination() {
        var facts = RemoteWorktree.parse("""
        top\t/r/app
        wt\t/r/app
        wtbranch\tmain
        wt\t/r/app.feat-x
        wtbranch\tfeat/x
        ref\tmain\t*
        ref\tfeat/x\t
        refok\t1
        dest\t/r/app.new
        """)
        XCTAssertEqual(facts.current, "main")
        XCTAssertEqual(facts.worktrees.map(\.isMain), [true, false])
        XCTAssertEqual(RemoteWorktree.destination(facts, branch: "feat/x"), "/r/app.feat-x")
        XCTAssertEqual(RemoteWorktree.destination(facts, branch: "new"), "/r/app.new")
        XCTAssertNil(RemoteWorktree.validationError(facts, branch: "new", base: "main"))
        XCTAssertEqual(RemoteWorktree.validationError(facts, branch: "new", base: ""), "choose a local base branch")
        facts.destinationExists = true
        XCTAssertEqual(RemoteWorktree.validationError(facts, branch: "new", base: "main"), "destination already exists: /r/app.new")
        facts.branchNameValid = false
        XCTAssertEqual(RemoteWorktree.validationError(facts, branch: "new", base: "main"), "invalid branch name: new")
        XCTAssertEqual(RemoteWorktree.validationError(facts, branch: "", base: "main"), "enter a branch name")
    }
}
