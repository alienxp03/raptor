import Foundation
import RaptorConfig
import RaptorExecx
import RaptorRex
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

            let expected = repo + "/.worktrees/feat-it's"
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
            // The nested worktree folder stays out of the main checkout's status.
            XCTAssertEqual(try WorktreeKit.gitOut(dir: repo, args: ["status", "--porcelain", "--untracked-files=all"])
                .split(separator: "\n").filter { $0.contains(".worktrees") }, [], shell)
            let again = try RemoteWorktree.create(host: "devbox", dir: repo, branch: "again", base: "main")
            XCTAssertEqual(try readFile(repo + "/.git/info/exclude").components(separatedBy: "\n")
                .filter { $0 == "/.worktrees/" }.count, 1, shell)
            // The branch now exists, so another create is refused before git runs.
            XCTAssertThrowsError(try RemoteWorktree.create(host: "devbox", dir: repo, branch: "feat/it's", base: "main"))

            XCTAssertThrowsError(try RemoteWorktree.remove(host: "devbox", dir: repo, path: repo), "main checkout is protected")
            try RemoteWorktree.remove(host: "devbox", dir: repo, path: expected)
            try RemoteWorktree.remove(host: "devbox", dir: repo, path: again)
            XCTAssertFalse(WorktreeKit.list(repo: repo).contains { $0.path == expected }, shell)
        }
    }

    /// git init --separate-git-dir: worktree list names the metadata folder,
    /// but the checkout itself is the main worktree; names derive from it.
    func testSeparateGitDirPrimaryCheckoutIsTheMainWorktree() throws {
        useShell("/bin/sh")
        let root = URL(fileURLWithPath: makeTempDir()).resolvingSymlinksInPath().path
        let repo = root + "/task repo"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: false)
        for args in [
            ["init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata"],
            ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "start"],
        ] {
            _ = try WorktreeKit.gitOut(dir: repo, args: args)
        }
        let facts = try RemoteWorktree.facts("devbox", repo, branch: "otter")
        XCTAssertEqual(facts.worktrees.first?.path, repo)
        XCTAssertEqual(facts.destination, repo + "/.worktrees/otter")
        let tree = try RemoteWorktree.createInstant(host: "devbox", facts: facts, names: ["crab"])
        XCTAssertEqual(tree.path, repo + "/.worktrees/crab")
        XCTAssertTrue(try readFile(root + "/external-metadata/info/exclude").contains("/.worktrees/"))
        XCTAssertEqual(RemoteWorktree.sessionLabel(facts, tree), "task-repo-crab")
    }

    /// From a linked worktree of a --separate-git-dir repository, the verified
    /// sibling primary (dots in both names) is the main worktree: no
    /// <metadata>.<branch> destinations, and labels match local session names.
    func testSeparateGitDirLinkedWorktreeUsesTheSiblingPrimary() throws {
        for shell in shells() {
            useShell(shell)
            let root = makeTempDir()
            let repo = root + "/task.repo"
            let linked = root + "/task.repo.otter.v2"
            try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: false)
            // An unrelated repository named like a shorter prefix.
            try FileManager.default.createDirectory(atPath: root + "/task", withIntermediateDirectories: false)
            _ = try WorktreeKit.gitOut(dir: root + "/task", args: ["init", "-q", "-b", "main"])
            for args in [
                ["init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata"],
                ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "start"],
                ["worktree", "add", "-q", "-b", "otter", linked],
            ] {
                _ = try WorktreeKit.gitOut(dir: repo, args: args)
            }
            let real = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
            let facts = try RemoteWorktree.facts("devbox", linked, branch: "crab")
            XCTAssertEqual(facts.main, real + "/task.repo", shell)
            XCTAssertEqual(facts.worktrees.first?.path, real + "/task.repo", shell)
            XCTAssertEqual(facts.worktrees.map(\.isMain), [true, false], shell)
            XCTAssertEqual(facts.destination, real + "/task.repo/.worktrees/crab", shell)
            XCTAssertNil(RemoteWorktree.validationError(facts, branch: "crab", base: "main"), shell)
            let tree = try RemoteWorktree.createInstant(host: "devbox", facts: facts, names: ["crab"])
            XCTAssertEqual(tree.path, real + "/task.repo/.worktrees/crab", shell)
            // From the nested worktree, the primary is still found and verified.
            let nested = try RemoteWorktree.facts("devbox", tree.path, branch: "seal")
            XCTAssertEqual(nested.main, real + "/task.repo", shell)
            XCTAssertEqual(nested.destination, real + "/task.repo/.worktrees/seal", shell)
            XCTAssertEqual(RemoteWorktree.sessionLabel(facts, tree), "task.repo-crab", shell)
            XCTAssertEqual(RemoteWorktree.sessionLabel(facts, Worktree(path: real + "/task.repo.otter.v2", branch: "otter")),
                           Rex.sessionName("", linked), shell)
            XCTAssertEqual(Rex.sessionName("", linked), "task.repo-otter.v2", shell)
            XCTAssertEqual(Rex.sessionName("", tree.path), "task.repo-crab", shell)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/external-metadata.crab"), shell)
            XCTAssertThrowsError(try RemoteWorktree.remove(host: "devbox", dir: linked, path: real + "/task.repo"), shell)
        }
    }

    /// No verifiable primary: creation is refused before Git runs, nothing
    /// appears beside the metadata folder, and labels use the checkout folder.
    func testUndiscoverableSeparateGitDirPrimaryRefusesCreation() throws {
        useShell("/bin/sh")
        let root = URL(fileURLWithPath: makeTempDir()).resolvingSymlinksInPath().path
        let primary = root + "/custom-primary"
        try FileManager.default.createDirectory(atPath: primary, withIntermediateDirectories: false)
        for args in [
            ["init", "-q", "-b", "main", "--separate-git-dir", root + "/external-metadata"],
            ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "start"],
            ["worktree", "add", "-q", "-b", "otter", root + "/ledger.otter"],
        ] {
            _ = try WorktreeKit.gitOut(dir: primary, args: args)
        }
        _ = try? WorktreeKit.gitOut(dir: primary, args: ["config", "--unset-all", "core.worktree"])
        let linked = root + "/ledger.otter"
        let facts = try RemoteWorktree.facts("devbox", linked, branch: "crab")
        XCTAssertEqual(facts.main, "")
        XCTAssertEqual(facts.destination, "")
        XCTAssertEqual(try RemoteWorktree.preview(host: "devbox", dir: linked, branch: "crab", base: "main").error,
                       "cannot find the main checkout")
        XCTAssertThrowsError(try RemoteWorktree.createInstant(host: "devbox", facts: facts, names: ["crab"])) { error in
            XCTAssertTrue(String(describing: error).contains("cannot find the main checkout"))
        }
        XCTAssertThrowsError(try RemoteWorktree.create(host: "devbox", dir: linked, branch: "crab", base: "main"))
        let entries = try FileManager.default.contentsOfDirectory(atPath: root)
        XCTAssertEqual(entries.filter { $0.hasPrefix("external-metadata.") }, [])
        XCTAssertEqual(WorktreeKit.list(repo: primary).count, 2)
        let tree = Worktree(path: linked, branch: "otter")
        XCTAssertEqual(RemoteWorktree.sessionLabel(facts, tree), "ledger.otter")
        XCTAssertEqual(Rex.sessionName("", linked), "ledger.otter")
        // From the primary itself the repository is fully known.
        let fromPrimary = try RemoteWorktree.facts("devbox", primary, branch: "crab")
        XCTAssertEqual(fromPrimary.main, primary)
        XCTAssertEqual(fromPrimary.destination, primary + "/.worktrees/crab")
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

    func testInstantCreationSkipsOccupiedNamesAndPreservesExistingFiles() throws {
        useShell("/bin/sh")
        let repo = try fixtureRepo(env)
        _ = try WorktreeKit.gitOut(dir: repo, args: ["branch", "oak/topic"])
        try put(repo + "/.worktrees/elm/keep", "original")
        let facts = try RemoteWorktree.facts("devbox", repo)
        // Another invocation has claimed this name since the snapshot.
        _ = try WorktreeKit.gitOut(dir: repo, args: ["branch", "ash"])
        let tree = try RemoteWorktree.createInstant(host: "devbox", facts: facts, names: ["oak", "elm", "ash", "fir"])
        XCTAssertEqual(tree, Worktree(path: repo + "/.worktrees/fir", branch: "fir"))
        XCTAssertEqual(try readFile(repo + "/.worktrees/elm/keep"), "original")
        XCTAssertThrowsError(try RemoteWorktree.createInstant(host: "devbox", facts: facts, names: ["elm", "fir"]))
    }

    func testRemoteTaskResolvesPaneOwnerAndResumesWithoutSelection() throws {
        useShell("/bin/sh")
        let repo = try fixtureRepo(env)
        let agent = repo + "/My Agent"
        try put(agent, "#!/bin/sh\nexit 0\n")
        let cfg = RaptorConfig(agent: agent, agents: [agent])
        let ctx = Ctx(session: "session:origin", block: "block:origin")
        let log = repo + "/rex.log"
        env.set("CALL_LOG", log)
        try fakeTool(env, "rex", """
            echo "$*" >> "$CALL_LOG"
            case " $* " in
            *' session.describe_block '*) echo '{"block":{"owner":"client:remote"}}' ;;
            *' client.list '*) echo '{"clients":[{"client_id":"client:remote","info":{"kind":"app"}}]}' ;;
            *' new '*) echo '{"session_id":"session:created"}' ;;
            *' ls --json '*) echo '{"sessions":[]}' ;;
            *) echo '{}' ;;
            esac
            """)
        let created = try RemoteTask.start(cfg: cfg, host: "devbox", dir: repo, context: ctx,
                                           resumePath: "", select: true)
        XCTAssertTrue(try readFile(log).contains("-C client:remote do session.select session_id=session:created"))
        XCTAssertTrue(try readFile(log).contains("-- " + agent))
        try Data().write(to: URL(fileURLWithPath: log))
        let before = WorktreeKit.list(repo: repo)
        let resumed = try RemoteTask.start(cfg: cfg, host: "devbox", dir: repo, context: Ctx(),
                                           resumePath: created.path, select: false)
        XCTAssertEqual(resumed, created)
        XCTAssertEqual(WorktreeKit.list(repo: repo), before)
        let calls = try readFile(log)
        XCTAssertFalse(calls.contains("session.select") || calls.contains("focus_window") || calls.contains("client.list"))
        XCTAssertThrowsError(try RemoteTask.start(cfg: cfg, host: "devbox", dir: repo, context: Ctx(),
                                                  resumePath: "", select: true))
        XCTAssertEqual(WorktreeKit.list(repo: repo), before)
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
