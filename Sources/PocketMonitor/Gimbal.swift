import Foundation

// Gimbal and zoom control. The work is done by a small bundled program
// (native/gimbal.c) that speaks to the camera over USB; it is started on first
// use and answers each command line with one line of JSON.
final class Gimbal {
    private let queue = DispatchQueue(label: "pocket.gimbal")
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var pending = Data()
    static let failed = #"{"ok":false}"#

    func send(_ command: String) -> String {
        queue.sync {
            guard start(), let input, let line = (command + "\n").data(using: .utf8) else { return Self.failed }
            do { try input.write(contentsOf: line) } catch { stop(); return Self.failed }
            return readLine() ?? { stop(); return Self.failed }()
        }
    }

    func shutdown() { queue.sync { stop() } }

    private func start() -> Bool {
        if let process, process.isRunning { return true }
        stop()
        guard let url = Bundle.main.url(forAuxiliaryExecutable: "gimbal") else { return false }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = url
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        process = p
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        pending = Data()
        return true
    }

    private func stop() {
        try? input?.close()
        if let process, process.isRunning { process.terminate() }
        process = nil; input = nil; output = nil
    }

    private func readLine() -> String? {
        guard let output else { return nil }
        while true {
            if let nl = pending.firstIndex(of: 0x0a) {
                let line = String(data: pending[pending.startIndex..<nl], encoding: .utf8)
                pending = Data(pending[pending.index(after: nl)...])
                return line
            }
            let chunk = output.availableData
            if chunk.isEmpty { return nil } // the helper has gone
            pending.append(chunk)
        }
    }
}
