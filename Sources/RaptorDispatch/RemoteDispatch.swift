import Foundation
import RaptorAgent
import RaptorPaths
import RaptorPullrequest
import RaptorRex

public extension RaptorDispatch {
    /// Opens a directory on a remote Rex host with the given target. The
    /// origin context (session and pane) belongs to that host. `select`
    /// shows a session, or one of its windows, on the requesting app.
    static func dispatchRemote(host: String, target: String, dir: String, ctx: Ctx, launch: [String] = [], resume: OpenResult? = nil,
                               select: (_ sessionID: String, _ windowID: String) throws -> Void) throws -> OpenResult {
        var result = OpenResult(path: dir)
        do {
            if let resume, let session = resume.sessionID, !session.isEmpty {
                result = resume
                switch target {
                case "session": try select(session, "")
                case "tab" where session == ctx.session:
                    guard let window = resume.windowID, !window.isEmpty else { throw RexError("missing preserved tab ID") }
                    try select(session, window)
                case "pane_right", "pane_below":
                    guard session == ctx.session, let block = resume.blockID, !block.isEmpty else { throw RexError("missing preserved pane ID") }
                    try Rex.runOn(host, ["focus", "-s", session, block])
                default: throw RexError("preserved Rex destination does not match this target")
                }
                return result
            }
            try dispatchRemoteInto(host: host, target: target, dir: dir, ctx: ctx, launch: launch, result: &result, select: select)
            return result
        } catch {
            throw DispatchError(result: result, cause: error)
        }
    }
}

extension RaptorDispatch {
    static func remoteJSON(_ host: String, _ args: [String]) throws -> [String: Any] {
        let out = try Rex.runOn(host, args)
        guard let object = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] else {
            throw RexError("invalid Rex reply from \(host)")
        }
        return object
    }

    static func dispatchRemoteInto(host: String, target: String, dir: String, ctx: Ctx, launch: [String],
                                   result: inout OpenResult,
                                   select: (_ sessionID: String, _ windowID: String) throws -> Void) throws {
        let command = launch.isEmpty ? [] : ["--"] + launch
        let name = RaptorPaths.basename(dir)
        switch target {
        case "session":
            let sessionName = Rex.sessionName(host, dir)
            var sid = try Rex.sessionForDirectory(host, dir, labels: [sessionName]) ?? ""
            if sid.isEmpty {
                let created = try remoteJSON(host, ["new", "--json", "-c", dir, sessionName] + command)
                sid = created["session_id"] as? String ?? ""
                guard !sid.isEmpty else { throw RexError("could not create session for \(dir) on \(host)") }
                Rex.recordLauncherCreation(host, sid, sessionName, dir)
            }
            result.sessionID = sid
            try select(sid, "")

        case "tab":
            guard !ctx.session.isEmpty else { throw RexError("no session context") }
            let created = try remoteJSON(host, ["window", "new", "-s", ctx.session, name, "-c", dir, "--json"] + command)
            guard let windowID = created["window_id"] as? String, !windowID.isEmpty else {
                throw RexError("could not identify the new tab")
            }
            result.sessionID = ctx.session
            result.windowID = windowID
            try select(ctx.session, windowID)

        case "pane_right", "pane_below":
            guard !ctx.block.isEmpty else { throw RexError("no block context") }
            let created = try remoteJSON(host, ["split", "-s", ctx.session, "-b", ctx.block,
                                                "--split=" + splitDirection(target), "-c", dir, "--json"] + command)
            guard let block = (created["block_ids"] as? [String])?.first, !block.isEmpty else {
                throw RexError("could not identify the new pane; inspect Rex before retrying")
            }
            result.sessionID = ctx.session
            result.blockID = block
            try Rex.runOn(host, ["focus", "-s", ctx.session, block])

        case "here":
            guard !ctx.block.isEmpty else { throw RexError("no block context") }
            let process = try? Rex.deletionAPI(host, "com.superlogical.terminal.process", [
                "session_id": ctx.session, "block_id": ctx.block, "args": [:] as [String: Any],
            ])
            let shell = (process?["foreground"] as? [String: Any])?["name"] as? String ?? ""
            switch shell {
            case "zsh", "bash", "sh", "dash", "ksh", "fish", "nu", "elvish":
                try Rex.runOn(host, ["send", "-s", ctx.session, "-b", ctx.block, try shellCD(shell, dir)])
                if !launch.isEmpty {
                    try Rex.runOn(host, ["send", "-s", ctx.session, "-b", ctx.block, AgentLaunch.shellLine(launch) + "\n"])
                }
            default:
                throw RexError("pane is not at a shell prompt")
            }

        default:
            throw RexError("unknown target \(Rex.jsonQuote(target))")
        }
    }
}
