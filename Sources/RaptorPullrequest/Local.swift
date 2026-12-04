import Foundation
import RaptorRex
import RaptorWorktree

/// LocalCreation captures hook context before a caller creates a worktree with
/// --no-hooks. Register must be called only for an actually new worktree.
public struct LocalCreation {
    var source: String
    var config: String
    var hooks: Bool
}

extension Pullrequest {
    /// PreflightLocal refuses true pre-switch hooks before mutation: there is no
    /// safe interactive terminal yet. Deferred creation hooks must not bypass
    /// approval.
    public static func preflightLocal(source: String) throws -> LocalCreation {
        let src = try canonical(source)
        try checkPreSwitch(src)
        var p = LocalCreation(source: src, config: "", hooks: false)
        for phase in ["pre-start", "post-start", "post-switch"] {
            let out: String
            do {
                out = try command(src, "wt", ["hook", "show", phase, "--format=json"])
            } catch {
                throw MessageError("inspect \(phase) hooks: \(error)")
            }
            guard let hookList = jsonArray(out) else {
                throw MessageError("inspect \(phase) hooks: expected a JSON array")
            }
            p.hooks = p.hooks || !hookList.isEmpty
        }
        if p.hooks {
            p.config = try configStamp(src)
        }
        return p
    }
}

extension LocalCreation {
    /// Register records only configured creation setup, never an existing
    /// worktree. base is the explicit creation base; empty uses the created
    /// worktree's commit, matching instant-task creation's --base commit
    /// argument without a HEAD race.
    public func register(path: String, branch: String, base: String) throws {
        if !hooks {
            return
        }
        let p = try canonical(path)
        let unlock = try lock(p, false)
        defer { unlock() }
        let old = try load(p)
        if validState(p, old) {
            return
        }
        let id = try instance(p)
        var resolvedBase = base
        if resolvedBase.isEmpty {
            resolvedBase = try command(p, "git", ["rev-parse", "--verify", "HEAD^{commit}"])
        }
        var basePath = ""
        for tree in WorktreeKit.list(repo: source) where tree.branch == resolvedBase {
            basePath = tree.path
            break
        }
        try save(p, SetupState(instance: id, config: config, path: p, source: source,
                               branch: branch, base: resolvedBase, basePath: basePath, new: true))
    }
}

extension Pullrequest {
    /// LocalPending reports durable setup, including failed or unreleased setup.
    /// A stale journal is an error, not permission to skip setup silently.
    public static func localPending(_ path: String) throws -> Bool {
        // Ordinary dispatch also accepts paths which Rex will resolve/create. Do
        // not change that contract when no setup journal exists.
        let p = prospectivePath(path)
        let unlock = try lock(p, false)
        defer { unlock() }
        let s = try load(p)
        if s.path.isEmpty || s.complete {
            // Finished setup must not block ordinary navigation after a manual
            // branch change or replacement. Prepare/Register validate new instances.
            return false
        }
        if !validState(p, s) {
            throw MessageError("setup journal does not match this worktree instance: \(p); inspect preserved worktree")
        }
        return !s.complete
    }

    /// LocalStartup claims one NEW terminal runner. after runs only after
    /// successful Setup (for example Pi); any failure leaves a usable login
    /// shell. Never send this command to an existing terminal. Open owns
    /// session/tab recovery instead.
    public static func localStartup(path: String, target: String, after: String...) throws -> [String] {
        try localStartup(path: path, target: target, launch: after)
    }

    public static func localStartup(path: String, target: String, launch: [String]) throws -> [String] {
        let p = try canonical(path)
        let exe = executablePath()
        let unlock = try lock(p, false)
        defer { unlock() }
        var s = try load(p)
        if !validState(p, s) {
            throw MessageError("no valid local setup journal: \(p)")
        }
        if s.opening || !(s.result.sessionID ?? "").isEmpty {
            throw MessageError("worktree preserved at \(p); setup destination already requested (\(s.target ?? ""), session \(s.result.sessionID ?? ""), tab \(s.result.windowID ?? ""), pane \(s.result.blockID ?? "")); inspect/select that destination, then run raptor setup --path \(quote(p)) --retry")
        }
        let wrapper = setupWrapper(exe, p, after: launch)
        s.opening = true
        s.target = target
        try save(p, s)
        return ["/bin/sh", "-c", wrapper]
    }

