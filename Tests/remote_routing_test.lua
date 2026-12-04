-- Remote-pane routing: the picker gate reads client identity from this Mac,
-- Create Worktree opens the native form with the remote host and folder, and the worktree
-- list runs raptor-worktrees.sh locally or reports "no worktrees" on the host.
local real_open, real_getenv = io.open, os.getenv
local file = assert(real_open("init.lua", "r"))
local source = file:read("*a")
file:close()
local home = "/test/home"
local plugin_dir = "/checkout"
local script = plugin_dir .. "/raptor-worktrees.sh"

local function setup(case)
	case = case or {}
	local actions, execs, calls, server_calls = {}, {}, {}, {}
	os.getenv = function(key) if key == "HOME" then return home end return nil end
	-- The action checks for the bundled script when it runs, not only at setup.
	io.open = function(path)
		if path == script or path == home .. "/.local/bin/raptor" then return { read = function() return "SCRIPT" end, close = function() end } end
		return nil
	end
	local function api(log, platform)
		return {
			call = function(method, args)
				log[#log + 1] = { method = method, args = args }
				if method == "client.list" then
					return { clients = {{ client_id = "C", info = { platform = platform, kind = "app" }, principal = { transport = platform == "macos" and "unix" or "tls" } }} }
				end
				if method == "block.method" and args.method == "pwd" then return { pwd = "file://host" .. (case.pwd or "/repo%20dir") } end
				if method == "session.new_split" then return { block_ids = { "NEW" } } end
				return {}
			end,
		}
	end
	local remote = api(server_calls, "linux")
	rex = {
		action = function(action) actions[action.name] = action.run end,
		call = case.remote_routing and remote.call or api(calls, "macos").call,
		server = function(name) assert(name == "watchdog") return remote end,
		json = { decode = function(text)
			assert(text == "LOCAL", "local client lookup must decode the local server's reply")
			return { clients = {{ client_id = "C", info = { platform = "macos", kind = "app", label = "studio" }, principal = { transport = "unix" } }} }
		end },
		client = { queue = function() end },
		session = { describe_block = function() return nil end },
		exec = function(args, options)
			execs[#execs + 1] = args
			if args[#args] == "client.list" then return { ok = true, stdout = "LOCAL", stderr = "" } end
			return { ok = true, stdout = "", stderr = "" }
		end,
	}
	-- Rex's dofile names the chunk with the bare path; plain Lua adds "@".
	local chunkname = case.bare_source and (plugin_dir .. "/init.lua") or ("@" .. plugin_dir .. "/init.lua")
	local plugin = assert(load(source, chunkname))()
	plugin.setup({})
	os.getenv = real_getenv
	return actions, execs, calls, server_calls
end

local function find(log, method)
	for _, entry in ipairs(log) do if entry.method == method then return entry.args or true end end
end

-- Picker on a remote pane: identity comes from the local socket, then the panel opens.
do
	local actions, execs = setup { remote_routing = true }
	local result = actions.raptor({ session_id = "S", block_id = "B", client_id = "C", server = "watchdog" }, {})
	assert(result.ui == "native", "remote pane picker should open natively")
	assert(execs[1][#execs[1]] == "client.list" and execs[1][4]:find("^unix://"), "client lookup must use the local socket")
	assert(execs[2][#execs[2] - 6] == "panel" and execs[2][#execs[2] - 1] == "--host" and execs[2][#execs[2]] == "watchdog", "panel must open after the local lookup")
	-- The verified client is remembered: a reopen goes straight to the panel.
	assert(actions.raptor({ session_id = "S", block_id = "B", client_id = "C", server = "watchdog" }, {}).ui == "native")
	assert(#execs == 3 and execs[3][#execs[3] - 6] == "panel", "reopen must not repeat the client lookup")
end

-- Picker on a local pane keeps the in-process client lookup.
do
	local actions, execs, calls = setup {}
	actions.raptor({ session_id = "S", block_id = "B", client_id = "C" }, {})
	assert(find(calls, "client.list"), "local pane uses rex.call")
	for _, args in ipairs(execs) do assert(args[#args] ~= "client.list", "no CLI lookup for a local pane") end
end

-- Create Worktree on a remote pane: the native form, told the pane's host and folder.
do
	local actions, execs, _, server_calls = setup {}
	local result = actions.raptor_worktree_new({ session_id = "S", block_id = "B", client_id = "C", server = "watchdog" })
	assert(result.ui == "native", "remote pane opens the native worktree form")
	assert(find(server_calls, "block.method"), "the pane folder is read from the remote server")
	assert(not find(server_calls, "session.new_split"), "no terminal form opens on the remote host")
	local panel = execs[#execs]
	local flags = {}
	for i = 1, #panel - 1 do flags[panel[i]] = panel[i + 1] end
	assert(flags["--mode"] == "wt-create", "panel opens the create form")
	assert(flags["--host"] == "watchdog" and flags["--repo"] == "/repo dir", "panel gets the remote host and decoded folder")
end

-- Create Worktree on a local pane passes no host.
do
	local actions, execs = setup {}
	assert(actions.raptor_worktree_new({ session_id = "S", block_id = "B", client_id = "C" }).ui == "native")
	for _, arg in ipairs(execs[#execs]) do assert(arg ~= "--host", "a local pane has no remote host") end
end

-- Worktree list on a local pane: split below it running the bundled script.
do
	local actions, execs, calls = setup {}
	local result = actions.raptor_worktrees({ session_id = "S", block_id = "B", client_id = "C" })
	assert(result.ui == "local-split")
	local split = find(calls, "session.new_split")
	local cmd = split.layout.block.options.command
	assert(split.anchor_id == "B" and split.direction == "vertical" and split.side == "after", "split below the pane")
	assert(cmd[1] == "/usr/bin/env" and cmd[4] == script and cmd[5] == "/repo dir", "local command runs the script file")
	assert(cmd[6] == "id" and cmd[7] == "C", "local selection uses the exact requesting client")
	assert(#execs == 0)
end

-- Rex names the chunk without "@": the script is still found beside init.lua.
do
	local actions = setup { bare_source = true }
	assert(actions.raptor_worktrees({ session_id = "S", block_id = "B" }).ui == "local-split", "bare chunk name must resolve the helper")
end

-- Worktree list on a remote pane: split on that host with the script inline.
do
	local actions, execs, calls, server_calls = setup {}
	local result = actions.raptor_worktrees({ session_id = "S", block_id = "B", client_id = "C", server = "watchdog" })
	assert(result.ui == "remote-split" and result.server == "watchdog")
	local split = assert(find(server_calls, "session.new_split"), "split must open on the remote server")
	local cmd = split.layout.block.options.command
	assert(split.anchor_id == "B" and split.layout.block.options.cwd == "/repo dir")
	assert(cmd[1] == "bash" and cmd[2] == "-c" and cmd[3] == "SCRIPT" and cmd[5] == "/repo dir", "remote command carries the script inline")
	assert(cmd[6] == "label" and cmd[7] == "studio", "remote selection matches the local requesting app label")
	assert(not find(calls, "session.new_split") and #execs == 1, "only the client lookup runs on this Mac")
end

io.open = real_open
print("Remote routing: passed (local client identity, remote worktree form, worktree list split local/remote)")
