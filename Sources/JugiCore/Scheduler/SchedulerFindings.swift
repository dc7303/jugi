import Foundation

/// A problem that `jugi scheduler status` and `jugi doctor` print, with what fixes it.
public struct Finding: Equatable, Sendable {
    public let problem: String
    public let fix: String

    static let turnOn = "Run jugi scheduler on."
    static let turnOnWithThisJugi = "Run jugi scheduler on with the jugi you use now."
    static let turnOnOrOff = "Run jugi scheduler on, or jugi scheduler off."

    /// Whether running `jugi scheduler on` with the jugi at hand is the fix, as the menu bar app's Repair does.
    public var fixIsTurningOn: Bool {
        [Self.turnOn, Self.turnOnWithThisJugi, Self.turnOnOrOff].contains(fix)
    }
}

/// What a person can do when launchctl did not answer within its time limit.
public func noAnswerFix(_ command: String) -> String {
    "Run jugi \(command) again in a minute. If launchctl still does not answer, restart the Mac, then run it again."
}

/// The problems, then one `Fix:` with each fix once.
public func findingsText(_ findings: [Finding]) -> String {
    var fixes: [String] = []
    for finding in findings where !fixes.contains(finding.fix) { fixes.append(finding.fix) }
    return (findings.map(\.problem) + ["Fix: " + fixes.joined(separator: " ")]).joined(separator: " ")
}

extension SchedulerCheck {
    /// Each problem that the check found, with its fix. `store` is the home that was checked, `userHome` holds the crash
    /// reports, and `command` is the jugi command that asked, which the fix for a launchctl that does not answer names.
    public func findings(store: Store, userHome: URL, now: Date, calendar: Calendar, command: String) -> [Finding] {
        let on = Finding.turnOn
        let onWithThisJugi = Finding.turnOnWithThisJugi
        let diskFull = launchd == .loaded(lastEnd: .exited(Tick.diskFullExitCode))
        // launchd writes nothing to tick.log when it cannot start the tick, and a tick on a full disk cannot write to it.
        // The full disk holds the heartbeat's folder, which a link at scheduler/ may put on another disk than the home's.
        let readLog = launchd == .loaded(lastEnd: .exited(EX_CONFIG)) ? onWithThisJugi
            : diskFull ? "Free space on the disk that holds \(store.schedulerFolder.resolvingSymlinksInPath().path), which is full."
            : "Read \(store.tickLog.path)."
        var findings: [Finding] = []
        switch health {
        case .off:
            if case .loaded = launchd {
                findings.append(Finding(problem: "launchd has \(label) loaded, but its entry file is gone.", fix: Finding.turnOnOrOff))
            } else {
                findings.append(Finding(problem: "The scheduler is off, so no job starts by itself.", fix: on))
            }
        case .ok:
            break
        case .broken(let faults):
            for fault in faults {
                switch fault {
                case .entryUnreadable(let path, let problem):
                    findings.append(Finding(problem: "The entry file \(path) cannot be read: \(sentence(problem))", fix: on))
                case .programMissing(let path):
                    findings.append(Finding(problem: "The entry runs \(path), which is not an executable file.", fix: onWithThisJugi))
                case .heartbeatStale(let last?) where last > now:
                    findings.append(Finding(problem: "The heartbeat holds \(localTime(last, calendar)), which is after now.", fix: "Wait a minute for the next tick."))
                case .heartbeatStale(let last?):
                    findings.append(Finding(problem: "No tick has run since \(localTime(last, calendar)).", fix: readLog))
                case .heartbeatStale(nil):
                    findings.append(Finding(problem: "No tick has written the heartbeat.", fix: readLog))
                case .heartbeatUnwritable(let folder, let problem):
                    // chmod cannot make a folder on a disk mounted read-only writable.
                    let fix = problem == String(cString: strerror(EROFS))
                        ? "Fix that problem with \(folder)." : "Make \(folder) a folder that you can write to, such as with \(shellCommand(["chmod", "u+rwx", folder]))."
                    findings.append(Finding(problem: "No tick can write the heartbeat in \(folder): \(sentence(problem))", fix: fix))
                case .jobsUnreadable(let folder, let problem):
                    findings.append(Finding(problem: "No tick can list the jobs in \(folder): \(sentence(problem))", fix: jobsFolderFix(folder)))
                case .notLoaded:
                    findings.append(Finding(problem: "launchd does not have \(label) loaded.", fix: on))
                }
            }
        }
        switch launchd {
        case .unknown(let problem):
            findings.append(Finding(problem: "jugi cannot ask launchd about \(label): \(sentence(problem))", fix: noAnswerFix(command)))
        case .loaded(.exited(EX_CONFIG)?):
            findings.append(Finding(problem: "launchd could not start the last tick and gave exit code \(EX_CONFIG).", fix: onWithThisJugi))
        case .loaded(.exited(let code)?) where code != 0:
            findings.append(Finding(problem: "The last tick exited with \(code)\(diskFull ? ", because the disk is full" : "").", fix: readLog))
        case .loaded(.signal(let signal, let name)?):
            // A crash leaves a report that says why, and tick.log does not.
            let crashed = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGSYS].contains(signal)
            let reports = userHome.appending(path: "Library/Logs/DiagnosticReports").path
            findings.append(Finding(
                problem: "Signal \(signal) (\(name)) ended the last tick.", fix: crashed ? "Read the newest jugi report in \(reports)." : readLog
            ))
        default:
            break
        }
        return findings
    }
}

extension LaunchdState {
    /// What `jugi scheduler status` says about the entry in launchd.
    public var text: String {
        switch self {
        case .loaded(.exited(EX_CONFIG)?): "loaded, but launchd could not start the last tick (exit code \(EX_CONFIG))"
        case .loaded(.exited(let code)?): "loaded, and the last tick exited with \(code)"
        case .loaded(.signal(let signal, let name)?): "loaded, and signal \(signal) (\(name)) ended the last tick"
        case .loaded(nil): "loaded, and no tick has ended since it was loaded"
        case .notLoaded: "not loaded"
        case .unknown(let problem): "unknown: \(problem)"
        }
    }
}
