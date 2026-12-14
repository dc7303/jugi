import Foundation

/// A Python script in another process that a test drives one line at a time through its standard input and output.
final class ScriptProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var received = Data()

    init(_ script: String, _ arguments: String...) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script] + arguments
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    func send(_ line: String) {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    /// The next line the script printed, or "" once it has ended.
    func readLine() -> String {
        while !received.contains(UInt8(ascii: "\n")) {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            received.append(chunk)
        }
        let end = received.firstIndex(of: UInt8(ascii: "\n")).map { received.index(after: $0) } ?? received.endIndex
        let line = String(decoding: received[..<end], as: UTF8.self)
        received = Data(received[end...])
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Closes the script's input and waits for it to end.
    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}
