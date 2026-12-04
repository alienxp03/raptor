-- Launch Claude / Codex: a new tab in the origin pane's session and folder,
-- opened with direct server calls on the host that owns the pane.
local actions = {}
local function server(log, pwd, fail)
 return { call = function(method, args)
  log[#log+1] = { method = method, args = args }
  if method == "block.method" then return { pwd = pwd.value } end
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
rex = {
 action = function(a) actions[a.name] = a.run end,
 call = here.call,
 server = function(name) assert(name == "devbox") return server(remote_calls, remote_pwd, remote_fail) end,
 exec = function() error("launch must not run the backend or a nested Rex CLI") end,
}
dofile("init.lua").setup({ bin = "/demo/raptor" })
local claude, codex = actions.raptor_agent_here_claude, actions.raptor_agent_here_codex
assert(claude and codex)

local result = claude({ session_id = "s", block_id = "b" })
assert(result.session_id == "s" and result.window_id == "window:new" and result.path == "/Users/me/repo" and result.server == nil)
local call = local_calls[#local_calls]
assert(call.method == "session.new_window" and call.args.session_id == "s" and call.args.window_label == "Claude")
assert(call.args.layout.block.options.command[1] == "claude" and call.args.layout.block.options.cwd == "/Users/me/repo")
assert(#remote_calls == 0)

local remote = codex({ session_id = "rs", block_id = "rb", server = "devbox" })
assert(remote.server == "devbox" and remote.path == "/home/me/repo x")
call = remote_calls[#remote_calls]
assert(call.args.session_id == "rs" and call.args.window_label == "Codex" and call.args.layout.block.options.command[1] == "codex")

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
print("Launch agent actions: passed (local and remote hosts, no nested CLI, context checks, error reporting)")
