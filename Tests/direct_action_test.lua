-- Direct mode (`raptor` with dir): a remote pane opens, and selects, on its own
-- host. A local pane opens without the backend selecting the waiting app: the
-- action queues the exact destination, then acknowledges the queue.
local actions, executions, events = {}, {}, {}
local replies = {}      -- stdout by "direct" command kind
local owner = nil       -- describe_block owner; nil errors (remote must not ask)
local queue_error = nil
local queue_reply = nil -- returned by queue; false is an explicit rejection
local function log(entry) events[#events+1] = entry end
rex = {
 action = function(a) actions[a.name] = a.run end,
 session = { describe_block = function(args)
  if owner == nil then error("this case must not resolve a pane owner locally") end
  return { block = { owner = owner } }
 end },
 client = { queue = function(action, args)
  if queue_error then error(queue_error) end
  assert(action == "session.select")
  log("queue|" .. args.session_id .. "|" .. tostring(args.window_id))
  return queue_reply
 end },
 json = { decode = function(text)
  local plan = assert(replies[text], "unexpected decode: " .. tostring(text))
  return plan
 end },
 exec = function(command, opts)
  assert(opts.timeout == 30)
  local line = table.concat(command, "|")
  executions[#executions+1] = line
  log("exec|" .. line)
  local stdout = ""
  for i, arg in ipairs(command) do
   if arg == "--no-select" then stdout = "plan:" .. command[i + 1] end
  end
  return { ok = true, stdout = stdout, stderr = "" }
 end,
}
dofile("init.lua").setup({ bin = "/demo/raptor" })
local raptor = assert(actions.raptor)

-- Remote: the host travels with the pane's IDs, for every target. No local
-- owner lookup, no local queue.
queue_error = "remote must not queue a local select"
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
queue_error = nil

-- Local session: open without selecting, queue the session, then acknowledge
-- so history and zoxide are recorded only after the queue.
replies["plan:session"] = { target = "session", path = "/Users/me/app", session_id = "S1",
                            select = true, finalize = true, release = false }
events = {}
result = raptor({ session_id = "s", block_id = "b", client_id = "c" }, { dir = "/Users/me/app" })
assert(result.server == nil and result.session_id == "S1")
assert(table.concat(events, "\n") == table.concat({
 "exec|/demo/raptor|-session|s|-block|b|-client|c|direct|--no-select|session|/Users/me/app",
 "queue|S1|nil",
 "exec|/demo/raptor|-session|s|-block|b|-client|c|direct-queued|session|/Users/me/app|S1||",
}, "\n"), table.concat(events, "\n"))

-- Pending tab setup: the exact window is queued BEFORE the release ack, which
-- carries the durable IDs.
replies["plan:tab"] = { target = "tab", path = "/Users/me/tree", session_id = "s", window_id = "W2",
                        block_id = "B2", select = true, finalize = true, release = true }
events = {}
raptor({ session_id = "s", block_id = "b", client_id = "c" }, { target = "tab", dir = "/Users/me/tree" })
assert(table.concat(events, "\n") == table.concat({
 "exec|/demo/raptor|-session|s|-block|b|-client|c|direct|--no-select|tab|/Users/me/tree",
 "queue|s|W2",
 "exec|/demo/raptor|-session|s|-block|b|-client|c|direct-queued|--release|tab|/Users/me/tree|s|W2|B2",
}, "\n"), table.concat(events, "\n"))

-- A failed queue never acknowledges: setup stays pending for a retry.
queue_error = "client gone"
events = {}
local ok, err = pcall(raptor, { session_id = "s", block_id = "b", client_id = "c" }, { target = "tab", dir = "/Users/me/tree" })
assert(not ok and tostring(err):find("client gone", 1, true) and tostring(err):find("setup stays pending", 1, true), tostring(err))
for _, entry in ipairs(events) do assert(not entry:find("direct-queued", 1, true), "acknowledged a failed queue") end
queue_error = nil
-- An explicit false is a rejection too: no acknowledgement, no release.
queue_reply = false
events = {}
ok, err = pcall(raptor, { session_id = "s", block_id = "b", client_id = "c" }, { target = "tab", dir = "/Users/me/tree" })
assert(not ok and tostring(err):find("rejected", 1, true) and tostring(err):find("setup stays pending", 1, true), tostring(err))
for _, entry in ipairs(events) do assert(not entry:find("direct-queued", 1, true), "acknowledged a rejected queue") end
-- true (or no return) is success.
queue_reply = true
events = {}
raptor({ session_id = "s", block_id = "b", client_id = "c" }, { target = "tab", dir = "/Users/me/tree" })
assert(events[3] and events[3]:find("direct-queued|--release|", 1, true), table.concat(events, "\n"))
queue_reply = nil

-- Plain pane: queue its window, nothing to acknowledge.
replies["plan:pane_right"] = { target = "pane_right", path = "/Users/me/app", session_id = "s", window_id = "W3",
                               block_id = "P3", select = true, finalize = false, release = false }
events = {}
raptor({ session_id = "s", block_id = "b", client_id = "c" }, { target = "pane_right", dir = "/Users/me/app" })
assert(#events == 2 and events[2] == "queue|s|W3", table.concat(events, "\n"))

-- Here never switches the app.
replies["plan:here"] = { target = "here", path = "/Users/me/app", select = false, finalize = false, release = false }
events = {}
raptor({ session_id = "s", block_id = "b", client_id = "c" }, { target = "here", dir = "/Users/me/app" })
assert(#events == 1 and events[1]:find("|direct|--no-select|here|", 1, true), table.concat(events, "\n"))

-- A binding without a client resolves the pane owner, then defers to it.
owner = "owner-app"
events = {}
raptor({ session_id = "s", block_id = "b" }, { dir = "/Users/me/app" })
assert(events[1] == "exec|/demo/raptor|-session|s|-block|b|-client|owner-app|direct|--no-select|session|/Users/me/app",
       events[1])
assert(events[2] == "queue|S1|nil")

-- No owner either: tab, panes and here keep the original command (server
-- focus only), no queue.
rex.session.describe_block = function() return nil end
for _, target in ipairs({ "tab", "pane_right", "pane_below", "here" }) do
 events = {}
 raptor({ session_id = "s", block_id = "b" }, { target = target, dir = "/Users/me/app" })
 assert(#events == 1 and events[1] == "exec|/demo/raptor|-session|s|-block|b|direct|" .. target .. "|/Users/me/app", events[1])
end
-- A session needs an app to switch: fail before creating anything.
events = {}
ok, err = pcall(raptor, { session_id = "s", block_id = "b" }, { dir = "/Users/me/app" })
assert(not ok and tostring(err):find("app client", 1, true) and #events == 0, tostring(err))
print("Direct mode: passed (remote host for every target, local queued selection, pending release after queue, no-client fallback)")
