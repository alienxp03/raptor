import Foundation
import OSLog
import RaptorAPI
import RaptorConfig
import RaptorDispatch
import RaptorPanel
import RaptorPaths
import RaptorPullrequest
import RaptorRex
import RaptorRexconfig
import RaptorTask

// Go's flag package, subset: -flag value / -flag=value / bool -flag.
struct Flags {
    private(set) var args: [String]
    private var index = 0

    init(_ args: [String]) { self.args = args }

    private func value(after key: String) -> String? {
        let pair = key.split(separator: "=", maxSplits: 1).map(String.init)
        if pair.count == 2 { return pair[1] }
        guard index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    /// Returns (string values by flag, bool flags, positionals).
    /// Go's flag.Parse stops collecting flags at the first positional; pass
    /// `continuePastPositional: true` only for service-style mixed parsing.
    static func parse(_ argv: [String], valueFlags: Set<String>, boolFlags: Set<String> = [], continuePastPositional: Bool = false) -> (values: [String: String], bools: Set<String>, positional: [String]) {
        var values: [String: String] = [:]
        var bools = Set<String>()
        var positional: [String] = []
        var i = 0
        while i < argv.count {
            let arg = argv[i]
            guard arg.hasPrefix("-"), arg != "-" else {
                positional.append(arg)
                i += 1
                if !continuePastPositional {
                    while i < argv.count {
                        positional.append(argv[i])
                        i += 1
                    }
                }
                continue
            }
            let key = String(arg.drop(while: { $0 == "-" }))
            if boolFlags.contains(key) || (!valueFlags.contains(key) && arg.contains("=") == false && (i + 1 >= argv.count || argv[i + 1].hasPrefix("-"))) {
                if arg.contains("=") {
                    values[key] = String(arg.split(separator: "=", maxSplits: 1).last ?? "")
                } else {
                    bools.insert(key)
                }
                i += 1
                continue
            }
            let pair = key.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 {
                values[pair[0]] = pair[1]
                i += 1
                continue
            }
            if i + 1 < argv.count {
                values[key] = argv[i + 1]
                i += 2
                continue
            }
            values[key] = ""
            i += 1
        }
        return (values, bools, positional)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func out(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

/// fixPath makes rex, gh, git findable when launched from the Rex server,
/// whose PATH is minimal.
func fixPath() {
    let extra = [
        RaptorPaths.home() + "/.local/share/mise/shims",
        RaptorPaths.home() + "/.local/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
        RaptorPaths.home() + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS",
    ]
    var cur = RaptorPaths.env("PATH") ?? ""
    for p in extra where !cur.contains(p) {
        cur = p + ":" + cur
    }
    setenv("PATH", cur, 1)
}

let argv = Array(CommandLine.arguments.dropFirst())

// Rex passes context as flags on every subcommand.
let (globals, _, rest) = Flags.parse(argv, valueFlags: ["session", "block", "client", "title", "host"])
// Before any rex lookup: the Rex server launches us with a minimal PATH.
fixPath()
let env = ProcessInfo.processInfo.environment
let ctxBlock = globals["block"] ?? env["REX_BLOCK"] ?? ""
let ctx = Ctx(
    // Panes no longer export REX_SESSION; fall back to the pane's own session.
    session: globals["session"] ?? env["REX_SESSION"].flatMap { $0.isEmpty ? nil : $0 } ?? Rex.sessionOfBlock(ctxBlock),
    block: ctxBlock,
    client: globals["client"] ?? "",
    title: globals["title"] ?? "",
    host: globals["host"] ?? ""
)

guard let command = rest.first else {
    FileHandle.standardError.write(Data(("usage: raptor [context flags] <init|task|setup|api|direct|direct-queued|last-session|pinned-session|panel|service> [command flags]\n").utf8))
    exit(2)
}
let cfg = RaptorConfig.load()
let sub = Array(rest.dropFirst())

switch command {
case "api":
    Logger(subsystem: "com.alienxp03.raptor", category: "backend").notice("API started pid=\(getpid())")
    let token = CancelToken()
    // Unblock an idle request reader as well as canceling Rex children.
    func installSignal(_ sig: Int32) {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler {
            Logger(subsystem: "com.alienxp03.raptor", category: "backend").error("API received signal \(sig)")
            FileHandle.standardInput.closeFile()
            token.cancel()
        }
        source.resume()
        // Keep the source alive for the process lifetime.
        objc_setAssociatedObject(token, "sig\(sig)", source, .OBJC_ASSOCIATION_RETAIN)
    }
    installSignal(SIGINT)
    installSignal(SIGTERM)
    do {
        let handler = Handler(ctx: ctx, cfg: cfg)
        try handler.serveContext(
            input: PipeInput(FileHandle.standardInput),
            output: PipeOutput(FileHandle.standardOutput),
            cancel: token
        )
        Logger(subsystem: "com.alienxp03.raptor", category: "backend").notice("API serve ended: cancelled=\(token.isCancelled)")
    } catch {
        Logger(subsystem: "com.alienxp03.raptor", category: "backend").error("API failed: \(String(describing: error), privacy: .public)")
        // Go: errors after normal cancellation are not fatal reports.
        if !token.isCancelled {
            fail(String(describing: error))
        }
    }
case "task":
    let (values, bools, _) = Flags.parse(sub, valueFlags: ["repo", "resume", "host", "dir"], boolFlags: ["finish-in-session", "no-select"])
    if let host = values["host"], !host.isEmpty {
        // A pane on another host: git over SSH and a session on that host.
        do {
            if bools.contains("finish-in-session") { fail("--finish-in-session requires a local task") }
            let result = try RemoteTask.start(cfg: cfg, host: host, dir: values["dir"] ?? "",
                                              context: ctx, resumePath: values["resume"] ?? "",
                                              select: !bools.contains("no-select"))
            out(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        } catch {
            fail(String(describing: error))
        }
        exit(0)
    }
    do {
        let result: TaskResult
        if bools.contains("finish-in-session") {
            result = try RaptorTask.start(ctx: ctx, cfg: cfg, explicitRepo: values["repo"] ?? "", resumePath: values["resume"] ?? "", inSession: true)
        } else {
            result = try RaptorTask.launch(ctx: ctx, cfg: cfg, explicitRepo: values["repo"] ?? "", resumePath: values["resume"] ?? "",
                                           executable: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
                                           select: !bools.contains("no-select"))
        }
        let data = try JSONEncoder().encode(result)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    } catch let e as StartError {
        fail(String(describing: e.cause))
    } catch {
        fail(String(describing: error))
    }
case "setup":
    let (values, bools, _) = Flags.parse(sub, valueFlags: ["path"], boolFlags: ["retry"])
    var path = values["path"] ?? ""
    if path.isEmpty {
        path = FileManager.default.currentDirectoryPath
    }
    do {
        try Pullrequest.setup(path: path, retry: bools.contains("retry"))
    } catch {
        fail(String(describing: error))
    }
case "direct":
    // --no-select (local only): open without selecting the requesting client
    // and print the selection for the caller to queue (a Rex action whose app
    // is waiting on it). Without it, direct is unchanged and silent.
    var directArgs = sub
    let noSelect = directArgs.first == "--no-select"
    if noSelect { directArgs.removeFirst() }
    guard directArgs.count >= 2 else {
        FileHandle.standardError.write(Data(("usage: raptor [-host HOST] direct [--no-select] <target> <dir>\n").utf8))
        exit(2)
    }
    let directHost = Rex.normalizeHost(ctx.host)
    if noSelect && !directHost.isEmpty {
        fail("direct --no-select is local only")
    }
    do {
        if noSelect {
            let plan = try RaptorDispatch.dispatchDeferred(target: directArgs[0], dir: directArgs[1], ctx: ctx, cfg: cfg)
            out(String(decoding: try JSONEncoder().encode(plan), as: UTF8.self))
        } else if !directHost.isEmpty {
            // The pane is on that host: everything happens there, and the app is
            // switched through that host's server, never by changing local Rex.
            // A new session or tab needs the requesting app (the given client, or
            // the pane's owner): find it before creating anything.
            let target = directArgs[0]
            let app = target == "session" || target == "tab" ? try Rex.requestingApp(on: directHost, context: ctx) : ""
            _ = try RaptorDispatch.dispatchRemote(host: directHost, target: target, dir: directArgs[1], ctx: ctx) { sessionID, windowID in
                var kv = ["session_id=" + sessionID]
                if !windowID.isEmpty { kv.append("window_id=" + windowID) }
                try Rex.doOn(directHost, app, "session.select", kv: kv)
            }
        } else {
            try RaptorDispatch.dispatch(target: directArgs[0], dir: directArgs[1], ctx: ctx, cfg: cfg)
        }
    } catch {
        fail(String(describing: error))
    }
case "direct-queued":
    // Acknowledges that the caller queued `direct --no-select`'s selection for
    // exactly these IDs ("" when absent). --release revalidates and releases a
    // pending setup journal; any mismatch leaves setup pending.
    var queuedArgs = sub
    let releaseSetup = queuedArgs.first == "--release"
    if releaseSetup { queuedArgs.removeFirst() }
    guard queuedArgs.count == 5 else {
        fail("usage: raptor [context flags] direct-queued [--release] <target> <dir> <session_id> <window_id> <block_id>")
    }
    if !Rex.normalizeHost(ctx.host).isEmpty {
        fail("direct-queued is local only")
    }
    func nonEmpty(_ value: String) -> String? { value.isEmpty ? nil : value }
    do {
        try RaptorDispatch.confirmQueued(
            target: queuedArgs[0], dir: queuedArgs[1],
            result: OpenResult(path: queuedArgs[1], sessionID: nonEmpty(queuedArgs[2]),
                               windowID: nonEmpty(queuedArgs[3]), blockID: nonEmpty(queuedArgs[4])),
            ctx: ctx, release: releaseSetup)
    } catch {
        fail(String(describing: error))
    }
case "init":
    let (values, bools, _) = Flags.parse(sub, valueFlags: ["config"], boolFlags: ["force"])
    let target = values["config"].flatMap { $0.isEmpty ? nil : $0 } ?? Rexconfig.configPath()
    let plugin = Rexconfig.locatePlugin()
    guard !plugin.isEmpty else { fail("Rex plugin not found; reinstall Raptor before running raptor init") }
    do {
        let created = try Rexconfig.apply(configPath: target, plugin: plugin, options: Rexconfig.defaultOptions(), force: bools.contains("force"))
        out("Wired plugin: \(plugin)")
        out("Rex config: \(target)\(created ? " (created)" : " (managed block updated)")")
        out("Bindings: shift+cmd+o opens Raptor; shift+cmd+c opens Checkout pull request;")
        out("shift+cmd+n opens the worktree form;")
        out("cmd+opt+n starts an instant agent worktree (default agent: Pi, Claude, or Codex).")
        out("ctrl+cmd+1..9 jumps directly to pinned session slots.")
        out("Finish with: rex config reload")
    } catch {
        fail(String(describing: error))
    }
case "serve":
    // Resident panel host: owns the NSPanel and the backend child. Spawned
    // detached by the panel client when the socket is missing; under Rex's
    // process chain so file-access grants are inherited.
    // A racing second launch exits; the first host keeps the socket.
    guard Panel.claimHost() else { exit(0) }
    MainActor.assumeIsolated { HostMain.run() }
case "panel":
    let (values, _, _) = Flags.parse(sub, valueFlags: ["mode", "repo", "host", "open-animation"])
    let req = RaptorPanel.Request(
        action: "open",
        mode: values["mode"] ?? "dirs",
        session: ctx.session,
        block: ctx.block,
        client: ctx.client,
        title: ctx.title,
        repo: values["repo"] ?? "",
        host: values["host"] ?? "",
        openAnimation: values["open-animation"] != "false"
    )
    do {
        try Panel.open(req)
    } catch let e as UnavailableError {
        FileHandle.standardError.write(Data((String(describing: e) + "\n").utf8))
        exit(3) // Callers surface the error; there is no app fallback.
    } catch {
        fail(String(describing: error))
    }
case "pinned-session":
    guard (sub.count == 1 || (sub.count == 2 && sub[1] == "--resolve")),
          let slot = Int(sub[0]), (1...9).contains(slot) else {
        fail("usage: raptor [context flags] pinned-session <1..9> [--resolve]")
    }
    do {
        let handler = Handler(ctx: ctx, cfg: cfg)
        if sub.count == 2 {
            let pin = try handler.resolvePinnedSession(slot: slot)
            out(String(decoding: try JSONEncoder().encode(pin), as: UTF8.self))
        } else {
            out(try handler.selectPinnedSession(slot: slot))
        }
    } catch {
        fail(String(describing: error))
    }
case "last", "last-session":
    do {
        out(try Rex.selectLast(ctx))
    } catch {
        fail(String(describing: error))
    }
case "version":
    out(raptorVersion)
default:
    FileHandle.standardError.write(Data(("usage: raptor [context flags] <init|task|setup|api|direct|direct-queued|last-session|pinned-session|panel|serve> [command flags]\n").utf8))
    exit(2)
}
