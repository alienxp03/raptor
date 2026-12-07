import Foundation
import RaptorCatalog
import RaptorConfig
import RaptorExecx
import RaptorPaths
import RaptorRex
import RaptorWorktree

/// Instant remote task outcome, printed by `raptor task --host`.
public struct RemoteTaskResult: Encodable, Equatable {
    public var host: String
    public var path: String
    public var branch: String
    public var sessionID: String?
    enum CodingKeys: String, CodingKey {
        case host, path, branch
        case sessionID = "session_id"
    }
}

public enum RemoteTask {
    /// Instant agent worktree in the repository at `dir` on `host`.
    public static func start(cfg: RaptorConfig, host: String, dir: String, context: Ctx,
                             resumePath: String, select: Bool) throws -> RemoteTaskResult {
        guard !dir.isEmpty else { throw MessageError("remote task requires --dir") }
        let candidates = cfg.instantAgentCandidates()
        guard !candidates.isEmpty else { throw MessageError("no agent configured for instant worktrees") }
        let app = select ? try Rex.requestingApp(on: host, context: context) : nil
        return try RemoteWorktree.instant(host: host, dir: dir, candidates: candidates, app: app, resumePath: resumePath)
    }
}

/// Remote worktrees use Git over SSH and are created inside the main checkout,
/// at <main>/.worktrees/<branch>, with the folder excluded from Git status.
enum RemoteWorktree {
    /// What one SSH round trip reports about the repository.
    struct Facts: Equatable {
        var top = ""
        /// The verified main checkout (or bare repository); empty when it
        /// cannot be found, e.g. a --separate-git-dir primary that does not
        /// follow the <repo>.<worktree> convention and has no core.worktree.
        var main = ""
        /// Registered worktrees, main checkout first. When main is empty the
        /// first entry is Git's own record, which may be a metadata folder.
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
    static let script = Rex.mainCheckoutShell + """
    mode=$1; dir=$2
    cd -- "$dir" 2>/dev/null || { printf 'folder not found: %s\\n' "$dir" >&2; exit 3; }
    top=$(git rev-parse --show-toplevel 2>/dev/null) || { printf 'not a git repository: %s\\n' "$dir" >&2; exit 4; }
    cd -- "$top" || exit 3
    # Worktrees live in <main>/.worktrees; keep that folder out of git status.
    raptor_exclude() {
      rx=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
      rx=$rx/info/exclude
      grep -qx '/.worktrees/' "$rx" 2>/dev/null && return 0
      mkdir -p -- "${rx%/*}" 2>/dev/null && printf '%s\\n' /.worktrees/ >> "$rx" 2>/dev/null
      return 0
    }
    case $mode in
    add) raptor_exclude; exec git worktree add -b "$3" -- "$4" "$5" ;;
    remove) exec git worktree remove -- "$3" ;;
    resume)
      common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 4
      cd -P -- "$3" && [ "$PWD" = "$(git rev-parse --show-toplevel)" ] &&
        [ "$common" = "$(git rev-parse --path-format=absolute --git-common-dir)" ] ||
        { printf 'invalid retry worktree: %s\\n' "$3" >&2; exit 4; }
      pwd -P; exit ;;
    instant-add)
      prefix=$3; shift 3
      head=$(git rev-parse --verify "HEAD^{commit}") || exit 4
      raptor_exclude
      for name; do
        dest=$prefix$name
        if [ -e "$dest" ] || [ -L "$dest" ]; then continue; fi
        if detail=$(LC_ALL=C git worktree add -b "$name" -- "$dest" "$head" 2>&1); then
          printf 'created\\t%s\\n' "$name"; exit 0
        fi
        case $detail in
          *"fatal: a branch named '$name' already exists"*|*"fatal: '$dest' already exists"*|*"cannot lock ref 'refs/heads/$name'"*"reference already exists"*) continue ;;
        esac
        printf '%s\\n' "$detail" >&2; exit 1
      done
      printf '%s\\n' 'no available task branch or destination' >&2; exit 1 ;;
    agent)
      shift 2
      for a; do
        if RAPTOR_AGENT_NAME="$a" "${SHELL:-/bin/sh}" -lc 'command -v -- "$RAPTOR_AGENT_NAME"' >/dev/null 2>&1; then
          printf 'agent\\t%s\\n' "$a"; exit 0
        fi
      done
      exit 5 ;;
    esac
    printf 'top\\t%s\\n' "$top"
    # With git init --separate-git-dir, worktree list names the metadata
    # folder as the main worktree; report the verified main checkout instead,
    # or keep Git's entry (for the isMain guard) when it cannot be verified.
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 4
    gitdir=$(git rev-parse --path-format=absolute --git-dir) || exit 4
    main=$(raptor_main)
    [ -z "$main" ] || printf 'main\\t%s\\n' "$main"
    first=1
    git worktree list --porcelain | while IFS= read -r line; do
      case $line in
      "worktree "*)
        if [ -n "$first" ] && [ -n "$main" ]; then printf 'wt\\t%s\\n' "$main"; else printf 'wt\\t%s\\n' "${line#worktree }"; fi
        first= ;;
      "branch refs/heads/"*) printf 'wtbranch\\t%s\\n' "${line#branch refs/heads/}" ;;
      esac
    done
    git for-each-ref --format='ref%09%(refname:strip=2)%09%(HEAD)' refs/heads/
    [ "$mode" = check ] || exit 0
    git check-ref-format --branch "$3" >/dev/null 2>&1 && printf 'refok\\t1\\n'
    # No destination without a verified main checkout: never beside metadata.
    [ -n "$main" ] || exit 0
    dest="$main/.worktrees/$(printf '%s' "$3" | tr / -)"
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
        guard result.code == 0 else { throw failure(host, result) }
        return result.stdout
    }

    static func failure(_ host: String, _ result: ExecResult) -> MessageError {
        var detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.code == 255 { detail = "cannot reach \(host) over SSH" + (detail.isEmpty ? "" : ": " + detail) }
        return MessageError(detail.isEmpty ? "git failed on \(host) (exit \(result.code))" : detail)
    }

    static func parse(_ output: String) -> Facts {
        var facts = Facts()
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { continue }
            switch fields[0] {
            case "top": facts.top = fields[1]
            case "main": facts.main = fields[1]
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

    /// The first candidate agent installed on the host, found through its login
    /// shell's PATH (the environment Rex starts the agent tab with).
    static func agent(host: String, dir: String, candidates: [String]) throws -> String {
        let result = try runner(host, ["agent", dir] + candidates, 15)
        if result.code == 5 {
            throw MessageError("no agent installed on \(host) (tried \(candidates.joined(separator: ", ")))")
        }
        guard result.code == 0 else { throw failure(host, result) }
        for line in result.stdout.split(separator: "\n") where line.hasPrefix("agent\t") {
            let name = String(line.dropFirst(6))
            if candidates.contains(name) { return name }
        }
        throw MessageError("could not check agents on \(host)")
    }

    /// The instant agent worktree on a remote host: a suggested branch from
    /// HEAD at the default-template destination, then a new session on that
    /// host running the agent. Plain git over SSH, like the remote form.
    static func instant(host: String, dir: String, candidates: [String], app: String?, resumePath: String) throws -> RemoteTaskResult {
        let facts = try facts(host, dir)
        let tree: Worktree
        let session: String
        if resumePath.isEmpty {
            let agent = try agent(host: host, dir: facts.top, candidates: candidates)
            tree = try createInstant(host: host, facts: facts, names: WorktreeKit.shuffledTaskWords())
            session = try openAgent(host: host, tree: tree, label: sessionLabel(facts, tree), agent: agent)
        } else {
            let path = try run(host, ["resume", facts.top, resumePath]).trimmingCharacters(in: .newlines)
            guard let registered = facts.worktrees.first(where: { $0.path == path }) else {
                throw MessageError("retry path is not a registered worktree of this repository: \(resumePath)")
            }
            tree = registered
            let label = sessionLabel(facts, tree)
            // Sessions opened before <repo>-<worktree> names carry the branch.
            if let existing = try Rex.sessionForDirectory(host, path, labels: [label, tree.branch]) {
                session = existing
            } else {
                let agent = try agent(host: host, dir: path, candidates: candidates)
                session = try openAgent(host: host, tree: tree, label: label, agent: agent)
            }
        }
        if let app {
            do { try Rex.doOn(host, app, "session.select", kv: ["session_id=" + session]) }
            catch { throw MessageError("session \(session) exists on \(host) for \(tree.path), but switching to it failed: \(error)") }
        }
        return RemoteTaskResult(host: host, path: tree.path, branch: tree.branch, sessionID: session)
    }

    static func createInstant(host: String, facts: Facts, names: [String]) throws -> Worktree {
        guard !facts.main.isEmpty else { throw mainNotFound(host: host, facts: facts) }
        let prefix = facts.main + "/.worktrees/"
        let blocked = Set(facts.branches.compactMap { $0.split(separator: "/").first.map(String.init) })
        let registered = Set(facts.worktrees.map(\.path))
        let available = names.filter { !blocked.contains($0) && !registered.contains(prefix + $0) }
        let out = try run(host, ["instant-add", facts.top, prefix] + available, timeout: 120)
        for line in out.split(separator: "\n") where line.hasPrefix("created\t") {
            let branch = String(line.dropFirst(8))
            if available.contains(branch) { return Worktree(path: prefix + branch, branch: branch) }
        }
        throw MessageError("invalid Git worktree response; inspect \(facts.top) on \(host) before retrying")
    }

    /// Rex.sessionName's rule: <repo>-<worktree>, or the checkout's own folder
    /// when the main checkout cannot be verified.
    static func sessionLabel(_ facts: Facts, _ tree: Worktree) -> String {
        RaptorPaths.sessionName(main: facts.main, worktree: tree.path, branch: tree.branch)
    }

    /// Git records no primary checkout for a --separate-git-dir repository
    /// (unless core.worktree is set), so new worktrees have no safe place.
    static func mainNotFound(host: String, facts: Facts) -> MessageError {
        MessageError("cannot find the main checkout of \(facts.top) on \(host): its Git metadata lives elsewhere; "
            + "keep the main checkout beside its worktrees as <repo> and <repo>.<worktree>, or set core.worktree")
    }

    private static func openAgent(host: String, tree: Worktree, label: String, agent: String) throws -> String {
        let out: String
        do {
            out = try Rex.runOn(host, ["new", label, "-c", tree.path, "--json", "--", agent])
        } catch {
            throw MessageError("worktree \(tree.path) exists on \(host), but its session could not open: \(error)")
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let session = object["session_id"] as? String, !session.isEmpty else {
            throw MessageError("invalid session response for \(tree.path); inspect \(host) before retrying")
        }
        Rex.recordLauncherCreation(host, session, label, tree.path)
        return session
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