    /// ResumeLocal selects a previously requested generic destination without
    /// starting another runner. Unknown create results require manual inspection.
    /// Go returned (result, handled, error); failures throw ResumeError carrying
    /// both values.
    /// select: false with a client returns the verified destination unreleased;
    /// the caller queues the selection, then calls releaseQueued.
    public static func resumeLocal(path: String, target: String, ctx: Ctx,
                                   select: Bool = true) throws -> (result: OpenResult, handled: Bool) {
        func handledFailure(_ result: OpenResult, _ error: any Error) -> ResumeError {
            ResumeError(result: result, handled: true, cause: error)
        }
        do {
            let p = try canonical(path)
            let unlock = try lock(p, false)
            defer { unlock() }
            var s = try load(p)
            if !validState(p, s) {
                throw MessageError("invalid setup journal: \(p)")
            }
            if !s.opening {
                return (OpenResult(), false)
            }
            let result = s.result
            if s.target ?? "" != target {
                throw handledFailure(result, MessageError("worktree preserved at \(p); retry original \(s.target ?? "") destination"))
            }
            do {
                try verifyDestination(result)
            } catch {
                throw handledFailure(result, MessageError("worktree preserved at \(p); inspect existing setup destination: \(error)"))
            }
            if !select && !ctx.client.isEmpty {
                return (result, true)
            }
            if !ctx.client.isEmpty {
                try Rex.doAction(client: ctx.client, action: "session.select",
                                 kv: ["session_id=" + (result.sessionID ?? ""), "window_id=" + (result.windowID ?? "")])
            } else {
                _ = try Rex.run("focus", "-s", result.sessionID ?? "", result.blockID ?? "")
            }
            s.released = true
            try save(p, s)
            return (result, true)
        } catch let e as ResumeError {
            throw e
        } catch {
            throw ResumeError(result: OpenResult(), handled: false, cause: error)
        }
    }

    /// LocalDestination saves IDs even on selection failure. released must be
    /// true only after the Rex selection request succeeds (not proof of visual
    /// focus).
    public static func localDestination(path: String, result: OpenResult, released: Bool) throws {
        let p = try canonical(path)
        let unlock = try lock(p, false)
        defer { unlock() }
        var s = try load(p)
        if !validState(p, s) {
            throw MessageError("worktree instance changed: \(p)")
        }
        var stored = result
        stored.path = p
        s.result = stored
        s.released = released
        try save(p, s)
    }

    /// ReleaseQueued acknowledges a deferred selection: the caller queued
    /// session.select for exactly these IDs. It revalidates the instance,
    /// target, stored IDs and destination before releasing setup. Any mismatch
    /// leaves setup pending, so a retry reuses the saved destination. Session
    /// and tab opens record session use only here, after the queue.
    public static func releaseQueued(path: String, target: String, result: OpenResult, ctx: Ctx) throws {
        let p = try canonical(path)
        let unlock = try lock(p, false)
        defer { unlock() }
        var s = try load(p)
        if !validState(p, s) {
            throw MessageError("worktree instance changed: \(p); setup left pending")
        }
        if let stored = s.target, !stored.isEmpty, stored != target {
            throw MessageError("worktree preserved at \(p); destination was requested as \(stored), not \(target); setup left pending")
        }
        let want = [result.sessionID ?? "", result.windowID ?? "", result.blockID ?? ""]
        let have = [s.result.sessionID ?? "", s.result.windowID ?? "", s.result.blockID ?? ""]
        if want.contains("") || want != have {
            throw MessageError("worktree preserved at \(p); queued destination (session \(want[0]), tab \(want[1]), pane \(want[2])) does not match setup (session \(have[0]), tab \(have[1]), pane \(have[2])); setup left pending; retry the open")
        }
        var destination = s.result
        destination.path = p
        try verifyDestination(destination)
        if !s.released {
            s.released = true
            try save(p, s)
        }
        if target == "session" || target == "tab" {
            if have[0] != ctx.session {
                try? Rex.recordSessionUse("", ctx.session)
            }
            try? Rex.recordSessionUse("", have[0])
        }
    }
}
