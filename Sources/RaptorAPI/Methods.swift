import Foundation
import RaptorAgent
import RaptorCatalog
import RaptorConfig
import RaptorDispatch
import RaptorPaths
import RaptorPullrequest
import RaptorRex
import RaptorTheme
import RaptorWorktree

/// The shared {kind, session_id, window_id?, host?} envelope of the tab/session
/// mutations. The empty host is the local server.
struct SessionActionParams {
    var kind: String
    var sessionID: String
    var windowID: String
    var label: String
    var host: String
}

extension Handler {
    func targets() -> [String] {
        let ctx = ctxSnapshot()
        return cfg.availableTargets(hasBlock: !ctx.block.isEmpty)
    }

    /// callContext: decode each method separately — unrelated parameters must not
    /// change type validation for the selected method.
    func call(_ cancel: CancelToken, _ method: String, _ params: [UInt8]) -> (MethodResult?, Error?) {
        let ctx = ctxSnapshot()
        let cfg = self.cfg
        switch method {
        case "activity.receiptsChanged":
            // Client preference changes do not invalidate native status snapshots.
            // Normal reads apply fresh receipts to their retained report identities.
            cacheMu.lock()
            notify?()
            cacheMu.unlock()
            return (.empty, nil)
        case "theme":
            return (.theme(raw: RaptorTheme.themeJSONData()), nil)
        case "sessions.visit":
            do {
                return (try observeFocus(params), nil)
            } catch {
                return (nil, error)
            }
        case "context":
            // The resident backend is shared across opens; every open sends its
            // origin context here instead of spawning a new process.
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let session: String, block: String, client: String, title: String, host: String
            do {
                session = try Params.string(obj, "session")
                block = try Params.string(obj, "block")
                client = try Params.string(obj, "client")
                title = try Params.string(obj, "title")
                host = try worktreeHost(obj)
            } catch {
                return (nil, error)
            }
            cacheMu.lock()
            self.ctx = Ctx(session: session, block: block, client: client, title: title, host: host)
            presentation += 1
            if revalidating {
                refreshPending = true
                generation += 1
            }
            cacheMu.unlock()
            captureRecency(true)
            return (.empty, nil)
        case "pins.toggle":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let path: String, sessionID: String, host: String
            do {
                path = try Params.string(obj, "path")
                sessionID = try Params.string(obj, "session_id")
                host = try Params.string(obj, "host")
            } catch {
                return (nil, error)
            }
            if !path.isEmpty && !sessionID.isEmpty {
                return (nil, MessageError("provide path or session_id, not both"))
            }
            if path.isEmpty && sessionID.isEmpty {
                return (nil, MessageError("path or session_id is required"))
            }
            if !sessionID.isEmpty && host.isEmpty {
                return (nil, MessageError("host is required for a session pin"))
            }
            let pinned: Bool
            do {
                if sessionID.isEmpty {
                    pinned = try RaptorConfig.togglePin(path)
                } else {
                    try releaseClosedPinSlots(on: host)
                    pinned = try RaptorConfig.toggleSessionPin(sessionID: sessionID, host: host)
                }
            } catch {
                return (nil, error)
            }
            patchLauncherPins()
            return (.pins(pinned: pinned), nil)
        case "agents":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let query: String
            do {
                query = try Params.string(obj, "query")
            } catch {
                return (nil, error)
            }
            let entries: [AgentEntry]
            do {
                entries = try activitySnapshotContext(cancel, true)
            } catch {
                return (nil, error)
            }
            var filtered = entries
            for i in filtered.indices {
                filtered[i].active = filtered[i].sessionID == ctx.session
                    && (ctx.block.isEmpty || filtered[i].blockID == ctx.block)
            }
            var items: [AgentEntry] = []
            for i in Catalog.filterAgents(filtered, query) {
                items.append(filtered[i])
            }
            return (.agents(items: items, target: cfg.enter), nil)
        case "agents.jump":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let sessionID: String, windowID: String, blockID: String
            do {
                sessionID = try Params.string(obj, "session_id")
                windowID = try Params.string(obj, "window_id")
                blockID = try Params.string(obj, "block_id")
            } catch {
                return (nil, error)
            }
            do {
                try Rex.jumpAgent(AgentEntry(sessionID: sessionID, windowID: windowID, blockID: blockID), ctx.client)
                return (.empty, nil)
            } catch {
                return (nil, error)
            }
        case "sessions":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let query: String, hostFilter: String
            do {
                query = try Params.string(obj, "query")
                hostFilter = try Params.string(obj, "host")
            } catch {
                return (nil, error)
            }
            cacheMu.lock()
            let wasLoaded = launcherLoaded
            cacheMu.unlock()
            let (firstRead, ok) = readLauncherCache()
            if !ok {
                if let error = refreshColdContext(cancel, true) {
                    return (nil, error)
                }
            } else if !wasLoaded {
                // Disk rows are immediately usable. Refresh once, not per query.
                revalidateLauncher()
            }
            var cached = firstRead
            if !ok {
                cached = readLauncherCache().0
            }
            var items = cached.items ?? []
            cacheMu.lock()
            let origin = self.ctx.session
            let ranks = self.ranks
            cacheMu.unlock()
            // Session IDs are unique across hosts, so a remote origin matches too.
            for i in items.indices {
                items[i].active = !origin.isEmpty && items[i].sessionID == origin
            }
            let originHost = Catalog.launcherOriginHost(items, origin)
            Catalog.orderLauncherSessionsByRecency(&items, ranks)
            if query.isEmpty {
                // Full IDs were compared above. An empty origin prevents catalog's
                // reference resolver from making native calls for each candidate.
                items = Catalog.pinLauncherOrigin(items, "")
            }
            items = Catalog.filterLauncherItems(items, query, "")
            items = Catalog.originHostFirst(items, originHost, keepLead: query.isEmpty)
            items = Catalog.filterLauncherHost(items, hostFilter)
            if query.isEmpty && hostFilter.isEmpty {
                // Unfiltered: the most recent sessions, then each machine's top
                // folders under its own header. Search and a chosen machine
                // still reach every row.
                items = Catalog.capLauncherRows(items, sessions: Handler.launcherRecentSessions,
                                                foldersPerHost: Handler.launcherFoldersPerHost)
            }
            return (
                .sessions(
                    selectedID: Catalog.preferredLauncherID(items, query), items: items,
                    hosts: cached.hosts, targets: targets(), target: "session"),
                nil
            )
        case "sessions.jump":
            let jumped = runSessionAction(params) { p, entry in
                let host = Rex.apiNormalizeHost(entry.host)
                try apiJumpOnHost(host, entry, ctx.client)
                return .empty
            }
            if let error = jumped.1, String(describing: error).contains("not found") {
                // The row outlived its session. Re-list so the list drops it.
                refreshSessionRows()
            }
            return jumped
        case "sessions.create":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let hostParam: String, dir: String, deferSelect: Bool
            do {
                hostParam = try Params.string(obj, "host")
                dir = try Params.string(obj, "dir")
                deferSelect = try Params.bool(obj, "defer_select")
            } catch {
                return (nil, error)
            }
            if dir.isEmpty {
                return (nil, MessageError("dir is required"))
            }
            let host = Rex.apiNormalizeHost(hostParam)
            let sid: String, existing: Bool
            do {
                let created = try apiCreateSessionOn(host, dir)
                sid = created.id
                existing = created.existing
                reviveDeletedPath(host, dir)
            } catch {
                return (nil, error)
            }
            var fields: [(String, JS)] = [
                ("existing", .bool(existing)),
                ("session_id", .string(sid)),
            ]
            do {
                if !deferSelect {
                    try apiSelectOnHost(host, sid, ctx.client)
                }
            } catch {
                fields.append((
                    "error",
                    .string("created \(sid) on \(Rex.localHostLabelOr(host)), but could not switch to it: \(error)")
                ))
            }
            addLauncherItems(to: &fields)
            return (.creation(fields: fields.sorted { $0.0 < $1.0 }), nil)
        case "sessions.delete.preview", "sessions.delete.check", "sessions.delete.prepare", "sessions.delete":
            return sessionDeletion(method, params)
        case "sessions.close":
            return runSessionAction(params) { p, entry in
                let host = Rex.apiNormalizeHost(entry.host)
                if entry.kind == "session" {
                    let sid = entry.sessionID.hasPrefix("session:") ? entry.sessionID : Catalog.resolveHostTarget(host, "session", entry.sessionID)
                    guard !sid.isEmpty else { throw MessageError("Cannot resolve the session to close") }
                    try validatePickerOrigin(sid, operation: "close")
                    try Rex.closeSession(host, sid)
                    recordDeletedResources(host, sid, "", sessionClosed: true)
                } else {
                    try Rex.closeWindow(host, entry.sessionID, entry.id)
                }
                return .empty
            }
        case "sessions.rename":
            return runSessionAction(params) { p, entry in
                if p.label.isEmpty {
                    throw MessageError("label is required")
                }
                let host = Rex.apiNormalizeHost(entry.host)
                if entry.kind == "session" {
                    try Rex.setSessionLabel(host, entry.sessionID, p.label)
                } else {
                    try Rex.setWindowLabel(host, entry.sessionID, entry.id, p.label)
                }
                return .empty
            }
        case "directories.resolve":
            do {
                var parser = JSONParser(params)
                let obj = try parser.parseTop().value
                let query = try Params.string(obj, "query")
                guard let directory = Catalog.typedPathDirectory(query, []) else {
                    return (nil, MessageError("enter an existing directory path"))
                }
                return (.directories(items: [directory], targets: targets(), target: "session"), nil)
            } catch {
                return (nil, error)
            }
        case "directories":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let query: String, reposOnly: Bool, host: String
            do {
                query = try Params.string(obj, "query")
                reposOnly = try Params.bool(obj, "repos_only")
                host = try Params.string(obj, "host")
            } catch {
                return (nil, error)
            }
            var items = Catalog.directoriesOn(host: host, reposOnly: reposOnly)
            if let agents = try? activitySnapshotContext(cancel, false) {
                Catalog.applyDirectoryActivity(&items, agents)
            }
            var resultItems: [Directory] = []
            for i in Catalog.filterDirectories(items, query) {
                resultItems.append(items[i])
            }
            Catalog.applyPins(&resultItems)
            if let typed = Catalog.typedPathDirectory(query, resultItems) {
                resultItems.append(typed)
            }
            return (.directories(items: resultItems, targets: targets(), target: cfg.enter), nil)
        case "pullrequests.resolve", "pullrequests.prepare", "pullrequests.open":
            return pullRequest(method, params)
        case "worktrees.list", "worktrees.form":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let repoParam: String, query: String, remoteHost: String
            do {
                repoParam = try Params.string(obj, "repo")
                query = try Params.string(obj, "query")
                remoteHost = try worktreeHost(obj)
            } catch {
                return (nil, error)
            }
            if !remoteHost.isEmpty {
                // A remote pane's repository: the form metadata comes from git on that host.
                guard method == "worktrees.form" else { return (nil, MessageError("worktree lists are local only")) }
                do {
                    let (repo, info) = try RemoteWorktree.form(host: remoteHost, dir: repoParam)
                    return (
                        .tree(
                            destinationRoot: "", repo: repo, needsRepo: false, items: [], branches: info.branches,
                            baseBranch: info.baseBranch, suggestedBranch: info.suggestedBranch,
                            targets: targets(), target: cfg.enter,
                            agent: cfg.agent, agentModel: cfg.agentModel, agentReasoning: cfg.agentReasoning,
                            agentChoices: cfg.agentChoices()),
                        nil
                    )
                } catch {
                    return (nil, error)
                }
            }
            let ctxValue = ctx
            let repo: String
            do {
                repo = try Catalog.resolveRepo(ctxValue, repoParam)
            } catch {
                return (nil, error)
            }
            var items: [TreeItem] = []
            var branches: [String] = []
            var destinationRoot = ""
            var baseBranch = ""
            var suggestedBranch = ""
            if !repo.isEmpty {
                let info = method == "worktrees.form"
                    ? Catalog.worktreeForm(repo) : Catalog.listWorktrees(repo, cfg)
                destinationRoot = info.root
                branches.append(contentsOf: info.branches)
                baseBranch = info.baseBranch
                suggestedBranch = info.suggestedBranch
                for i in Catalog.filterWorktrees(info.items, query) {
                    let w = info.items[i]
                    items.append(TreeItem(path: w.path, branch: w.branch, isMain: w.isMain))
                }
            }
            return (
                .tree(
                    destinationRoot: destinationRoot, repo: repo, needsRepo: repo.isEmpty,
                    items: items, branches: branches, baseBranch: baseBranch,
                    suggestedBranch: suggestedBranch, targets: targets(), target: cfg.enter,
                    agent: cfg.agent, agentModel: cfg.agentModel, agentReasoning: cfg.agentReasoning,
                    agentChoices: cfg.agentChoices()),
                nil
            )
        case "worktrees.branches":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let repoParam: String, query: String, remoteHost: String
            do {
                repoParam = try Params.string(obj, "repo")
                query = try Params.string(obj, "query")
                remoteHost = try worktreeHost(obj)
            } catch {
                return (nil, error)
            }
            if !remoteHost.isEmpty {
                do {
                    let branches = try RemoteWorktree.branches(host: remoteHost, dir: repoParam)
                    return (.branches(items: Catalog.filterBranches(branches, query)), nil)
                } catch {
                    return (nil, error)
                }
            }
            let ctxValue = ctx
            let repo: String
            do {
                repo = try Catalog.resolveRepo(ctxValue, repoParam)
            } catch {
                return (nil, error)
            }
            if repo.isEmpty {
                return (nil, MessageError("choose a repository"))
            }
            return (.branches(items: Catalog.filterBranches(WorktreeKit.localBranches(repo: repo), query)), nil)
        case "agents.catalog":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let agent: String
            do {
                agent = try Params.string(obj, "agent")
            } catch {
                return (nil, error)
            }
            var refresh = false
            if let node = obj.field("refresh"), case .bool(let value) = node.value { refresh = value }
            let cwdValue = obj.field("cwd").flatMap { node -> String? in
                if case .string(let value) = node.value { return value }
                return nil
            } ?? ""
            let catalog = AgentCatalogStore.catalogSync(agent: agent, refresh: refresh, cwd: cwdValue)
            return (.agentCatalog(agent: catalog.agent, models: catalog.models, warning: catalog.warning), nil)
        case "config.saveAgent":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let agent: String, model: String, reasoning: String
            do {
                agent = try Params.string(obj, "agent")
                model = obj.field("agent_model").flatMap { node -> String? in
                    if case .string(let value) = node.value { return value }
                    return nil
                } ?? ""
                reasoning = obj.field("agent_reasoning").flatMap { node -> String? in
                    if case .string(let value) = node.value { return value }
                    return nil
                } ?? ""
            } catch {
                return (nil, error)
            }
            do {
                try saveAgentDefaults(agent: agent, model: model, reasoning: reasoning)
            } catch {
                return (nil, error)
            }
            return (.empty, nil)
        case "worktrees.preview", "worktrees.create", "worktrees.remove":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let repoParam: String, branch: String, base: String, pathParam: String, remoteHost: String
            do {
                repoParam = try Params.string(obj, "repo")
                branch = try Params.string(obj, "branch")
                base = try Params.string(obj, "base")
                pathParam = try Params.string(obj, "path")
                remoteHost = try worktreeHost(obj)
            } catch {
                return (nil, error)
            }
            if !remoteHost.isEmpty {
                if repoParam.isEmpty { return (nil, MessageError("choose a repository")) }
                do {
                    switch method {
                    case "worktrees.preview":
                        let preview = try RemoteWorktree.preview(host: remoteHost, dir: repoParam, branch: branch, base: base)
                        return (.preview(path: preview.path, validationError: preview.error), nil)
                    case "worktrees.remove":
                        try RemoteWorktree.remove(host: remoteHost, dir: repoParam, path: pathParam)
                        return (.empty, nil)
                    default:
                        return (.path(try RemoteWorktree.create(host: remoteHost, dir: repoParam, branch: branch, base: base)), nil)
                    }
                } catch {
                    return (nil, error)
                }
            }
            let ctxValue = ctx
            let repo: String
            do {
                repo = try Catalog.resolveRepo(ctxValue, repoParam)
            } catch {
                return (nil, error)
            }
            if repo.isEmpty {
                return (nil, MessageError("choose a repository"))
            }
            if method == "worktrees.remove" {
                if !pathParam.isEmpty {
                    for tree in WorktreeKit.list(repo: repo) {
                        if apiCanonicalPath(tree.path) == apiCanonicalPath(pathParam) {
                            do {
                                try WorktreeKit.remove(repo: repo, tree: tree)
                                return (.empty, nil)
                            } catch {
                                return (nil, error)
                            }
                        }
                    }
                }
                return (nil, MessageError("unknown worktree: \(pathParam)"))
            }
            let path = WorktreeKit.path(repo: repo, branch: branch, cfg: cfg)
            if method == "worktrees.preview" {
                var validationError = ""
                do {
                    try WorktreeKit.validate(repo: repo, branch: branch, base: base, path: path, pathIsCurrent: true)
                } catch {
                    validationError = String(describing: error)
                }
                return (.preview(path: path, validationError: validationError), nil)
            }
            let setup: LocalCreation
            do {
                setup = try Pullrequest.preflightLocal(source: repo)
            } catch {
                return (nil, error)
            }
            var before = Set<String>()
            for tree in WorktreeKit.list(repo: repo) {
                before.insert(apiCanonicalPath(tree.path))
            }
            var createError: Error?
            do {
                try WorktreeKit.createLocal(repo: repo, branch: branch, base: base, path: path)
            } catch {
                createError = error
            }
            // Use the registered resource, including a switch which failed after
            // creation. Never attach creation setup to a pre-existing worktree.
            var resolvedPath = path
            for tree in WorktreeKit.list(repo: repo) {
                if tree.branch == branch && !before.contains(apiCanonicalPath(tree.path)) {
                    if apiCanonicalPath(resolvedPath) != apiCanonicalPath(tree.path) {
                        resolvedPath = tree.path
                    }
                    do {
                        try setup.register(path: tree.path, branch: tree.branch, base: base)
                    } catch {
                        return (
                            .path(resolvedPath),
                            MessageError(
                                "worktree preserved at \(resolvedPath); creation error: \(describe(createError)); "
                                    + "could not register setup: \(error)")
                        )
                    }
                    if let createError {
                        return (
                            .path(resolvedPath),
                            MessageError("worktree preserved at \(resolvedPath): \(describe(createError))")
                        )
                    }
                    reviveDeletedPath("", resolvedPath)
                    return (.path(resolvedPath), nil)
                }
            }
            if let createError {
                return (nil, createError)
            }
            return (nil, MessageError("creation returned without a new registered worktree; inspect \(path)"))
        case "dispatch":
            let obj: JSONValue
            do {
                var parser = JSONParser(params)
                obj = try parser.parseTop().value
            } catch {
                return (nil, error)
            }
            let target: String, path: String
            do {
                target = try Params.string(obj, "target")
                path = try Params.string(obj, "path")
            } catch {
                return (nil, error)
            }
            if path.isEmpty {
                return (nil, MessageError("path is required"))
            }
            func optionalString(_ key: String) -> String {
                if let node = obj.field(key), case .string(let value) = node.value { return value }
                return ""
            }
            let agent = optionalString("agent")
            let launch = agent.isEmpty || agent == "none"
                ? []
                : AgentLaunch.command(
                    agent: agent, provider: optionalString("agent_provider"),
                    model: optionalString("agent_model"), reasoning: optionalString("agent_reasoning")) ?? []
            let ctxValue = ctx
            let remoteHost: String
            do {
                remoteHost = try worktreeHost(obj)
            } catch {
                return (nil, error)
            }
            let result: OpenResult
            let dispatchError: Error?
            do {
                if target != "session", remoteHost != Rex.apiNormalizeHost(ctx.host) {
                    throw MessageError("This target needs a pane on the same host as the directory. Choose Session to open it on another host.")
                }
                let session = optionalString("resume_session")
                if !session.isEmpty {
                    let previous = optionalString("resume_target")
                    guard !remoteHost.isEmpty, previous == target else {
                        throw MessageError("Select the original host and \(RaptorDispatch.targetLabel(previous)) target to reopen the existing destination.")
                    }
                }
                if !remoteHost.isEmpty {
                    let resume = session.isEmpty ? nil : OpenResult(path: path, sessionID: session,
                        windowID: optionalString("resume_window"), blockID: optionalString("resume_block"))
                    result = try RaptorDispatch.dispatchRemote(
                        host: remoteHost, target: target, dir: path, ctx: ctxValue, launch: launch, resume: resume
                    ) { sessionID, windowID in
                        let entry = windowID.isEmpty
                            ? SessionEntry(kind: "session", id: sessionID, sessionID: sessionID, host: remoteHost)
                            : SessionEntry(kind: "window", id: windowID, sessionID: sessionID, host: remoteHost)
                        try self.apiJumpOnHost(remoteHost, entry, ctxValue.client)
                    }
                } else {
                    result = try RaptorDispatch.dispatchResult(target: target, dir: path, ctx: ctxValue, cfg: cfg, launch: launch)
                }
                dispatchError = nil
            } catch let error as DispatchError {
                result = error.result
                dispatchError = error
            } catch {
                result = OpenResult(path: path)
                dispatchError = error
            }
            if let dispatchError, (result.sessionID ?? "").isEmpty {
                return (nil, dispatchError)
            }
            return (openLauncherResult(result, dispatchError), nil)
        default:
            return (nil, MessageError("unknown method \"" + method + "\""))
        }
    }

