import CoreServices
import Foundation

/// FSEvents reports nothing under a folder that did not exist when the stream was created.
final class FileWatcher {
    fileprivate final class Context: Sendable {
        let names: Set<String>
        let onChange: @MainActor @Sendable () -> Void

        init(names: Set<String>, onChange: @escaping @MainActor @Sendable () -> Void) {
            self.names = names
            self.onChange = onChange
        }
    }

    private let stream: FSEventStreamRef
    private let context: Unmanaged<Context>

    /// `onChange` runs when a file with one of `names` or a folder changes.
    init?(folders: [URL], names: Set<String>, onChange: @escaping @MainActor @Sendable () -> Void) {
        let context = Unmanaged.passRetained(Context(names: names, onChange: onChange))
        var streamContext = FSEventStreamContext(
            version: 0, info: context.toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        guard let stream = FSEventStreamCreate(
            nil, fileEvent, &streamContext, folders.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(flags)
        ) else {
            context.release()
            return nil
        }
        self.stream = stream
        self.context = context
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        context.release()
    }
}

private func fileEvent(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int, _ paths: UnsafeMutableRawPointer,
    _ flags: UnsafePointer<FSEventStreamEventFlags>, _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
    let context = Unmanaged<FileWatcher.Context>.fromOpaque(info).takeUnretainedValue()
    let folderChange = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
    )
    let changed = zip(paths, UnsafeBufferPointer(start: flags, count: count)).contains { path, flag in
        context.names.contains((path as NSString).lastPathComponent) || flag & folderChange != 0
    }
    if changed { MainActor.assumeIsolated { context.onChange() } }
}
