-- Instant task uses the shared backend; no picker or app routing involved.
local actions, executions = {}, {}
local failure = false
local pending = false
local queued = {}
local remote_pwd = "file://devbox/home/me/repo"
rex = {
 action = function(a) actions[a.name] = a.run end,
 session = { describe_block = function() return { block = { owner = "iphone" } } end },
 json = { decode = function(value)
  assert(value == "task-result")
  return { session_id = "new-session", branch = "otter" }
 end },
 call = function(method)
  assert(method == "session.list")
  return { sessions = pending and { { session_id = "new-session", label = "Starting agent…" } } or {} }
 end,
 client = { queue = function(action, args)
  assert(action == "session.select")
  queued[#queued+1] = args.session_id
 end },
 server = function(name)
  assert(name == "devbox")
  return { call = function(method, args)
   assert(method == "block.method" and args.block_id == "rb")
   return { pwd = remote_pwd }
  end }
 end,
 exec = function(command, opts)
  assert(opts.timeout == (command[#command - 3] == "--host" and 150 or 30))
  executions[#executions+1] = command
  return { ok = not failure, stdout = failure and "" or "task-result", stderr = failure and "pi missing" or "" }
 end,
}
dofile("init.lua").setup({ bin = "/demo/raptor" })
local run = actions.raptor_worktree_agent
assert(run ~= nil)
local result = run({ session_id = "session", block_id = "origin" })
assert(result.branch == "otter")
assert(queued[#queued] == "new-session", "the action queues the select; the backend must not run a nested one")
local command = executions[#executions]
assert(table.concat(command, "|") == "/demo/raptor|-session|session|-block|origin|-client|iphone|task|--no-select")
run({ session_id = "session", block_id = "origin", client_id = "mac" })
assert(executions[#executions][7] == "mac")
local count = #executions
pending = true
local duplicate = run({ session_id = "session", block_id = "origin", client_id = "mac" })
assert(duplicate.pending and duplicate.session_id == "new-session")
assert(#executions == count and queued[#queued] == "new-session", "repeat press must focus pending session, not create again")
pending = false
assert(not pcall(run, {}))
assert(not pcall(run, { session_id = "session" }))
assert(#executions == count, "missing context must not start creation")
failure = true
local ok,err = pcall(run,{ session_id = "session", block_id = "origin" })
assert(not ok and tostring(err):find("pi missing",1,true))
-- Remote pane: the backend gets the host and the pane's folder there; the
-- action neither resolves a local owner nor queues a local select.
failure = false
local before = #queued
run({ session_id = "rs", block_id = "rb", client_id = "mac", server = "devbox" })
assert(table.concat(executions[#executions], "|") == "/demo/raptor|-session|rs|-block|rb|-client|mac|task|--host|devbox|--dir|/home/me/repo")
assert(#queued == before, "remote selection happens on the remote host, not through the local queue")
run({ session_id = "rs", block_id = "rb", server = "devbox" })
assert(table.concat(executions[#executions], "|") == "/demo/raptor|-session|rs|-block|rb|task|--host|devbox|--dir|/home/me/repo",
 "the backend must receive the remote origin pane to resolve its owner when the binding has no client")
remote_pwd = nil
count = #executions
ok, err = pcall(run, { session_id = "rs", block_id = "rb", server = "devbox" })
assert(not ok and tostring(err):find("which folder the pane is in on devbox", 1, true) and #executions == count)
print("Instant task action: passed (remote host, shared backend, owner fallback, pending-session deduplication, error reporting)")
