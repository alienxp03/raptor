-- Raptor Rex plugin. The picker and forms render in the bare Mac host. Keep key bindings in the user's
-- init.lua.
--
--   dofile("/path/to/raptor/init.lua").setup{}  -- written by raptor init
--   rex.bind("shift+cmd+o", "raptor")
--   rex.bind("shift+cmd+c", "raptor_pr_open")
--   rex.bind("shift+cmd+n", "raptor_worktree_new")
--   rex.bind("shift+cmd+l", "raptor_worktrees")

local M = {}

-- Capture the loaded module, not the caller of setup. Rex may omit debug;
-- searchpath provides the same location in restricted Lua environments.
local source = debug and debug.getinfo and debug.getinfo(1, "S").source
if source and source:sub(1, 1) == "@" then
	source = source:sub(2)
elseif source and source:sub(1, 1) == "/" then
	-- Rex's dofile reports the bare path, without Lua's "@" prefix.
elseif package and package.searchpath then
	source = package.searchpath("raptor", package.path)
else
	source = nil
end
local module_root = source and source:match("^(/.*)/share/raptor/init%.lua$")
if module_root then
	-- A resolved Cellar path must still track upgrades through stable opt.
	local prefix = module_root:match("^(/.*)/Cellar/raptor/[^/]+$")
	if prefix then module_root = prefix .. "/opt/raptor" end
end

-- Helper scripts ship beside this file (raptor-worktrees.sh).
local module_dir = source and source:match("^(/.*)/[^/]+$")

local function exists(path)
	local file = io.open(path, "rb")
	if not file then return false end
	file:close()
	return true
end

