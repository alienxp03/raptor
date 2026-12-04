import Foundation
import RaptorCatalog
import RaptorExecx
import RaptorPaths
import RaptorRex
import RaptorWorktree

/// The New Worktree form for a repository on a remote Rex host. Git runs on
/// that host over SSH (the route the launcher's remote folder scans use), so
/// the remote needs only git: no Raptor or Worktrunk install. Destinations
/// follow Worktrunk's default template, `<main>/../<repo>.<branch>`.
enum RemoteWorktree {
    /// What one SSH round trip reports about the repository.
    struct Facts: Equatable {
        var top = ""
        /// Registered worktrees, main checkout first.
        var worktrees: [Worktree] = []
        var branches: [String] = []
        var current = ""
        /// Set when a branch was checked: Git accepts the name.
        var branchNameValid = false
        /// Set when a branch was checked: the default-template destination.
        var destination = ""
        var destinationExists = false
    }

    /// One script serves every operation. It avoids \\ and \' so that it
    /// survives any login shell's single quotes, fish included.
    /// Usage: sh -c SCRIPT raptor <mode> <dir> [args...]
    static let script = """
    mode=$1; dir=$2
    cd -- "$dir" 2>/dev/null || { printf 'folder not found: %s\\n' "$dir" >&2; exit 3; }
    top=$(git rev-parse --show-toplevel 2>/dev/null) || { printf 'not a git repository: %s\\n' "$dir" >&2; exit 4; }
    cd -- "$top" || exit 3
    case $mode in
    add) exec git worktree add -b "$3" -- "$4" "$5" ;;
    remove) exec git worktree remove -- "$3" ;;
    esac
    printf 'top\\t%s\\n' "$top"
    git worktree list --porcelain | while IFS= read -r line; do
      case $line in
      "worktree "*) printf 'wt\\t%s\\n' "${line#worktree }" ;;
      "branch refs/heads/"*) printf 'wtbranch\\t%s\\n' "${line#branch refs/heads/}" ;;
      esac
    done
    git for-each-ref --format='ref%09%(refname:strip=2)%09%(HEAD)' refs/heads/
    [ "$mode" = check ] || exit 0
    git check-ref-format --branch "$3" >/dev/null 2>&1 && printf 'refok\\t1\\n'
    main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
    dest="${main%/*}/${main##*/}.$(printf '%s' "$3" | tr / -)"
    printf 'dest\\t%s\\n' "$dest"
    if [ -e "$dest" ] || [ -L "$dest" ]; then printf 'exists\\t1\\n'; fi
    """

