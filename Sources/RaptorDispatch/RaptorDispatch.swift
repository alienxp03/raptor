import Foundation
import RaptorAgent
import RaptorConfig
import RaptorPaths
import RaptorPullrequest
import RaptorRex

/// Namespace for the ported internal/dispatch package: open-target dispatch
/// (session/tab/here/pane) plus previous-location recording.
public enum RaptorDispatch {}

/// Thrown where Go returned (result, error) from DispatchResult so recovery
/// keeps every resource identity even if selection fails.
public struct DispatchError: Error, CustomStringConvertible {
    public let result: OpenResult
    public let cause: any Error
    public var description: String { String(describing: cause) }
}

/// Lenient rex JSON responses: missing keys decode as Go zero values.
struct NewSessionResponse: Decodable {
    var sessionID: String?
    enum CodingKeys: String, CodingKey { case sessionID = "session_id" }
    init(from decoder: Decoder) throws {
        sessionID = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .sessionID)
    }
}

struct NewWindowResponse: Decodable {
    var windowID: String?
    enum CodingKeys: String, CodingKey { case windowID = "window_id" }
    init(from decoder: Decoder) throws {
        windowID = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .windowID)
    }
}

struct SplitResponse: Decodable {
    var blockIDs: [String]?
    enum CodingKeys: String, CodingKey { case blockIDs = "block_ids" }
    init(from decoder: Decoder) throws {
        blockIDs = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String].self, forKey: .blockIDs)
    }
}

struct BlockPlacementResponse: Decodable {
    struct Block: Decodable {
        var windowID: String?
        enum CodingKeys: String, CodingKey { case windowID = "window_id" }
        init(from decoder: Decoder) throws {
            windowID = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .windowID)
        }
    }
    var block: Block?
    enum CodingKeys: String, CodingKey { case block }
    init(from decoder: Decoder) throws {
        block = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Block.self, forKey: .block)
    }
}