function M.setup(options)
	options = options or {}
	-- Packaged plugins stay paired with their package. A standalone plugin
	-- prefers the local installer location over an unrelated Homebrew copy.
	local standalone_bin = os.getenv("HOME") .. "/.local/bin/raptor"
	local local_bin = not module_root and exists(standalone_bin) and standalone_bin
	local brew_bin
	local roots = module_root and { module_root } or {}
	if not module_root then
		for _, prefix in ipairs({ os.getenv("HOMEBREW_PREFIX") or "", "/opt/homebrew", "/usr/local" }) do
			if prefix ~= "" then roots[#roots + 1] = prefix .. "/opt/raptor" end
		end
	end
	for _, root in ipairs(roots) do
		local bin = root .. "/bin/raptor"
		if module_root or exists(bin) then
			brew_bin = bin
			break
		end
	end
	local cfg = {
		bounds = { x = 0.28, y = 0.14, w = 0.44, h = 0.40 },
		bin = local_bin or brew_bin or standalone_bin,
		open_animation = true,
		-- Rex CLI used to reach this Mac's server while a remote session is focused.
		rex_cli = os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
		worktrees_script = module_dir and (module_dir .. "/raptor-worktrees.sh")
			or (os.getenv("HOME") .. "/.config/rex/raptor/raptor-worktrees.sh"),
		-- Legacy options from the app era: accepted so existing configs keep
		-- loading, and ignored — the bare host positions its own panel.
		mobile_bounds = { x = 0.08, y = 0.15, w = 0.84, h = 0.60 },
	}
	for key, value in pairs(options) do
		if cfg[key] == nil then
			error("raptor: unknown option " .. tostring(key), 0)
		end
		cfg[key] = value
	end
	local panel_bin = cfg.bin

	-- Actions run on this Mac's server, but rex.call follows ctx.server when a
	-- remote session is focused. These helpers keep both sides explicit.
	local local_socket = "unix://" .. os.getenv("HOME") .. "/Library/Application%20Support/rex/server.sock"

	local function remote_server(ctx)
		local server = ctx and ctx.server
		if type(server) == "string" and server ~= "" then return server end
		return nil
	end

	local function server_api(server)
		if server and type(rex.server) == "function" then
			local ok, api = pcall(rex.server, server)
			if ok and type(api) == "table" and type(api.call) == "function" then return api end
		end
		return rex
	end

	local function try_call(api, method, args)
		local ok, result, err = pcall(api.call, method, args)
		if not ok then return nil, result end
		return result, err
	end

	-- The picker client is the app on this Mac, so with a remote session focused
	-- its identity must come from the local server, not the remote one.
	local function local_client_list()
		local result, err = rex.exec({ cfg.rex_cli, "--autostart=false", "--server", local_socket,
			"--timeout", "5s", "api", "call", "client.list" }, { timeout = 6 })
		if result == nil then
			error("raptor: local Rex client lookup could not start: " .. tostring(err), 0)
		end
		if not result.ok then
			error("raptor: local Rex client lookup failed: " .. (result.stderr or ""):gsub("%s+$", ""):sub(1, 500), 0)
		end
		local ok, clients = pcall(rex.json.decode, result.stdout)
		if not ok or type(clients) ~= "table" or type(clients.clients) ~= "table" then
			error("raptor: invalid local Rex client listing", 0)
		end
		return clients
	end

	local function client_platform(ctx)
		if ctx.client_id == nil then
			return nil
		end
		local clients = remote_server(ctx) and local_client_list() or rex.call("client.list")
		for _, client in ipairs(clients and clients.clients or {}) do
			if client.client_id == ctx.client_id and client.info ~= nil then
				-- A CLI runs on the server even when invoked from an iPhone.
				-- Its platform/transport do not identify the viewing app.
				return client.info.platform,
					client.info.kind == "app" and client.principal ~= nil and client.principal.transport == "unix"
			end
		end
		return nil
	end

	local function basename(p)
		return (p:gsub("(.*/)(.-)$", "%2"))
	end

	local function base_cmd(ctx)
		local args = { cfg.bin }
		local flags = {
			{ "-session", ctx.session_id },
			{ "-block", ctx.block_id },
			{ "-client", ctx.client_id },
		}
		for _, f in ipairs(flags) do
			if f[2] ~= nil and f[2] ~= "" then
				table.insert(args, f[1])
				table.insert(args, f[2])
			end
		end
		return args
	end

	local function resolve_context(ctx)
		-- Function key bindings can omit client_id. The origin terminal's
		-- owner is the client controlling its input/size, not a random viewer.
		if ctx.client_id == nil and ctx.block_id then
			local origin = rex.session.describe_block({ block_id = ctx.block_id })
			if origin and origin.block and origin.block.owner then
				local resolved = {}
				for key, value in pairs(ctx) do resolved[key] = value end
				resolved.client_id = origin.block.owner
				resolved.owner_client = true
				ctx = resolved
			end
		end
		return ctx
	end

	-- A client ID names one connection, so a verified local Mac app stays one.
	-- Caching it skips the lookup on every open; with a remote session focused
	-- that lookup spawns the Rex CLI against the local socket.
	local local_mac_clients = {}

	local function show_picker(ctx, mode, extra)
		ctx = resolve_context(ctx)
		-- The native picker renders in the bare host process, which only a
		-- client viewing this Mac can show. CLI clients may serve remote
		-- viewers, so their platform/transport alone is not proof.
		if not (ctx.client_id and local_mac_clients[ctx.client_id]) then
			local platform, local_client = client_platform(ctx)
			if platform ~= "macos" or not local_client then
				error("raptor: requires the native picker on this Mac", 0)
			end
			local_mac_clients[ctx.client_id] = true
		end
		-- The resident panel host answers over a local socket. When the host
		-- is missing, the panel client spawns it detached under this process
		-- chain, so its fd scan inherits Rex's file-access grants. No app,
		-- no Launch Services, no TCC prompts.
		local panel_args = { panel_bin or cfg.bin }
		for _, pair in ipairs({
			{ "-session", ctx.session_id },
			{ "-block", ctx.block_id },
			{ "-client", ctx.client_id },
		}) do
			if pair[2] ~= nil and pair[2] ~= "" then
				table.insert(panel_args, pair[1])
				table.insert(panel_args, pair[2])
			end
		end
		-- Global context flags must precede the panel subcommand.
		table.insert(panel_args, "panel")
		table.insert(panel_args, "--mode")
		table.insert(panel_args, mode)
		table.insert(panel_args, "--open-animation")
		table.insert(panel_args, tostring(cfg.open_animation))
		for _, flag in ipairs({ "host", "repo" }) do
			local value = extra and extra[flag]
			if flag == "host" and (mode == "dirs" or mode == "sessions") then value = remote_server(ctx) end
			if value ~= nil and value ~= "" then
				table.insert(panel_args, "--" .. flag)
				table.insert(panel_args, value)
			end
		end
		-- A cold host start (first launch after install) can take several seconds.
		local panel_result = panel_bin and rex.exec(panel_args, { timeout = 12 })
		if panel_result ~= nil and panel_result.ok then
			return { ui = "native" }
		end
		if mode == "pr" then
			error("raptor: Opening a pull request requires the native picker", 0)
		end
		local detail = panel_result and (panel_result.stderr or ""):gsub("%s+$", ""):sub(1, 300) or ""
		error("raptor: the native picker could not be opened"
			.. (detail ~= "" and (" (" .. detail .. ")") or "")
			.. "; run " .. (panel_bin or cfg.bin) .. " serve and try again", 0)
	end

	-- Folder of the origin pane: its reported pwd, else its foreground process cwd.
	local function decode_dir(value)
		if type(value) ~= "string" or value == "" then return "" end
		if value:sub(1, 7) == "file://" then
			value = value:sub(8):match("^[^/]*(/.*)$") or ""
			value = value:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
		end
		return value:sub(1, 1) == "/" and value or ""
	end

	local function origin_dir(api, ctx)
		local pwd = try_call(api, "block.method", { session_id = ctx.session_id, block_id = ctx.block_id, method = "pwd" })
		local dir = decode_dir(pwd and pwd.pwd)
		if dir ~= "" then return dir end
		local process = try_call(api, "block.method", { session_id = ctx.session_id, block_id = ctx.block_id, method = "process" })
		return decode_dir(process and process.foreground and process.foreground.cwd)
	end

	-- Opens a terminal split below the origin pane on the server that owns it.
	local function open_split(api, ctx, label, ratio, options)
		local split = {
			session_id = ctx.session_id,
			direction = "vertical",
			side = "after",
			ratio = ratio,
			focus = true,
			layout = { block = { flavor = "com.superlogical.terminal.shell", label = label, options = options } },
		}
		if ctx.block_id then split.anchor_id = ctx.block_id end
		return try_call(api, "session.new_split", split)
	end

	-- Worktree list for the origin pane's repository (raptor-worktrees.sh). It
	-- opens in a split below the pane, on the machine that owns the pane. A remote
	-- host gets the script inline, so nothing has to be installed there.
	local function read_file(path)
		local f = path and io.open(path, "rb")
		if not f then return nil end
		local text = f:read("*a")
		f:close()
		return text
	end

	local function worktree_client(ctx, server)
		if not ctx.client_id then return "unavailable", "" end
		if not server then return "id", ctx.client_id end
		-- IDs differ between servers. Match the requesting app only when its
		-- label is unique on both servers.
		local ok, listing = pcall(local_client_list)
		if not ok then return "unavailable", "" end
		local label
		for _, client in ipairs(listing.clients) do
			if client.client_id == ctx.client_id and client.info and client.info.kind == "app"
				and client.connection_state ~= "lost" then label = client.info.label end
		end
		if not label or label == "" then return "unavailable", "" end
		local matches = 0
		for _, client in ipairs(listing.clients) do
			if client.info and client.info.kind == "app" and client.info.label == label then matches = matches + 1 end
		end
		if matches == 1 then return "label", label end
		return "unavailable", ""
	end

	local function show_worktrees(ctx)
		local script = read_file(cfg.worktrees_script)
		if not script then
			error("raptor: raptor-worktrees.sh is missing beside init.lua", 0)
		end
		local server = remote_server(ctx)
		local api = server_api(server)
		local dir = origin_dir(api, ctx)
		local kind, client = worktree_client(ctx, server)
		local command
		if server then
			command = { "bash", "-c", script, "raptor-worktrees", dir, kind, client }
		else
			local shell = exists("/opt/homebrew/bin/bash") and "/opt/homebrew/bin/bash" or "/bin/bash"
			command = { "/usr/bin/env", "RAPTOR_REX_CLI=" .. cfg.rex_cli, shell, cfg.worktrees_script, dir, kind, client }
		end
		local options = { command = command }
		if dir ~= "" then options.cwd = dir end
		local result, err = open_split(api, ctx, "worktrees", 0.45, options)
		if result == nil then
			error("raptor: could not open the worktree list" .. (server and (" on " .. server) or "") .. ": " .. tostring(err), 0)
		end
		return { ui = server and "remote-split" or "local-split", server = server, block_ids = result.block_ids }
	end

	rex.action({
		name = "raptor",
		title = "Raptor: Full Picker",
		description = "Open the Mac picker: resume a session or find a project directory; open as session, tab, pane, or cd here.",
		category = "Navigate",
		keywords = "sessions resume recent zoxide sesh fzf picker project directory",
		args = { target = "string?", dir = "string?" },
		run = function(ctx, args)
			if ctx.session_id == nil then
				error("raptor: no session context; run from a key or inside a session", 0)
			end

			-- direct mode: open a known directory without the picker
			if args.dir then
				local target = args.target or "session"
				local server = remote_server(ctx)
				local function run(cmd)
					local r, err = rex.exec(cmd, { timeout = 30 })
					if r == nil then
						error(err, 0)
					end
					if not r.ok then
						error("raptor: " .. r.stdout .. r.stderr, 0)
					end
					return r
				end
				-- A remote pane's IDs belong to its host: open and select there.
				if server then
					local cmd = base_cmd(ctx)
					for _, arg in ipairs({ "-host", server, "direct", target, args.dir }) do table.insert(cmd, arg) end
					run(cmd)
					return { target = target, dir = args.dir, server = server }
				end
				ctx = resolve_context(ctx)
				local cmd = base_cmd(ctx)
				if ctx.client_id == nil or ctx.client_id == "" then
					-- A new session is only reachable by switching an app; fail
					-- before creating anything.
					if target == "session" then
						error("raptor: cannot identify the app client to open a session", 0)
					end
					-- No app to select: tab and pane focus on the server; here
					-- never switches.
					for _, arg in ipairs({ "direct", target, args.dir }) do table.insert(cmd, arg) end
					run(cmd)
					return { target = target, dir = args.dir }
				end
				-- The app waits on this action, so a select from the backend's
				-- nested CLI stalls until Rex's timeout. Open without selecting,
				-- queue the exact destination here, then acknowledge the queue.
				for _, arg in ipairs({ "direct", "--no-select", target, args.dir }) do table.insert(cmd, arg) end
				local ok, plan = pcall(rex.json.decode, run(cmd).stdout)
				if not ok or type(plan) ~= "table" then
					error("raptor: invalid direct open reply", 0)
				end
				if plan.select then
					local selection = { session_id = plan.session_id }
					if plan.window_id then selection.window_id = plan.window_id end
					local queued, queue_result, queue_err = pcall(rex.client.queue, "session.select", selection)
					-- Raised errors, an explicit false, or a nil-plus-error reply are
					-- rejections; no return value at all is success.
					if not queued or queue_result == false or queue_err ~= nil then
						local reason = not queued and queue_result or queue_err or "the app rejected the selection"
						error("raptor: opened " .. tostring(plan.session_id) .. " but could not switch to it: "
							.. tostring(reason)
							.. (plan.release and "; setup stays pending, retry to reuse it" or ""), 0)
					end
					if plan.finalize then
						local ack = base_cmd(ctx)
						table.insert(ack, "direct-queued")
						if plan.release then table.insert(ack, "--release") end
						for _, arg in ipairs({ target, args.dir, plan.session_id, plan.window_id or "", plan.block_id or "" }) do
							table.insert(ack, arg)
						end
						run(ack)
					end
				end
				return { target = target, dir = args.dir, session_id = plan.session_id, window_id = plan.window_id }
			end

			return show_picker(resolve_context(ctx), "dirs")
		end,
	})

	rex.action({
		name = "raptor_worktree_new",
		title = "Raptor: Create Worktree",
		description = "Open the create-worktree form for the origin pane's repository in the native picker, on this Mac or a remote host.",
		category = "Navigate",
		run = function(ctx)
			if ctx.session_id == nil then
				error("raptor: no session context", 0)
			end
			local server = remote_server(ctx)
			if server then
				-- Git runs on the pane's host; the form itself is this Mac's native picker.
				if ctx.block_id == nil then error("raptor: no remote pane context", 0) end
				local dir = origin_dir(server_api(server), ctx)
				if dir == "" then error("raptor: could not tell which folder the pane is in on " .. server, 0) end
				return show_picker(ctx, "wt-create", { host = server, repo = dir })
			end
			return show_picker(ctx, "wt-create")
		end,
	})

	rex.action({
		name = "raptor_worktrees",
		title = "Raptor: Worktrees",
		description = "List, search, open, or delete the worktrees of the focused pane's repository, on this Mac or a remote host.",
		category = "Navigate",
		keywords = "worktree worktrees git branch remote host search",
		run = function(ctx)
			if ctx.session_id == nil then
				error("raptor: no session context", 0)
			end
			return show_worktrees(ctx)
		end,
	})

	rex.action({
		name = "raptor_pr_open",
		title = "Checkout pull request",
		description = "Open a GitHub pull request in a Worktrunk worktree. Native picker only.",
		category = "Navigate",
		keywords = "github pull request pr worktree",
		run = function(ctx)
			if ctx.session_id == nil then
				error("raptor: no session context", 0)
			end
			return show_picker(ctx, "pr")
		end,
	})

	local instantLaunching = false
	local pendingInstantSession
	rex.action({
		name = "raptor_worktree_agent",
		title = "Raptor: Instant Agent Worktree",
		description = "Switch immediately to a new session, create a worktree from HEAD, and start a fresh agent without a prompt: the saved default, else the first installed of Pi, Claude, or Codex.",
		category = "Navigate",
		keywords = "agent pi claude codex task instant branch worktree session",
		run = function(ctx)
			if ctx.session_id == nil or ctx.block_id == nil then
				error("raptor: instant task needs a session and origin pane", 0)
			end
			if instantLaunching then return { pending = true } end
			local server = remote_server(ctx)
			if server then
				-- Git runs on the pane's host over SSH and the agent session opens
				-- there; the backend runs here. Selecting on that host goes through
				-- its own app client, not the one waiting on this action.
				local dir = origin_dir(server_api(server), ctx)
				if dir == "" then error("raptor: could not tell which folder the pane is in on " .. server, 0) end
				local command = base_cmd(ctx)
				for _, arg in ipairs({ "task", "--host", server, "--dir", dir }) do table.insert(command, arg) end
				instantLaunching = true
				local ok, result, err = pcall(rex.exec, command, { timeout = 150 })
				instantLaunching = false
				if not ok then error(result, 0) end
				if result == nil then error(err, 0) end
				if not result.ok then error("raptor: " .. result.stdout .. result.stderr, 0) end
				return rex.json.decode(result.stdout)
			end
			ctx = resolve_context(ctx)
			if ctx.client_id == nil then error("raptor: cannot identify the app client", 0) end
			if pendingInstantSession then
				local listing, err = rex.call("session.list", {})
				if not listing then error("raptor: " .. tostring(err), 0) end
				for _, session in ipairs(listing.sessions or {}) do
					if session.session_id == pendingInstantSession and session.label == "Starting agent…" then
						rex.client.queue("session.select", { session_id = pendingInstantSession })
						return { session_id = pendingInstantSession, pending = true }
					end
				end
				pendingInstantSession = nil
			end
			local command = base_cmd(ctx)
			table.insert(command, "task")
			-- The app waits on this action, so a select from the backend's nested
			-- CLI stalls until Rex's timeout; queue it here instead.
			table.insert(command, "--no-select")
			instantLaunching = true
			local ok, result, err = pcall(rex.exec, command, { timeout = 30 })
			instantLaunching = false
			if not ok then error(result, 0) end
			if result == nil then error(err, 0) end
			if not result.ok then error("raptor: " .. result.stdout .. result.stderr, 0) end
			local launched = rex.json.decode(result.stdout)
			pendingInstantSession = launched.session_id
			if launched.session_id then
				rex.client.queue("session.select", { session_id = launched.session_id })
			end
			return launched
		end,
	})

	-- The app's client on a remote host (each server has its own client for the
	-- app): the origin pane's owner when that is a connected app, else the only
	-- connected app on the host. Panes the CLI created (sessions the backend
	-- opened over SSH) have no owner. Nil when neither identifies one app.
	local function remote_app_client(api, ctx)
		local described = try_call(api, "session.describe_block", { session_id = ctx.session_id, block_id = ctx.block_id })
		local owner = described and described.block and described.block.owner
		local listing = try_call(api, "client.list", { kinds = { "app" } })
		local apps = {}
		for _, client in ipairs(listing and listing.clients or {}) do
			if type(client.client_id) == "string" and client.client_id:sub(1, 7) == "client:"
				and client.info and client.info.kind == "app" and client.connection_state ~= "lost" then
				if client.client_id == owner then return owner end
				apps[#apps + 1] = client.client_id
			end
		end
		if #apps == 1 then return apps[1] end
		return nil
	end

	-- The queued select can reach the app before the app has seen the new
	-- window, and the app silently ignores a select for a window it doesn't
	-- know, so the view sometimes stays put. A detached process repeats the
	-- select after the action returns: by then the app knows the window and is
	-- no longer waiting on this action, so it cannot deadlock. A repeat select
	-- of the shown tab changes nothing.
	local function reselect_later(client_id, selection)
		if type(client_id) ~= "string" or client_id == "" then return end
		local select = "\"$0\" --autostart=false --server \"$1\" --timeout 5s -C \"$2\" do session.select"
			.. " session_id=\"$3\" window_id=\"$4\""
		pcall(rex.exec, { "/bin/sh", "-c",
			"(for d in 0.2 0.8; do sleep \"$d\"; " .. select .. "; done) </dev/null >/dev/null 2>&1 &",
			cfg.rex_cli, local_socket, client_id, selection.session_id, selection.window_id }, { timeout = 5 })
	end

	-- Switch the requesting app to a window just opened in the origin session.
	-- Locally the app is waiting on this action, so the select is queued on it
	-- (a nested select would deadlock), then repeated once the action is done.
	-- Remotely the app's client on that host performs it. Returns nil, or why
	-- the switch failed.
	local function select_new_window(api, server, ctx, window_id)
		local selection = { session_id = ctx.session_id, window_id = window_id }
		if not server then
			if not (rex.client and rex.client.queue) then return "this Rex cannot queue a selection" end
			local queued, result, err = pcall(rex.client.queue, "session.select", selection)
			if not queued or result == false or err ~= nil then
				return tostring(not queued and result or err or "the app rejected the selection")
			end
			local resolved, owner = pcall(resolve_context, ctx)
			reselect_later(resolved and owner.client_id or ctx.client_id, selection)
			return nil
		end
		local client = remote_app_client(api, ctx)
		if client == nil then return "could not identify the Rex app on " .. server end
		local _, err = try_call(api, "client.perform", {
			client_id = client, action = "session.select", args = selection, timeout_ms = 10000,
		})
		if err ~= nil then return tostring(err) end
		return nil
	end

	-- Codex queries the terminal's default colors during startup. Supply them
	-- when creating the remote pane, before the viewing app selects it.
	local function remote_codex_theme(ctx)
		local command = base_cmd(ctx)
		command[#command + 1] = "api"
		local result = rex.exec(command, { stdin = '{"id":1,"method":"theme","params":{}}\n', timeout = 3 })
		if not result or not result.ok then return nil end
		local ok, reply = pcall(rex.json.decode, result.stdout)
		local theme = ok and type(reply) == "table" and reply.result and reply.result.theme
		if type(theme) == "table" and theme.foreground and theme.background then
			return { foreground = theme.foreground, background = theme.background }
		end
	end

	for _, agent in ipairs({ { "claude", "Claude" }, { "codex", "Codex" } }) do
		local name, title = agent[1], agent[2]
		rex.action({
			name = "raptor_agent_here_" .. name,
			title = "Raptor: Launch " .. title,
			description = "Open a new tab in this session, in the current pane's directory, running " .. title .. ".",
			category = "Navigate",
			keywords = "agent " .. name .. " here tab current directory worktree",
			run = function(ctx)
				if ctx.session_id == nil or ctx.block_id == nil then
					error("raptor: agent here needs a session and origin pane", 0)
				end
				-- Create the tab on the host that owns the origin pane.
				local server = remote_server(ctx)
				local where = server and (" on " .. server) or ""
				local api = server_api(server)
				local dir = origin_dir(api, ctx)
				if dir == "" then error("raptor: could not tell which folder the pane is in" .. where, 0) end
				local options = { command = { name }, cwd = dir }
				if server and name == "codex" then options.theme = remote_codex_theme(ctx) end
				local opened, err = try_call(api, "session.new_window", {
					session_id = ctx.session_id,
					-- No window or pane label: like a regular tab, the agent's
					-- terminal title names it (a fixed label would override that).
					layout = { block = { flavor = "com.superlogical.terminal.shell",
						options = options } },
				})
				if opened == nil then error("raptor: could not open " .. title .. where .. ": " .. tostring(err), 0) end
				local failed = select_new_window(api, server, ctx, opened.window_id)
				if failed then
					error("raptor: opened " .. title .. where .. " but could not switch to it: " .. failed, 0)
				end
				return { server = server, session_id = ctx.session_id, window_id = opened.window_id, path = dir }
			end,
		})
	end

	-- Cache only resolved identities, never liveness. Fingerprint just the pin
	-- section so recency writes to the shared state file don't flush this cache.
	local pin_source, pin_cache = nil, {}
	local function read_pin_source()
		local path = os.getenv("HOME") .. "/Library/Application Support/raptor/state.json"
		local file = io.open(path, "rb")
		if not file then return nil end
		local contents = file:read("*a")
		file:close()
		local ok, state = pcall(rex.json.decode, contents)
		if not ok or type(state) ~= "table" or type(state.session_pins) ~= "table" then return nil end
		local pins = {}
		for _, pin in ipairs(state.session_pins) do
			if type(pin) == "table" then
				local host, id = tostring(pin.host or ""), tostring(pin.sessionID or "")
				pins[#pins + 1] = #host .. ":" .. host .. #id .. ":" .. id .. ":" .. tostring(pin.slot or 0)
			end
		end
		return table.concat(pins, "\n")
	end

	-- Register actions only; user config owns the Rex-wide shortcuts.
	for index = 1, 9 do
		local slot = index
		rex.action({
			name = "raptor_pin_" .. slot,
			title = "Raptor: Pinned Session " .. slot,
			description = "Jump directly to pinned session slot " .. slot .. ".",
			category = "Navigate",
			run = function(ctx)
				ctx = resolve_context(ctx)
				if ctx.client_id == nil or ctx.client_id == "" or ctx.session_id == nil or ctx.session_id == "" then
					error("raptor: no client or session context", 0)
				end
				local source = read_pin_source()
				if source ~= pin_source then
					pin_source, pin_cache = source, {}
				end
				local cached = source and pin_cache[slot]
				if cached then
					-- Direct server call: no Swift startup or nested Rex CLI.
					local listing, err = rex.call("session.list", {})
					if not listing then error("raptor: " .. tostring(err), 0) end
					for _, session in ipairs(listing.sessions or {}) do
						if session.session_id == cached.sessionID then
							rex.client.queue("session.select", { session_id = cached.sessionID })
							return { selected = cached.sessionID }
						end
					end
					error("raptor: pinned session " .. slot .. " is closed or missing on local host (" .. cached.sessionID .. ")", 0)
				end
				local command = base_cmd(ctx)
				table.insert(command, "pinned-session")
				table.insert(command, tostring(slot))
				table.insert(command, "--resolve")
				local result, err = rex.exec(command, { timeout = 30 })
				if result == nil then error("raptor: " .. tostring(err), 0) end
				if not result.ok then error("raptor: " .. (result.stdout or "") .. (result.stderr or ""), 0) end
				local pin = rex.json.decode(result.stdout)
				if pin.host == "" then
					if source and read_pin_source() == source then pin_cache[slot] = pin end
					-- The app is waiting for this action. Calling it through a
					-- nested CLI here deadlocks; return its selection as a queue.
					rex.client.queue("session.select", { session_id = pin.sessionID })
					return { selected = pin.sessionID }
				end
				-- Remote selection retains the host-specific client/focus routing.
				table.remove(command)
				result, err = rex.exec(command, { timeout = 30 })
				if result == nil then error("raptor: " .. tostring(err), 0) end
				if not result.ok then error("raptor: " .. (result.stdout or "") .. (result.stderr or ""), 0) end
				return { selected = result.stdout:match("^%s*(.-)%s*$") }
			end,
		})
	end

	-- Use the Go backend so shortcuts and both pickers share validated history.
	rex.action({
		name = "raptor_session_last",
		title = "Raptor: Last Session",
		description = "Switch to the most recent live session.",
		category = "Navigate",
		keywords = "last session back toggle",
		run = function(ctx)
			ctx = resolve_context(ctx)
			if ctx.client_id == nil or ctx.session_id == nil then
				error("raptor: no client or session context", 0)
			end
			local command = base_cmd(ctx)
			table.insert(command, "last-session")
			local result, err = rex.exec(command, { timeout = 30 })
			if result == nil then error(err, 0) end
			if not result.ok then error("raptor: " .. result.stdout .. result.stderr, 0) end
			return { selected = result.stdout:match("^%s*(.-)%s*$") }
		end,
	})


	return M
end

return M
