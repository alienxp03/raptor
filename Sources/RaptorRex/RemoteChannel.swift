import Foundation
import RaptorExecx

/// One long-lived `rex -S HOST do` connection per remote host. A separate
/// `rex -S HOST …` process pays ~200ms of connection setup on every call; a
/// channel pays it once and then answers in about one network round trip.
/// Callers treat any channel error as "use the CLI path instead".
public final class RemoteChannel: @unchecked Sendable {
    /// Reads one JSON request per line and answers one JSON line per request.
    static let script = """
    while true do
      local line = io.read("*l")
      if not line then rex.stop(0) return end
      local decoded, req = pcall(rex.json.decode, line)
      if decoded and type(req) == "table" then
        local called, res, err = pcall(rex.call, req.method, req.params)
        local reply = { id = req.id }
        if called and res ~= nil then reply.ok = true else reply.error = tostring(called and err or res) end
        reply.result = called and res or nil
        io.stdout:write(rex.json.encode(reply), "\\n")
        io.stdout:flush()
      end
    end
    """

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var channels: [String: RemoteChannel] = [:]

    /// The host's channel, created on first use and restarted after it dies.
    public static func shared(_ host: String) -> RemoteChannel {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let channel = channels[host] { return channel }
        let channel = RemoteChannel(host: host)
        channels[host] = channel
        return channel
    }

    /// Connects (or checks) each host's channel in the background, so the next
    /// action on that host does not pay the connection setup.
    public static func warm(_ hosts: [String]) {
        for host in hosts where !host.isEmpty && host != Rex.localHostLabel {
            DispatchQueue.global().async {
                _ = try? shared(host).call("server.status", [:], timeout: 5)
            }
        }
    }

    private let host: String
    private let callLock = NSLock()
    private let stateLock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var pending = Data()
    private var lines: [Data] = []
    private let arrived = DispatchSemaphore(value: 0)
    private var nextID = 0

    init(host: String) {
        self.host = host
    }

    private func start() throws {
        guard let rex = Execx.lookup(name: "rex") else { throw RexError("rex executable not found") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rex)
        process.arguments = ["--autostart=false", "-S", host, "do", "-e", Self.script]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // A dead channel must surface as a write error, not SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self.arrived.signal() // Wake a waiting caller to notice the exit.
                return
            }
            self.stateLock.lock()
            self.pending.append(chunk)
            var complete = 0
            while let newline = self.pending.firstIndex(of: UInt8(ascii: "\n")) {
                self.lines.append(Data(self.pending[self.pending.startIndex..<newline]))
                self.pending.removeSubrange(self.pending.startIndex...newline)
                complete += 1
            }
            self.stateLock.unlock()
            for _ in 0..<complete { self.arrived.signal() }
        }
        try process.run()
        stateLock.lock()
        self.process = process
        self.input = stdin.fileHandleForWriting
        pending = Data()
        lines = []
        stateLock.unlock()
    }

    private func stop() {
        stateLock.lock()
        let process = self.process
        self.process = nil
        self.input = nil
        stateLock.unlock()
        if let process, process.isRunning { process.terminate() }
    }

    /// Calls one server API method over the channel and returns its result
    /// object. Throws on a server error, a dead channel, or the timeout.
    public func call(_ method: String, _ params: [String: Any], timeout: TimeInterval) throws -> Any? {
        callLock.lock()
        defer { callLock.unlock() }
        stateLock.lock()
        let running = process?.isRunning == true
        stateLock.unlock()
        if !running {
            stop()
            try start()
        }
        nextID += 1
        let id = nextID
        let request = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        stateLock.lock()
        let input = self.input
        stateLock.unlock()
        do {
            try input?.write(contentsOf: request + Data("\n".utf8))
        } catch {
            stop()
            throw RexError("\(host) channel closed: \(error)")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            stateLock.lock()
            let line = lines.isEmpty ? nil : lines.removeFirst()
            let alive = process?.isRunning == true
            stateLock.unlock()
            if let line {
                guard let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      (reply["id"] as? NSNumber)?.intValue == id else { continue } // A late reply to an abandoned call.
                if reply["ok"] as? Bool == true { return reply["result"] }
                throw RexError(reply["error"] as? String ?? "\(method) failed on \(host)")
            }
            if !alive {
                stop()
                throw RexError("\(host) channel exited")
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 || arrived.wait(timeout: .now() + remaining) == .timedOut {
                // The connection state is unknown; start clean next time.
                stop()
                throw RexError("\(method) on \(host) timed out")
            }
        }
    }
}

public extension Rex {
    private static let clientCacheLock = NSLock()
    nonisolated(unsafe) private static var appClients: [String: String] = [:]

    /// Selects a session (or window) on a remote host's app client over the
    /// host's channel. The app client is found by its label once and cached.
    /// Returns false when the caller should use the CLI path instead.
    static func selectViaChannel(host: String, clientLabel: String, sessionID: String, windowID: String) -> Bool {
        let label = clientLabel.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, host != localHostLabel, !label.isEmpty, !sessionID.isEmpty else { return false }
        let channel = RemoteChannel.shared(host)
        let key = host + "\u{0}" + label
        clientCacheLock.lock()
        var client = appClients[key] ?? ""
        clientCacheLock.unlock()
        if client.isEmpty {
            guard let listing = try? channel.call("client.list", ["kinds": ["app"]], timeout: 5) as? [String: Any] else { return false }
            let clients = (listing["clients"] as? [[String: Any]] ?? []).map { raw -> HostAppClient in
                let info = raw["info"] as? [String: Any] ?? [:]
                return HostAppClient(clientID: raw["client_id"] as? String ?? "",
                                     infoKind: info["kind"] as? String ?? "",
                                     infoLabel: info["label"] as? String ?? "",
                                     connectionState: raw["connection_state"] as? String ?? "")
            }
            client = uniqueAppClient(clients, label)
            guard !client.isEmpty else { return false }
            clientCacheLock.lock()
            appClients[key] = client
            clientCacheLock.unlock()
        }
        var args: [String: Any] = ["session_id": sessionID]
        if !windowID.isEmpty { args["window_id"] = windowID }
        do {
            _ = try channel.call("client.perform", [
                "client_id": client, "action": "session.select", "args": args, "timeout_ms": 10000,
            ], timeout: 12)
        } catch {
            // The client may have reconnected under a new ID; resolve it again next time.
            clientCacheLock.lock()
            appClients[key] = nil
            clientCacheLock.unlock()
            return false
        }
        var kv = ["session_id=" + sessionID]
        if !windowID.isEmpty { kv.append("window_id=" + windowID) }
        recordSelectedSession(host, "session.select", kv)
        return true
    }
}
