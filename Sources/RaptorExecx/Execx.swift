import Foundation
import RaptorPaths

/// Ported from internal/execx: process runs with stdout/stderr capture,
/// optional timeout, and Go-style exit-code semantics.
public struct ExecResult {
    public var stdout: String
    public var stderr: String
    public var code: Int

    public init(stdout: String = "", stderr: String = "", code: Int = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.code = code
    }

    /// True when the process ran and exited 0.
    public var ok: Bool { code == 0 }
}

/// Thrown for launch failures and timeouts; carries partial output when a
/// timed-out process already produced some.
public struct ExecxError: Error, CustomStringConvertible {
    public var result: ExecResult
    public var message: String
    public var description: String { message }
}

public enum Execx {
    /// Resolves a bare command name against PATH like Go's exec.Command.
    public static func lookup(name: String) -> String? {
        if name.contains("/") { return FileManager.default.fileExists(atPath: name) ? name : nil }
        let path = RaptorPaths.env("PATH") ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in path.split(separator: ":") {
            let candidate = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: String(candidate)) {
                return String(candidate)
            }
        }
        return nil
    }

    /// Runs `name` with `args` in `dir`, capturing output. A positive timeout
    /// kills the process: the thrown error's `.result` keeps partial output
    /// and stderr "timed out".
    @discardableResult
    public static func run(dir: String = "", timeout: TimeInterval = 0, name: String, args: [String] = []) throws -> ExecResult {
        guard let executable = lookup(name: name) else {
            throw ExecxError(result: ExecResult(), message: name + ": no such file or directory")
        }
        do {
            return try capture(executable: executable, name: name, args: args, dir: dir, timeout: timeout)
        } catch let error as ExecxError {
            throw error
        } catch {
            throw ExecxError(result: ExecResult(), message: name + ": " + error.localizedDescription)
        }
    }

    private static func capture(executable: String, name: String, args: [String], dir: String,
                                timeout: TimeInterval) throws -> ExecResult {
        let outputs = [Pipe(), Pipe()]
        defer { withExtendedLifetime(outputs) {} }
        var fds = outputs.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        for stream in fds {
            let flags = fcntl(stream.fd, F_GETFL)
            guard flags >= 0, fcntl(stream.fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        let path = URL(fileURLWithPath: executable).path
        let pid = try spawn(executable: path, argv: [path] + args, dir: dir, group: true,
                            stdinNull: true, outWrite: outputs[0].fileHandleForWriting.fileDescriptor,
                            errWrite: outputs[1].fileHandleForWriting.fileDescriptor)
        var reaped = false
        var status: Int32 = 0
        defer {
            if !reaped {
                _ = kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            }
        }
        for pipe in outputs { try pipe.fileHandleForWriting.close() }

        let deadline = timeout > 0 ? ProcessInfo.processInfo.systemUptime + timeout : .infinity
        var data = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        func readChunk(_ i: Int) throws {
            let size = read(fds[i].fd, &buffer, buffer.count)
            if size > 0 { data[i].append(contentsOf: buffer.prefix(size)) }
            else if size == 0 { fds[i].fd = -1 }
            else if errno != EINTR && errno != EAGAIN {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }

        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                for i in fds.indices where fds[i].fd >= 0 { try readChunk(i) }
                let partial = ExecResult(stdout: String(decoding: data[0], as: UTF8.self), stderr: "timed out", code: Int(SIGKILL))
                throw ExecxError(result: partial, message: name + " timed out")
            }
            let pipesClosed = fds.allSatisfy { $0.fd == -1 }
            // Keep the group leader waitable while descendants hold the pipes.
            // That also reserves its PID until group cleanup is complete.
            if pipesClosed {
                let waited = waitpid(pid, &status, timeout > 0 ? WNOHANG : 0)
                if waited == pid { reaped = true; break }
                if waited < 0 {
                    if errno == EINTR { continue }
                    if errno == ECHILD { reaped = true }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            var milliseconds: Int32 = remaining.isInfinite ? -1 : Int32(min(ceil(remaining * 1000), Double(Int32.max)))
            if pipesClosed { milliseconds = min(5, milliseconds) }
            let ready = poll(&fds, nfds_t(fds.count), milliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            for i in fds.indices where fds[i].revents != 0 { try readChunk(i) }
        }
        let signal = status & 0x7f
        return ExecResult(stdout: String(data: data[0], encoding: .utf8) ?? "",
                          stderr: String(data: data[1], encoding: .utf8) ?? "",
                          code: Int(signal == 0 ? (status >> 8) & 0xff : signal))
    }

    /// Shared spawn wiring for captured commands and interactive worktree hooks.
    package static func spawn(executable: String, argv: [String], dir: String, group: Bool,
                              stdinNull: Bool, outWrite: Int32?, errWrite: Int32?) throws -> pid_t {
        func check(_ rc: Int32) throws {
            if rc != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        if stdinNull { try check(posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)) }
        for (source, destination) in [(outWrite, STDOUT_FILENO), (errWrite, STDERR_FILENO)] {
            if let source {
                try check(posix_spawn_file_actions_adddup2(&actions, source, destination))
                try check(posix_spawn_file_actions_addclose(&actions, source))
            }
        }
        if !dir.isEmpty { try check(posix_spawn_file_actions_addchdir_np(&actions, dir)) }
        var attr: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        var flags: Int16 = 0
        if stdinNull && outWrite != nil && errWrite != nil { flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT) }
        if group {
            try check(posix_spawnattr_setpgroup(&attr, 0))
            flags |= Int16(POSIX_SPAWN_SETPGROUP)
        }
        try check(posix_spawnattr_setflags(&attr, flags))
        var cargs = argv.map { strdup($0) }
        cargs.append(nil)
        defer { for arg in cargs { free(arg) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable, &actions, &attr, &cargs, environ))
        return pid
    }
}
