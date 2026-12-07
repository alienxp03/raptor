-- Launch Claude / Codex: a new tab in the origin pane's session and folder,
-- opened with direct server calls on the host that owns the pane.
local actions = {}
local remote_owner = { value = "client:app" }
local remote_apps = { value = { { client_id = "client:app", info = { kind = "app" }, connection_state = "connected" },
 { client_id = "client:lost", info = { kind = "app" }, connection_state = "lost" },
 { client_id = "client:cli", info = { kind = "cli" } } } }
local function server(log, pwd, fail)
 return { call = function(method, args)
  log[#log+1] = { method = method, args = args }
  if method == "block.method" then return { pwd = pwd.value } end
  if method == "session.describe_block" then return { block = { owner = remote_owner.value } } end
  if method == "client.list" then return { clients = remote_apps.value } end
  if method == "client.perform" then return {} end
  if method == "session.new_window" then
   if fail.value then error("session_not_found") end
   return { window_id = "window:new", block_ids = { "block:new" } }
  end
 end }
end
local local_calls, remote_calls = {}, {}
local local_pwd, remote_pwd = { value = "/Users/me/repo" }, { value = "file://devbox/home/me/repo%20x" }
local local_fail, remote_fail = { value = false }, { value = false }
local here = server(local_calls, local_pwd, local_fail)
local queued, spawned = {}, {}
rex = {
 client = { queue = function(action, args) queued[#queued+1] = { action = action, args = args } end },
 action = function(a) actions[a.name] = a.run end,
 call = here.call,
 server = function(name) assert(name == "devbox") return server(remote_calls, remote_pwd, remote_fail) end,
 session = { describe_block = function(args) return { block = { owner = "client:mac" } } end },
 -- Only the detached repeat of the local select may run, never the backend.
 exec = function(cmd)
  assert(cmd[1] == "/bin/sh" and cmd[3]:find("session.select", 1, true) and cmd[3]:find("&$"),
   "launch must not run the backend or a nested Rex CLI that blocks")
  spawned[#spawned+1] = cmd
  return { ok = true, stdout = "", stderr = "" }
 end,
}
dofile("init.lua").setup({ bin = "/demo/raptor" })
local claude, codex = actions.raptor_agent_here_claude, actions.raptor_agent_here_codex
assert(claude and codex)

local result = claude({ session_id = "s", block_id = "b" })
assert(result.session_id == "s" and result.window_id == "window:new" and result.path == "/Users/me/repo" and result.server == nil)
local call = local_calls[#local_calls]
assert(call.method == "session.new_window" and call.args.session_id == "s" and call.args.window_label == nil
	and call.args.layout.block.label == nil)
assert(#call.args.layout.block.options.command == 1 and call.args.layout.block.options.command[1] == "claude")
assert(call.args.layout.block.options.cwd == "/Users/me/repo")
assert(#remote_calls == 0)
-- The app waiting on the action switches to the new tab through its queue.
assert(#queued == 1 and queued[1].action == "session.select")
assert(queued[1].args.session_id == "s" and queued[1].args.window_id == "window:new")
-- The queued select can beat the app's view of the new window, so a detached
-- process repeats it for the origin pane's owner once the action has returned.
assert(#spawned == 1)
local repeat_args = { table.unpack(spawned[1], 4) }
assert(repeat_args[1]:find("/rex$") and repeat_args[2]:find("^unix://"))
assert(repeat_args[3] == "client:mac" and repeat_args[4] == "s" and repeat_args[5] == "window:new")
claude({ session_id = "s", block_id = "b", client_id = "client:given" })
assert(#spawned == 2 and spawned[2][6] == "client:given")

local theme_reply = { foreground = "#40374f", background = "#f7f4fb" }
local original_exec = rex.exec
rex.exec = function(command, opts)
 if command[1] ~= "/demo/raptor" then return original_exec(command, opts) end
 assert(command[#command] == "api" and opts.stdin == '{"id":1,"method":"theme","params":{}}\n')
 return { ok = true, stdout = "theme response" }
end
rex.json = { decode = function(s)
 assert(s == "theme response")
 return { result = { theme = theme_reply } }
end }
local remote = codex({ session_id = "rs", block_id = "rb", server = "devbox" })
assert(remote.server == "devbox" and remote.path == "/home/me/repo x")
local opened_call, perform
for _, c in ipairs(remote_calls) do
 if c.method == "session.new_window" then opened_call = c end
 if c.method == "client.perform" then perform = c end
end
assert(opened_call.args.session_id == "rs" and opened_call.args.window_label == nil
	and opened_call.args.layout.block.label == nil)
local cmd = opened_call.args.layout.block.options.command
-- Codex starts exactly as the user's own config sets it up: any -c override
-- would force Codex's embedded mode (no shared background server).
assert(cmd[1] == "codex" and #cmd == 1)
local colors = opened_call.args.layout.block.options.theme
assert(colors.foreground == theme_reply.foreground and colors.background == theme_reply.background)
-- Remotely the app's own client on that host selects the new tab; the local queue is untouched.
assert(perform and perform.args.client_id == "client:app" and perform.args.action == "session.select")
assert(perform.args.args.session_id == "rs" and perform.args.args.window_id == "window:new")
assert(#queued == 2 and #spawned == 2, "remote launches must not use the local queue or repeat")
-- A pane the CLI created has no owner: the host's only connected app switches.
local function last_perform()
 for i = #remote_calls, 1, -1 do if remote_calls[i].method == "client.perform" then return remote_calls[i] end end
end
remote_owner.value = nil
theme_reply = { error = "theme unavailable" }
assert(codex({ session_id = "rs", block_id = "rb", server = "devbox" }).server == "devbox")
for i = #remote_calls, 1, -1 do
 if remote_calls[i].method == "session.new_window" then
  assert(remote_calls[i].args.layout.block.options.theme == nil)
  break
 end
end
assert(last_perform().args.client_id == "client:app")
-- Two connected apps and no owner: ambiguous, so the tab stays open and the error says why.
table.insert(remote_apps.value, { client_id = "client:other", info = { kind = "app" }, connection_state = "connected" })
local ok0, err0 = pcall(codex, { session_id = "rs", block_id = "rb", server = "devbox" })
assert(not ok0 and tostring(err0):find("opened Codex on devbox but could not switch to it", 1, true))
-- The owner still wins when several apps are connected.
remote_owner.value = "client:other"
codex({ session_id = "rs", block_id = "rb", server = "devbox" })
assert(last_perform().args.client_id == "client:other")
table.remove(remote_apps.value)
remote_owner.value = "client:app"

local count = #local_calls
assert(not pcall(claude, {}))
assert(not pcall(claude, { session_id = "s" }))
assert(#local_calls == count, "missing context must not call the server")
local_fail.value = true
local ok, err = pcall(claude, { session_id = "s", block_id = "b" })
assert(not ok and tostring(err):find("could not open Claude: ", 1, true) and tostring(err):find("session_not_found", 1, true))
remote_fail.value = true
ok, err = pcall(claude, { session_id = "rs", block_id = "rb", server = "devbox" })
assert(not ok and tostring(err):find("could not open Claude on devbox", 1, true))
remote_pwd.value = nil
ok, err = pcall(claude, { session_id = "rs", block_id = "rb", server = "devbox" })
assert(not ok and tostring(err):find("which folder the pane is in on devbox", 1, true))
print("Launch agent actions: passed (local and remote hosts, switch to new tab, no nested CLI, context checks, error reporting)")
