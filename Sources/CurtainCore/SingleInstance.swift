import Foundation

/// Purpose: Keep exactly one Curtain running. Two startup routes exist (the login item,
///          `SMAppService.mainApp`, and the crash-relaunch agent, `SMAppService.agent`),
///          and both start a process at login.
/// Inputs: a lock file path and whether this process was started by the crash-relaunch agent.
/// Outputs: `.primary` (carry on launching) or `.yield` (exit now). `shouldStayOut` then lets
///          the agent-started copy honour "Open at login" being off.
/// Constraints: the agent-started copy must always be the survivor, because launchd only
///          relaunches the process it started. So it evicts a holder with SIGTERM (which
///          runs the holder's normal cleanup), while any other copy yields. The lock is an
///          `flock` on a descriptor kept open for the life of the process, so the kernel
///          releases it on any exit, including a crash.
/// SPORT: MASTER-APP
public enum SingleInstance {
    public static let supervisorLabel = "io.acamarata.curtain.supervisor"

    public enum Role: Equatable {
        case primary(evictedPrevious: Bool)
        /// `holderAge` is how long the surviving copy has held the lock.
        case yield(holderAge: TimeInterval)
    }

    /// launchd starts the agent at every login, whatever "Open at login" says (the
    /// `SuccessfulExit` key implies `RunAtLoad`). With the toggle off, that start must exit.
    /// It stays when it replaced a running copy (the user opened the app) or when the last
    /// run did not exit cleanly (this is the crash relaunch).
    public static func shouldStayOut(
        supervised: Bool, evictedPrevious: Bool, opensAtLogin: Bool, lastExitClean: Bool
    ) -> Bool {
        supervised && !evictedPrevious && !opensAtLogin && lastExitClean
    }

    public static func isSupervised(environment: [String: String]) -> Bool {
        environment["XPC_SERVICE_NAME"] == supervisorLabel
    }

    /// `~/Library/Application Support/Curtain/instance.lock`
    public static var defaultLockURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Curtain/instance.lock")
    }

    /// Claim the instance lock. Fails open (`.primary`) if the lock file cannot be
    /// opened: a duplicate icon is better than a Mac with no Curtain at all.
    public static func claim(
        lockURL: URL,
        supervised: Bool,
        timeout: TimeInterval = 8,
        terminate: (pid_t) -> Void = SingleInstance.terminateCurtain
    ) -> Role {
        try? FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_CLOEXEC: a child process must not inherit, and so keep alive, the lock.
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .primary(evictedPrevious: false) }

        let deadline = Date().addingTimeInterval(timeout)
        var signalled: pid_t = 0
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if !supervised {
                let age = holderAge(lockURL)
                close(fd)
                return .yield(holderAge: age)
            }
            if Date() >= deadline {
                Log.error("SingleInstance: previous copy did not exit, continuing alongside it")
                close(fd)
                return .primary(evictedPrevious: true)
            }
            // Re-read each pass: the holder may not have written its PID yet.
            if let text = try? String(contentsOf: lockURL, encoding: .utf8),
                let pid = pid_t(text), pid > 1, pid != signalled
            {
                terminate(pid)
                signalled = pid
            }
            usleep(100_000)
        }

        // Keep `fd` open deliberately. Writing the PID also stamps the mtime `holderAge` reads.
        ftruncate(fd, 0)
        let pid = "\(getpid())"
        _ = pid.withCString { pwrite(fd, $0, strlen($0), 0) }
        return .primary(evictedPrevious: signalled != 0)
    }

    private static func holderAge(_ lockURL: URL) -> TimeInterval {
        let attributes = try? FileManager.default.attributesOfItem(atPath: lockURL.path)
        guard let modified = attributes?[.modificationDate] as? Date else { return 0 }
        return Date().timeIntervalSince(modified)
    }

    /// SIGTERM, but only if the PID still belongs to a Curtain executable.
    public static func terminateCurtain(_ pid: pid_t) {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return }
        guard String(cString: buffer).hasSuffix("/Contents/MacOS/Curtain") else { return }
        kill(pid, SIGTERM)
    }
}
