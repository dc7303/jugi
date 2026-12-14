import Foundation
import JugiCore
import MachO

/// The real clock, time zone, folders, and environment. Only commands read them.
struct Context {
    let store: Store
    let now: Date
    let calendar: Calendar
    let currentDirectory: URL

    static func current() -> Context {
        let files = FileManager.default
        let currentDirectory = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let home = Store.home(
            environment: ProcessInfo.processInfo.environment,
            userHome: files.homeDirectoryForCurrentUser,
            currentDirectory: currentDirectory
        )
        return Context(store: Store(home: home), now: Date(), calendar: calendar, currentDirectory: currentDirectory)
    }

    var userHome: URL { FileManager.default.homeDirectoryForCurrentUser }

    var scheduler: SchedulerControl {
        var control = SchedulerControl(store: store, userHome: userHome, launchctl: SystemLaunchctl(), clock: Date.init) { Thread.sleep(forTimeInterval: $0) }
        control.onWait = { writeToStandardError("\($0)\n") }
        return control
    }

    /// The path this jugi was started with, made absolute against the folder it was started in, with links left as
    /// they are.
    static func executablePath() -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// A problem with the input that is not about how the command line is written, so it prints without usage.
struct CommandError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
