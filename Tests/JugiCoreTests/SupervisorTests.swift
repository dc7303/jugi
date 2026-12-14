import Foundation
import Testing
@testable import JugiCore

struct SupervisorTests {
    /// An interactive shell that shares a terminal with jugi tries to take it over and is stopped, so a run
    /// typed in a terminal hung. This exit test takes a terminal first, as a terminal app does for a shell.
    @Test func aChildStartsInASessionOfItsOwnWithNoTerminal() async throws {
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard takeTerminal() else { exit(2) }
            let observe = """
                set -- $(/bin/ps -o pid=,pgid=,stat=,tty= -p $$)
                echo "pid=$1 pgid=$2 stat=$3 tty=$4"
                if (exec 3</dev/tty) 2>/dev/null; then echo terminal=yes; else echo terminal=no; fi
                """
            let supervisor = try Supervisor(stopGrace: .milliseconds(300), watchingSignals: false)
            let child = try supervisor.run(ChildCommand(executable: "/bin/sh", arguments: ["-c", observe], environment: ["PATH": "/usr/bin:/bin"], workingFolder: "/", output: .capture), limit: .seconds(30))
            guard child.status == .code(0) else { exit(3) }
            FileHandle.standardOutput.write(child.output)
        }
        let seen = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let fields = Dictionary(seen.split(whereSeparator: \.isWhitespace).compactMap { field -> (String, String)? in
            let parts = field.split(separator: "=", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }, uniquingKeysWith: { first, _ in first })
        // Stopping a run signals the group whose id is the child's pid.
        #expect(fields["pgid"] != nil && fields["pgid"] == fields["pid"], "\(seen)")
        #expect(fields["stat"]?.dropFirst().contains("s") == true, "the child leads its session: \(seen)")
        #expect(fields["tty"] == "??", "\(seen)")
        #expect(fields["terminal"] == "no", "\(seen)")
    }

    /// The pipe of a child that closes its output reports its end on every wait, so this checks that the limit
    /// still stops the child and that jugi does not spin meanwhile.
    @Test func aChildThatClosesItsOutputIsStoppedAtItsLimitWithoutSpinning() throws {
        let supervisor = try Supervisor(stopGrace: .milliseconds(300), watchingSignals: false)
        let (result, took, processorTime) = try measured {
            try supervisor.run(shell("exec 1>&-; exec /bin/sleep 20"), limit: .seconds(1))
        }
        #expect(result.stoppedBy == .timeLimit)
        #expect(took < .seconds(10), "the run waited for the child's 20 seconds")
        #expect(processorTime < .milliseconds(500), "jugi used \(processorTime) of processor time while it waited")
    }

    /// A child that prints without end. It ignores SIGPIPE, so it goes on after jugi stops reading.
    @Test func aChildThatPrintsWithoutEndKeepsItsFirstFourMebibytesAndIsStoppedAtItsLimit() throws {
        let supervisor = try Supervisor(stopGrace: .milliseconds(300), watchingSignals: false)
        let (result, took, processorTime) = try measured {
            try supervisor.run(shell(#"trap '' PIPE; /usr/bin/yes '{"garbage": 1}'; exec /bin/sleep 20"#), limit: .seconds(2))
        }
        #expect(result.output.count == 4 << 20)
        #expect(result.output.starts(with: Data(#"{"garbage": 1}"#.utf8)))
        #expect(result.stoppedBy == .timeLimit)
        #expect(took < .seconds(12), "the run waited for the child's 20 seconds")
        #expect(processorTime < .milliseconds(500), "jugi used \(processorTime) of processor time")
    }

    @Test func whatAChildLeavesInItsProcessGroupEndsWhenTheChildExits() throws {
        let supervisor = try Supervisor(stopGrace: .milliseconds(300), watchingSignals: false)
        let result = try supervisor.run(shell("/bin/sleep 30 & echo $!"), limit: .seconds(30))
        #expect(result.status == .code(0) && result.stoppedBy == nil)
        let left = try #require(Int32(String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(processEnds(left), "the process \(left) that the child left is still running")
    }
}

private func shell(_ script: String) -> ChildCommand {
    ChildCommand(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"], workingFolder: "/", output: .capture)
}

/// The value, the time it took, and the processor time of this thread, which runs the supervisor's loop.
private func measured<T>(_ body: () throws -> T) rethrows -> (T, Duration, Duration) {
    let processorStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    let start = ContinuousClock.now
    let value = try body()
    return (value, ContinuousClock.now - start, .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - processorStart))
}

/// Makes a new pseudo-terminal the controlling terminal of this process. True when /dev/tty then opens.
private func takeTerminal() -> Bool {
    guard setsid() >= 0 else { return false }
    let main = posix_openpt(O_RDWR | O_NOCTTY)
    guard main >= 0, grantpt(main) == 0, unlockpt(main) == 0, let name = ptsname(main) else { return false }
    guard open(name, O_RDWR) >= 0 else { return false }
    return open("/dev/tty", O_RDWR) >= 0
}