/// rex.Run's two-value shape: stdout survives nonzero exits for parsing.
func rexRun(_ args: [String]) throws -> String {
    let r = try Rex.runCmd(dir: "", timeout: 15, name: "rex", args: args)
    if r.code != 0 {
        throw RexError("rex \(args.joined(separator: " ")): \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return r.stdout
}

public extension RaptorDispatch {
    /// TeachZoxide records the opened directory in the frecency database
    /// (sesh's AddToZoxide parity). Injectable so tests observe instead of
    /// writing the real database.
    static var teachZoxide: (String) -> Void = { Rex.zoxideAdd($0) }

    /// Dispatch opens dir with the given target, mirroring the old shell script.
    /// `launch` runs as the new session/tab/pane's command (agent invocation).
    static func dispatch(target: String, dir: String, ctx: Ctx, cfg: RaptorConfig, launch: [String] = []) throws {
        _ = try dispatchResult(target: target, dir: dir, ctx: ctx, cfg: cfg, launch: launch)
    }

    /// DispatchResult retains exact resource identities even if selection fails.
    static func dispatchResult(target: String, dir: String, ctx: Ctx, cfg: RaptorConfig, launch: [String] = []) throws -> OpenResult {
        var result = OpenResult(path: dir)
        do {
            try dispatchInto(target: target, dir: dir, ctx: ctx, cfg: cfg, result: &result, launch: launch)
            return result
        } catch {
            throw DispatchError(result: result, cause: error)
        }
    }

    /// DispatchDeferred opens like Dispatch but leaves the requesting client's
    /// selection to the caller, for a Rex action whose app is waiting on it (a
    /// nested client select would wait on that same app until Rex's timeout).
    /// Without a client it behaves exactly like Dispatch. When `select` is set
    /// the caller queues session.select for the returned IDs, then, when
    /// `finalize` is set, calls confirmQueued. Setup stays pending until then.
    static func dispatchDeferred(target: String, dir: String, ctx: Ctx, cfg: RaptorConfig) throws -> DeferredOpen {
        var result = OpenResult(path: dir)
        let pending: Bool
        do {
            pending = try dispatchInto(target: target, dir: dir, ctx: ctx, cfg: cfg, result: &result, select: false)
        } catch {
            throw DispatchError(result: result, cause: error)
        }
        let deferred = !ctx.client.isEmpty && target != "here" && !(result.sessionID ?? "").isEmpty
        return DeferredOpen(target: target, path: result.path.isEmpty ? dir : result.path,
                            sessionID: result.sessionID, windowID: result.windowID, blockID: result.blockID,
                            select: deferred,
                            finalize: deferred && (pending || target == "session" || target == "tab"),
                            release: deferred && pending)
    }

    /// ConfirmQueued runs after the caller queued a deferred selection. With
    /// release it revalidates the setup journal and destination before releasing
    /// the setup runner. Otherwise it records what a direct select records:
    /// session history for a session, and zoxide for a session or tab.
    static func confirmQueued(target: String, dir: String, result: OpenResult, ctx: Ctx, release: Bool) throws {
        if release {
            try Pullrequest.releaseQueued(path: dir, target: target, result: result, ctx: ctx)
            return
        }
        switch target {
        case "session":
            guard let sid = result.sessionID, !sid.isEmpty else {
                throw RexError("no queued session")
            }
            if ctx.session != sid {
                try? Rex.recordSessionUse("", ctx.session)
            }
            try? Rex.recordSessionUse("", sid)
            teachZoxide(dir)
        case "tab":
            teachZoxide(dir)
        default:
            break
        }
    }
}

/// The deferred selection a Rex action queues on its own app.
public struct DeferredOpen: Codable, Equatable {
    public var target: String
    public var path: String
    public var sessionID: String?
    public var windowID: String?
    public var blockID: String?
    /// Queue session.select for sessionID/windowID on the requesting app.
    public var select: Bool
    /// After queueing, run confirmQueued (`direct-queued`).
    public var finalize: Bool
    /// The setup journal is pending: confirmQueued must release it.
    public var release: Bool

    enum CodingKeys: String, CodingKey {
        case target, path, select, finalize, release
        case sessionID = "session_id"
        case windowID = "window_id"
        case blockID = "block_id"
    }
}

extension RaptorDispatch {
    /// Returns whether a setup journal was pending. select: false defers the
    /// requesting client's selection (see dispatchDeferred) when there is one.
    @discardableResult
    static func dispatchInto(target: String, dir: String, ctx: Ctx, cfg: RaptorConfig, result: inout OpenResult,
                             launch: [String] = [], select: Bool = true) throws -> Bool {
        let deferSelect = !select && !ctx.client.isEmpty
        let pending = try Pullrequest.localPending(dir)
        if pending && (target == "session" || target == "tab") {
            do {
                result = try Pullrequest.open(path: dir, target: target, ctx: ctx, launch: launch, select: !deferSelect)
            } catch let error as OpenError {
                result = error.result
                throw RexError("worktree preserved at \(dir); setup destination: \(error)")
            } catch {
                result = OpenResult()
                throw RexError("worktree preserved at \(dir); setup destination: \(error)")
            }
            return pending
        }
        if pending && target == "here" {
            throw RexError("worktree preserved at \(dir); setup pending: choose Session or Tab; setup cannot be injected Here")
        }
        switch target {
        case "session":
            if ctx.client.isEmpty {
                throw RexError("no client context")
            }
            let name = Rex.sessionName("", dir)
            var sid = try Rex.sessionForDirectory("", dir, labels: [name]) ?? ""
            if sid.isEmpty {
                var args = ["new", "--json", "-c", dir, name]
                if !launch.isEmpty {
                    args.append("--")
                    args.append(contentsOf: launch)
                }
                let out = try rexRun(args)
                let res = Rex.decodeJSON(NewSessionResponse.self, from: Data(out.utf8))
                guard let created = res?.sessionID, !created.isEmpty else {
                    throw RexError("could not create session for \(dir)")
                }
                sid = created
                Rex.recordLauncherCreation("", sid, name, dir)
            }
            result.sessionID = sid
            if deferSelect {
                // History and zoxide follow the caller's queued selection.
                return pending
            }
            try Rex.selectSession(ctx, sid)
            teachZoxide(dir)
            return pending

        case "tab":
            if ctx.session.isEmpty {
                throw RexError("no session context")
            }
            var args = ["window", "new", "-s", ctx.session, RaptorPaths.basename(dir), "-c", dir, "--json"]
            if !launch.isEmpty {
                args.append("--")
                args.append(contentsOf: launch)
            }
            let out = try rexRun(args)
            let res = Rex.decodeJSON(NewWindowResponse.self, from: Data(out.utf8))
            guard let windowID = res?.windowID, !windowID.isEmpty else {
                throw RexError("could not identify the new tab")
            }
            result.sessionID = ctx.session
            result.windowID = windowID
            if deferSelect {
                return pending
            }
            if !ctx.client.isEmpty {
                try Rex.doAction(client: ctx.client, action: "session.select",
                                 kv: ["session_id=" + ctx.session, "window_id=" + windowID])
            } else {
                _ = try Rex.run("focus", "-s", ctx.session, windowID)
            }
            teachZoxide(dir)
            return pending

        case "pane_right", "pane_below":
            if ctx.block.isEmpty {
                throw RexError("no block context")
            }
            if pending {
                do {
                    let (resumed, handled) = try Pullrequest.resumeLocal(path: dir, target: target, ctx: ctx,
                                                                         select: !deferSelect)
                    if handled {
                        if deferSelect { result = resumed }
                        return pending
                    }
                } catch let error as ResumeError {
                    throw error
                }
            }
            let dirFlag = "--split=" + splitDirection(target)
            var args = ["split", "-s", ctx.session, "-b", ctx.block, dirFlag, "-c", dir, "--json"]
            if pending {
                let startup = try Pullrequest.localStartup(path: dir, target: target, launch: launch)
                args.append("--")
                args.append(contentsOf: startup)
            } else if !launch.isEmpty {
                args.append("--")
                args.append(contentsOf: launch)
            }
            var out = ""
            var createErr: (any Error)?
            do {
                out = try rexRun(args)
            } catch {
                createErr = error
            }
            let res = Rex.decodeJSON(SplitResponse.self, from: Data(out.utf8))
            var destination = OpenResult(path: dir, sessionID: ctx.session)
            if let first = res?.blockIDs?.first {
                destination.blockID = first
            }
            if pending {
                try Pullrequest.localDestination(path: dir, result: destination, released: false)
            }
            if let err = createErr {
                if pending {
                    throw RexError("worktree preserved at \(dir); pane creation uncertain; inspect Rex before retrying: \(err)")
                }
                throw err
            }
            guard let blockIDs = res?.blockIDs, !blockIDs.isEmpty else {
                throw RexError("could not identify the new pane; inspect Rex before retrying")
            }
            _ = try Rex.run("focus", "-s", ctx.session, blockIDs[0])
            if !ctx.client.isEmpty || pending {
                // Server focus alone does not select the pane's window on the
                // requesting app, particularly while the native picker has focus.
                let payload = Rex.marshalSorted(["block_id": blockIDs[0]])
                let describeOut = try rexRun(["api", "call", "-s", ctx.session, "session.describe_block", payload])
                let placement = Rex.decodeJSON(BlockPlacementResponse.self, from: Data(describeOut.utf8))
                guard let windowID = placement?.block?.windowID, !windowID.isEmpty else {
                    throw RexError("could not identify the new pane's window")
                }
                destination.windowID = windowID
                if pending {
                    try Pullrequest.localDestination(path: dir, result: destination, released: false)
                }
                if deferSelect {
                    // Setup stays unreleased until the caller confirms its queue.
                    result = destination
                    return pending
                }
                if !ctx.client.isEmpty {
                    try Rex.doAction(client: ctx.client, action: "session.select",
                                     kv: ["session_id=" + ctx.session, "window_id=" + windowID])
                }
            }
            if pending {
                try Pullrequest.localDestination(path: dir, result: destination, released: true)
            }
            return pending

        case "here":
            if ctx.block.isEmpty {
                throw RexError("no block context")
            }
            let shell = Rex.blockForeground(ctx.block)
            switch shell {
            case "zsh", "bash", "sh", "dash", "ksh", "fish", "nu", "elvish":
                let command = try shellCD(shell, dir)
                _ = try Rex.run("send", "-b", ctx.block, command)
                if !launch.isEmpty {
                    // The agent command is data, never executable shell input.
                    _ = try Rex.run("send", "-b", ctx.block, AgentLaunch.shellLine(launch) + "\n")
                }
                return pending
            default:
                throw RexError("pane is not at a shell prompt")
            }

        default:
            throw RexError("unknown target \(Rex.jsonQuote(target))")
        }
    }

    /// shellCD quotes paths as data, never as executable shell input.
    static func shellCD(_ shell: String, _ dir: String) throws -> String {
        if containsControlCharacter(dir) {
            throw RexError("directory contains terminal control characters")
        }
        if shell == "nu" || shell == "elvish" {
            // These shells do not use POSIX quote concatenation. Keep their existing
            // simple-path support, but do not guess an escaping syntax.
            if dir.contains("'") {
                throw RexError("directory contains quotes unsupported by cd here in \(shell); use a new tab")
            }
            var d = dir
            if d.hasPrefix("-") {
                d = "./" + d
            }
            return "cd '" + d + "'\n"
        }
        return "cd -- '" + dir.replacingOccurrences(of: "'", with: "'\\''") + "'\n"
    }

    /// Go's unicode.IsControl (the Cc category).
    static func containsControlCharacter(_ s: String) -> Bool {
        for c in s.unicodeScalars where c.value < 0x20 || (0x7f...0x9f).contains(c.value) {
            return true
        }
        return false
    }
}
