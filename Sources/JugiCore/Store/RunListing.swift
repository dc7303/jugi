import Foundation
import os

extension Store {
    /// When the job's runs folder will have gone long enough without a change for a listing of it to be kept. nil when
    /// it already has, when the folder is missing or on a volume on which no listing is kept, and when its last change
    /// is after `now`.
    public func runsFolderSettles(of job: JobID, now: Date) -> Date? {
        RunListing.settles(runsFolder(of: job), now: now)
    }
}

/// The sorted run ids in a job's runs folder. It reads with readdir, because FileManager makes a URL and a bridged
/// string for every entry. On APFS, a process that stays open reuses a listing while the folder's stat is unchanged:
/// adding or removing an entry changes the folder's size there, and every change sets its change time to the
/// nanosecond, which no program can set. HFS+ keeps whole seconds, and FAT32 and exFAT keep no change time apart from
/// the modification time, which `touch -r`, `cp -p`, or a restore writes back, so on them every call reads the folder.
enum RunListing {
    static let settleNanoseconds: Int64 = 200_000_000
    /// Drops the listing of a folder that no call asked for in this long, such as the folder of a removed job.
    static let unusedSeconds: TimeInterval = 600

    static func runIDs(in folder: URL, now: Date = Date()) throws -> [RunID] {
        let path = folder.path
        var info = stat()
        guard stat(path, &info) == 0 else {
            guard errno == ENOENT else { throw Files.failure(path) }
            listings.withLock { $0[path] = nil }
            return []
        }
        let stamp = Stamp(info)
        let kept = listings.withLock { listings -> [RunID]? in
            guard let listing = listings[path], listing.stamp == stamp else { return nil }
            listings[path]?.used = now
            return listing.ids
        }
        if let kept { return kept }

        let ids = sortedByName(try names(in: path).compactMap(RunID.init(_:)))
        let keep = stamp.lastChange < Int64(now.timeIntervalSince1970 * 1e9) - settleNanoseconds && isAPFS(path)
        listings.withLock { listings in
            listings = listings.filter { now.timeIntervalSince($0.value.used) < unusedSeconds }
            listings[path] = keep ? Listing(stamp: stamp, ids: ids, used: now) : nil
        }
        return ids
    }

    static func settles(_ folder: URL, now: Date) -> Date? {
        let path = folder.path
        var info = stat()
        guard stat(path, &info) == 0, isAPFS(path) else { return nil }
        let change = Stamp(info).lastChange
        let age = Int64(now.timeIntervalSince1970 * 1e9) - change
        guard age >= 0, age <= settleNanoseconds else { return nil }
        return Date(timeIntervalSince1970: Double(change + settleNanoseconds) / 1e9)
    }

    private static func sortedByName(_ ids: [RunID]) -> [RunID] {
        var timed = ids.map { id in
            var name = id.rawValue
            let time = name.withUTF8 { bytes in
                (0..<15).reduce(UInt64(0)) { $1 == 8 ? $0 : $0 * 10 + UInt64(bytes[$1] - UInt8(ascii: "0")) }
            }
            return (time: time, id: id)
        }
        timed.sort { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
        return timed.map(\.id)
    }

    private static func names(in path: String) throws -> [String] {
        guard let folder = opendir(path) else {
            if errno == ENOENT { return [] }
            throw Files.failure(path)
        }
        defer { closedir(folder) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else {
                guard errno == 0 else { throw Files.failure(path) }
                return names
            }
            names.append(withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            })
        }
    }

    private static func isAPFS(_ path: String) -> Bool {
        var volume = statfs()
        guard statfs(path, &volume) == 0 else { return false }
        return withUnsafeBytes(of: volume.f_fstypename) { $0.prefix { $0 != 0 }.elementsEqual("apfs".utf8) }
    }
}

private struct Stamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let links: nlink_t
    let size: off_t
    /// Nanoseconds since 1970.
    let modified: Int64
    let changed: Int64

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        links = info.st_nlink
        size = info.st_size
        modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        changed = Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec)
    }

    /// A modification time written back can be older than the change that it hides.
    var lastChange: Int64 { max(modified, changed) }
}

private struct Listing: Sendable {
    let stamp: Stamp
    let ids: [RunID]
    var used: Date
}

private let listings = OSAllocatedUnfairLock(initialState: [String: Listing]())
