-- Direct mode (`raptor` with dir): a remote pane opens, and selects, on its own
-- host; a local pane keeps the local CLI path unchanged.
local actions, executions = {}, {}
rex = {
 action = function(a) actions[a.name] = a.run end,
 session = { describe_block = function() error("direct mode must not resolve a pane owner locally") end },
 client = { queue = function() error("direct mode must not queue a local select") end },
 exec = function(command, opts)
  assert(opts.timeout == 30)
  executions[#executions+1] = table.concat(command, "|")
  return { ok = true, stdout = "", stderr = "" }
 end,
}
dofile("init.lua").setup({ bin = "/demo/raptor" })
local raptor = assert(actions.raptor)

-- Remote: the host travels with the pane's IDs, for every target.
local result = raptor({ session_id = "rs", block_id = "rb", client_id = "c", server = "devbox" },
                      { target = "tab", dir = "/remote/app" })
assert(result.server == "devbox" and result.target == "tab")
assert(executions[#executions] == "/demo/raptor|-session|rs|-block|rb|-client|c|-host|devbox|direct|tab|/remote/app",
       executions[#executions])
for _, target in ipairs({ "session", "pane_right", "pane_below", "here" }) do
 raptor({ session_id = "rs", block_id = "rb", client_id = "c", server = "devbox" }, { target = target, dir = "/remote/app" })
 assert(executions[#executions]:find("|-host|devbox|direct|" .. target .. "|/remote/app", 1, true), executions[#executions])
end
-- Without a client the backend resolves the pane's owner on that host.
raptor({ session_id = "rs", block_id = "rb", server = "devbox" }, { dir = "/remote/app" })
assert(executions[#executions] == "/demo/raptor|-session|rs|-block|rb|-host|devbox|direct|session|/remote/app",
       executions[#executions])

-- Local: unchanged, no host flag.
result = raptor({ session_id = "s", block_id = "b", client_id = "c" }, { dir = "/Users/me/app" })
assert(result.server == nil)
assert(executions[#executions] == "/demo/raptor|-session|s|-block|b|-client|c|direct|session|/Users/me/app",
       executions[#executions])
print("Direct mode: passed (remote host for every target, local path unchanged)")
