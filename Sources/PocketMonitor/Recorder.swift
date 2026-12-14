import AVFoundation
import Foundation

// Recordings and screenshots written by the app. The page sends a recording a
// second at a time and it is appended here, so a long take never has to fit in
// memory.
final class Recorder {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Pocket Monitor")
    private let lock = NSLock()
    private var open: [String: (url: URL, handle: FileHandle)] = [:]

    func start(ext: String) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd-HHmmss"
        let url = Self.unused(Self.folder.appendingPathComponent("pocket-\(stamp.string(from: Date())).\(ext)"))
        guard fm.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else { return nil }
        let id = UUID().uuidString
        lock.lock(); open[id] = (url, handle); lock.unlock()
        return id
    }

    func append(id: String, data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let rec = open[id] else { return false }
        do { try rec.handle.write(contentsOf: data); return true } catch { return false }
    }

    /// Closes the file and answers with its path, shortened with ~.
    func stop(id: String, done: @escaping (String?) -> Void) {
        lock.lock()
        let rec = open.removeValue(forKey: id)
        lock.unlock()
        guard let rec else { done(nil); return }
        try? rec.handle.close()
        let shown = rec.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        guard rec.url.pathExtension == "mp4" else { done(shown); return }
        // The web view writes MP4 in fragments, which some editors refuse.
        // Rewrite it as an ordinary MP4 without re-encoding; keep the original if that fails.
        let tmp = rec.url.deletingPathExtension().appendingPathExtension("tmp.mp4")
        try? FileManager.default.removeItem(at: tmp)
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: rec.url), presetName: AVAssetExportPresetPassthrough) else { done(shown); return }
        export.outputURL = tmp
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.exportAsynchronously {
            if export.status == .completed, (try? FileManager.default.replaceItemAt(rec.url, withItemAt: tmp)) != nil {
                done(shown)
            } else {
                try? FileManager.default.removeItem(at: tmp)
                done(shown)
            }
        }
    }

    /// Saves a file the page made (a screenshot) to the Downloads folder.
    static func save(name: String, data: Data) -> Bool {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !safe.isEmpty, !safe.hasPrefix("."),
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return false }
        return (try? data.write(to: unused(downloads.appendingPathComponent(safe)))) != nil
    }

    private static func unused(_ url: URL) -> URL {
        var candidate = url, n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n).\(url.pathExtension)")
            n += 1
        }
        return candidate
    }
}