    /// The remote Rex host a worktree request targets; empty for this Mac.
    func worktreeHost(_ obj: JSONValue) throws -> String {
        Rex.apiNormalizeHost(try Params.string(obj, "host").trimmingCharacters(in: .whitespaces))
    }

    func describe(_ error: Error?) -> String {
        guard let error else { return "<nil>" }
        return String(describing: error)
    }

    /// decodeSessionAction + run, mirroring the Go validation order.
    func runSessionAction(_ params: [UInt8], _ body: (SessionActionParams, SessionEntry) throws -> MethodResult)
        -> (MethodResult?, Error?) {
        let obj: JSONValue
        do {
            var parser = JSONParser(params)
            obj = try parser.parseTop().value
        } catch {
            return (nil, error)
        }
        var p = SessionActionParams(kind: "", sessionID: "", windowID: "", label: "", host: "")
        do {
            p.kind = try Params.string(obj, "kind")
            p.sessionID = try Params.string(obj, "session_id")
            p.windowID = try Params.string(obj, "window_id")
            p.label = try Params.string(obj, "label")
            p.host = try Params.string(obj, "host")
        } catch {
            return (nil, error)
        }
        if p.kind != "session" && p.kind != "window" {
            return (nil, MessageError("kind must be session or window"))
        }
        if p.sessionID.isEmpty {
            return (nil, MessageError("session_id is required"))
        }
        if p.kind == "window" && p.windowID.isEmpty {
            return (nil, MessageError("window_id is required for a window"))
        }
        var entry = SessionEntry(kind: p.kind, id: p.windowID, sessionID: p.sessionID, host: p.host)
        if p.kind == "session" {
            entry.id = p.sessionID
        }
        do {
            return (try body(p, entry), nil)
        } catch {
            return (nil, error)
        }
    }
}
