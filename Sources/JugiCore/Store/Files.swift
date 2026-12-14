import Foundation

/// File operations with the modes and the write order the store promises: folders 0700, files 0600,
/// and every file written to a temporary name in its folder, then renamed into place.
enum Files {
    static func makeFolders(_ url: URL) throws {
        if mkdir(url.path, 0o700) == 0 || errno == EEXIST || errno == EISDIR { return }
        guard errno == ENOENT else { throw failure(url.path) }
        try makeFolders(url.deletingLastPathComponent())
        guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw failure(url.path) }
    }

    /// Creates the folder `name` in the open folder `parent`, and reports false when something is there already.
    /// `path` names it in errors.
    static func makeFolder(_ name: String, in parent: Int32, path: String) throws -> Bool {
        if mkdirat(parent, name, 0o700) == 0 { return true }
        guard errno == EEXIST else { throw failure(path) }
        return false
    }

    static func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw JugiError.fileSystem(path: url.path, problem: error.localizedDescription)
        }
    }

    static func write(_ data: Data, to url: URL) throws {
        let temporary = temporaryName(for: url)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure(temporary.path) }
        let wroteAll = data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno != EINTR { return false }
                offset += max(count, 0)
            }
            return true
        }
        guard wroteAll, fsync(descriptor) == 0 else {
            let error = failure(temporary.path)
            close(descriptor)
            unlink(temporary.path)
            throw error
        }
        close(descriptor)
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            unlink(temporary.path)
            throw failure(url.path, code)
        }
    }

    /// A name in the same folder that no reader takes for a job, a run, or a file of either.
    static func temporaryName(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(component: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    }

    /// Renames a file or a folder to a name that nothing has yet. Returns false when something is there.
    static func moveIntoPlace(_ url: URL, at destination: URL) throws -> Bool {
        if renamex_np(url.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return true }
        guard errno == EEXIST else { throw failure(destination.path) }
        return false
    }

    /// The names in a folder, or none when the folder does not exist.
    static func names(in folder: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            throw JugiError.fileSystem(path: folder.path, problem: error.localizedDescription)
        }
    }

    static func exists(_ url: URL) -> Bool {
        access(url.path, F_OK) == 0
    }

    /// Deletes a file, or a folder with everything in it. Returns false when a folder gained an entry while
    /// it was being emptied, and leaves that folder in place.
    static func removeTree(_ url: URL) throws -> Bool {
        try removeTree(atPath: url.path, isFolder: nil)
    }

    /// Deletes `url`, which lies below `home`, the way `removeTree(_:)` does, and never deletes anything that it reaches
    /// through a symbolic link below `home`. It opens each folder below `home` without following a link and deletes each
    /// entry by name in its folder, so a link loses only itself. A link in place of a folder on the way to `url` throws
    /// `LinkInTheWay`, and nothing is deleted. `home` itself may be a link, or lie behind one.
    static func removeTree(_ url: URL, below home: URL) throws -> Bool {
        let names = try names(of: url, below: home)
        guard let parent = try openFolder(names.dropLast(), below: home) else { return true }
        defer { close(parent) }
        return try removeEntry(names[names.count - 1], in: parent, path: url.path, isFolder: nil)
    }

    /// Deletes each entry of `folder`, which lies below `home`, whose name `deletes` accepts, the way
    /// `removeTree(_:below:)` does. Before it deletes an entry that `marks` names, it creates the empty file that `marks`
    /// gives for it in `folder`, and keeps one that is there already. Once they are all gone, it creates the empty file
    /// `done` the same way. A link in place of `folder` throws `LinkInTheWay`. A folder in it that gains an entry
    /// meanwhile stays, and then `done` is not created.
    static func removeEntries(of folder: URL, below home: URL, marks: [String: String] = [:], done: String? = nil, where deletes: (String) -> Bool) throws {
        guard let opened = try openFolder(names(of: folder, below: home)[...], below: home) else { return }
        defer { close(opened) }
        var removedAll = true
        for entry in try entries(ofOpen: opened, path: folder.path) where deletes(entry.name) {
            if let mark = marks[entry.name] { try makeEmptyFile(mark, in: opened, path: folder.path + "/" + mark) }
            removedAll = try removeEntry(entry.name, in: opened, path: folder.path + "/" + entry.name, isFolder: entry.isFolder) && removedAll
        }
        if removedAll, let done { try makeEmptyFile(done, in: opened, path: folder.path + "/" + done) }
    }

    /// Creates the empty file `name` in the open folder `parent`, unless something is there already. `path` names it in
    /// errors.
    private static func makeEmptyFile(_ name: String, in parent: Int32, path: String) throws {
        let file = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            guard errno == EEXIST else { throw failure(path) }
            return
        }
        close(file)
    }

    /// Deletes `url`, which lies below `home`, only when it is an empty folder, and returns false when it is not
    /// empty. Like `removeTree(_:below:)`, it reaches nothing through a symbolic link below `home`, and a link at `url`
    /// throws `LinkInTheWay`.
    static func removeEmptyFolder(_ url: URL, below home: URL) throws -> Bool {
        let names = try names(of: url, below: home)
        guard let parent = try openFolder(names.dropLast(), below: home) else { return true }
        defer { close(parent) }
        let name = names[names.count - 1]
        if unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT { return true }
        let code = errno
        if code == ENOTDIR, isLink(name, in: parent) { throw LinkInTheWay(path: url.path) }
        guard code == ENOTEMPTY else { throw failure(url.path, code) }
        return false
    }

    /// Opens the folder `url`, which lies below `home`, without following a symbolic link below `home`, as
    /// `removeTree(_:below:)` does. With `creating`, it first creates `home` and each missing folder below it on the way,
    /// with mode 0700. Returns nil when a folder is missing, and throws `LinkInTheWay` for a link in place of one, so it
    /// creates nothing behind a link. `home` itself may be a link, or lie behind one.
    static func openFolder(_ url: URL, below home: URL, creating: Bool = false) throws -> Int32? {
        let names = url.path == home.path ? [] : try names(of: url, below: home)
        if creating { try makeFolders(home) }
        return try openFolder(names[...], below: home, creating: creating)
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// The folder that the symbolic link at `path` leads to, with every link on the way followed, or nil when `path` is
    /// no link or leads to no folder.
    static func folder(behindLink path: String) -> String? {
        guard isLink(URL(fileURLWithPath: path)), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        var info = stat()
        guard stat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return String(cString: resolved)
    }

    /// The names on the way from `home` down to `url`.
    private static func names(of url: URL, below home: URL) throws -> [String] {
        let prefix = home.path.hasSuffix("/") ? home.path : home.path + "/"
        let names = url.path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard url.path.hasPrefix(prefix), !names.contains(where: { ["", ".", ".."].contains($0) }) else {
            throw JugiError.fileSystem(path: url.path, problem: "It is not below \(home.path).")
        }
        return names
    }

    /// Opens the folder that `names` lead to from `home`, without following a link below `home`, and with `creating`
    /// creates each that is missing first. Returns nil when one of them is missing, and throws `LinkInTheWay` for a link
    /// in place of one: mkdirat leaves a link as it is, and openat does not follow it.
    private static func openFolder(_ names: ArraySlice<String>, below home: URL, creating: Bool = false) throws -> Int32? {
        var folder = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else {
            if errno == ENOENT { return nil }
            throw failure(home.path)
        }
        var path = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        for name in names {
            path += "/" + name
            if creating, mkdirat(folder, name, 0o700) != 0, errno != EEXIST {
                let code = errno
                close(folder)
                throw failure(path, code)
            }
            let next = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            let linked = next < 0 && isLink(name, in: folder)
            close(folder)
            guard next >= 0 else {
                if code == ENOENT { return nil }
                if linked { throw LinkInTheWay(path: path) }
                throw failure(path, code)
            }
            folder = next
        }
        return folder
    }

    /// `isFolder` is nil when the caller does not know what is at `path`.
    private static func removeTree(atPath path: String, isFolder: Bool?) throws -> Bool {
        var isFolder = isFolder
        if isFolder == nil {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT { return true }
                throw failure(path)
            }
            isFolder = info.st_mode & S_IFMT == S_IFDIR
        }
        guard isFolder == true else {
            guard unlink(path) == 0 || errno == ENOENT else { throw failure(path) }
            return true
        }
        for entry in try entries(ofFolder: path) {
            _ = try removeTree(atPath: path + "/" + entry.name, isFolder: entry.isFolder)
        }
        return try removeEmptyFolder(atPath: path)
    }

    private static func removeEmptyFolder(atPath path: String) throws -> Bool {
        if rmdir(path) == 0 || errno == ENOENT { return true }
        guard errno == ENOTEMPTY else { throw failure(path) }
        return false
    }

    /// Deletes the entry `name` of the open folder `parent`, and opens a folder without following a link, so nothing
    /// outside `parent` is deleted. `path` names the entry in errors.
    private static func removeEntry(_ name: String, in parent: Int32, path: String, isFolder: Bool?) throws -> Bool {
        var isFolder = isFolder
        if isFolder == nil {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return true }
                throw failure(path)
            }
            isFolder = info.st_mode & S_IFMT == S_IFDIR
        }
        guard isFolder == true else {
            guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw failure(path) }
            return true
        }
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            let code = errno
            if code == ENOENT { return true }
            // It was replaced by a link since it was listed.
            if isLink(name, in: parent) { return try removeEntry(name, in: parent, path: path, isFolder: false) }
            throw failure(path, code)
        }
        do {
            defer { close(folder) }
            for entry in try entries(ofOpen: folder, path: path) {
                _ = try removeEntry(entry.name, in: folder, path: path + "/" + entry.name, isFolder: entry.isFolder)
            }
        }
        if unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT { return true }
        guard errno == ENOTEMPTY else { throw failure(path) }
        return false
    }

    /// openat with O_DIRECTORY and O_NOFOLLOW fails with ENOTDIR for a link on macOS, as it does for a file.
    static func isLink(_ name: String, in folder: Int32) -> Bool {
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    /// The entries of a folder, read with readdir. FileManager takes about as long to list one run folder as
    /// it takes to delete it. `isFolder` is nil when the file system does not say.
    private static func entries(ofFolder path: String) throws -> [(name: String, isFolder: Bool?)] {
        guard let folder = opendir(path) else {
            if errno == ENOENT { return [] }
            throw failure(path)
        }
        return try entries(of: folder, path: path)
    }

    /// The entries of the open folder `folder`, which stays open.
    private static func entries(ofOpen folder: Int32, path: String) throws -> [(name: String, isFolder: Bool?)] {
        let listed = dup(folder)
        guard listed >= 0, let listing = fdopendir(listed) else {
            let error = failure(path)
            if listed >= 0 { close(listed) }
            throw error
        }
        return try entries(of: listing, path: path)
    }

    /// Reads and closes `folder`.
    private static func entries(of folder: UnsafeMutablePointer<DIR>, path: String) throws -> [(name: String, isFolder: Bool?)] {
        defer { closedir(folder) }
        var entries: [(name: String, isFolder: Bool?)] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else {
                guard errno == 0 else { throw failure(path) }
                return entries
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard name != ".", name != ".." else { continue }
            let kind = Int32(entry.pointee.d_type)
            entries.append((name, kind == DT_UNKNOWN ? nil : kind == DT_DIR))
        }
    }

    static func failure(_ path: String, _ code: Int32 = errno) -> JugiError {
        .fileSystem(path: path, problem: String(cString: strerror(code)))
    }

    /// True for the failure of an operation above because the disk is full.
    static func isDiskFull(_ error: any Error) -> Bool {
        guard case .fileSystem(_, let problem)? = error as? JugiError else { return false }
        return problem == String(cString: strerror(ENOSPC))
    }
}

/// A symbolic link below the home where jugi expected one of its folders or its lock file. jugi created and deleted
/// nothing behind it. A command that knows what the link stopped says so in its own words.
struct LinkInTheWay: Error, Equatable, CustomStringConvertible {
    let path: String

    var description: String {
        "\(path) is a symbolic link where jugi expected one of its folders or its lock file, so jugi created and deleted nothing behind it."
    }
}