    /// Rex host labels name SSH hosts, as for the launcher's remote scans.
    /// A shared control connection keeps per-keystroke previews fast.
    static var runner: (_ host: String, _ arguments: [String], _ timeout: TimeInterval) throws -> ExecResult = { host, arguments, timeout in
        let remote = command(arguments)
        // Unix socket paths are short (104 bytes), so not under $TMPDIR; ~/.ssh is private.
        let sshDir = RaptorPaths.home() + "/.ssh"
        try? FileManager.default.createDirectory(atPath: sshDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let control = sshDir + "/raptor-%C"
        return try Rex.runCmd(dir: "", timeout: timeout, name: "ssh", args: [
            "-o", "BatchMode=yes", "-o", "ConnectTimeout=4",
            "-o", "ControlMaster=auto", "-o", "ControlPath=" + control, "-o", "ControlPersist=120",
            host, remote,
        ])
    }

    /// The command line SSH hands to the remote login shell.
    static func command(_ arguments: [String]) -> String {
        (["sh", "-c", script, "raptor"] + arguments).map(shellQuote).joined(separator: " ")
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    static func run(_ host: String, _ arguments: [String], timeout: TimeInterval = 15) throws -> String {
        let result = try runner(host, arguments, timeout)
        guard result.code == 0 else {
            var detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.code == 255 { detail = "cannot reach \(host) over SSH" + (detail.isEmpty ? "" : ": " + detail) }
            throw MessageError(detail.isEmpty ? "git failed on \(host) (exit \(result.code))" : detail)
        }
        return result.stdout
    }

    static func parse(_ output: String) -> Facts {
        var facts = Facts()
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { continue }
            switch fields[0] {
            case "top": facts.top = fields[1]
            case "wt": facts.worktrees.append(Worktree(path: fields[1], isMain: facts.worktrees.isEmpty))
            case "wtbranch":
                if !facts.worktrees.isEmpty { facts.worktrees[facts.worktrees.count - 1].branch = fields[1] }
            case "ref":
                facts.branches.append(fields[1])
                if fields.count == 3 && fields[2] == "*" { facts.current = fields[1] }
            case "refok": facts.branchNameValid = fields[1] == "1"
            case "dest": facts.destination = fields[1]
            case "exists": facts.destinationExists = fields[1] == "1"
            default: continue
            }
        }
        return facts
    }

    static func facts(_ host: String, _ dir: String, branch: String? = nil) throws -> Facts {
        let arguments = branch.map { ["check", dir, $0] } ?? ["form", dir]
        let facts = parse(try run(host, arguments))
        guard !facts.top.isEmpty else { throw MessageError("not a git repository on \(host): \(dir)") }
        return facts
    }

    /// WorktreeKit.previewPath's rule: a branch that already has a worktree
    /// keeps it; otherwise the default-template destination.
    static func destination(_ facts: Facts, branch: String) -> String {
        facts.worktrees.first { $0.branch == branch }?.path ?? facts.destination
    }

    /// WorktreeKit.validate, over the reported facts. Nil when creation may go ahead.
    static func validationError(_ facts: Facts, branch: String, base: String) -> String? {
        if branch.isEmpty { return "enter a branch name" }
        if !facts.branchNameValid { return "invalid branch name: \(branch)" }
        if facts.branches.contains(branch) { return "branch already exists: \(branch)" }
        if base.isEmpty { return "choose a local base branch" }
        if !facts.branches.contains(base) { return "local base branch not found: \(base)" }
        let path = destination(facts, branch: branch)
        if path.isEmpty { return "cannot find the main checkout" }
        if facts.destinationExists { return "destination already exists: \(path)" }
        if facts.worktrees.contains(where: { $0.path == path }) { return "destination is already registered as a worktree" }
        return nil
    }

    static func form(host: String, dir: String) throws -> (repo: String, info: Worktrees) {
        let facts = try facts(host, dir)
        let info = Worktrees(
            branches: facts.branches,
            baseBranch: facts.branches.contains(facts.current) ? facts.current : (facts.branches.first ?? ""),
            suggestedBranch: WorktreeKit.suggestTaskNameFast(branches: facts.branches))
        return (facts.top, info)
    }

    static func branches(host: String, dir: String) throws -> [String] {
        try facts(host, dir).branches
    }

    static func preview(host: String, dir: String, branch: String, base: String) throws -> (path: String, error: String) {
        guard !branch.isEmpty else { return ("", "enter a branch name") }
        let facts = try facts(host, dir, branch: branch)
        return (destination(facts, branch: branch), validationError(facts, branch: branch, base: base) ?? "")
    }

    /// Validates against fresh facts, then creates with plain git.
    static func create(host: String, dir: String, branch: String, base: String) throws -> String {
        guard !branch.isEmpty else { throw MessageError("enter a branch name") }
        let facts = try facts(host, dir, branch: branch)
        if let error = validationError(facts, branch: branch, base: base) { throw MessageError(error) }
        let path = destination(facts, branch: branch)
        _ = try run(host, ["add", facts.top, branch, path, "refs/heads/" + base], timeout: 120)
        return path
    }

    /// No force and no branch deletion, like the local remove.
    static func remove(host: String, dir: String, path: String) throws {
        let facts = try facts(host, dir)
        guard let tree = facts.worktrees.first(where: { $0.path == path }) else {
            throw MessageError("unknown worktree: \(path)")
        }
        if tree.isMain { throw MessageError("cannot remove the primary worktree") }
        _ = try run(host, ["remove", facts.top, path], timeout: 60)
    }
}
