import Foundation

// Every .cube file in DaVinci Resolve's LUT folder, grouped by folder. Folders
// you created come first, newest first; the ones Resolve installed follow by name.
enum LutLibrary {
    static let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["POCKET_LUT_DIR"]
        ?? "/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT").standardizedFileURL

    private struct Group { var folder: String; var mine: Bool; var newest: TimeInterval; var luts: [(name: String, path: String)] }

    static func listing() -> Data {
        let fm = FileManager.default
        let uid = getuid()
        var groups: [String: Group] = [:]

        func walk(_ dir: URL, _ parts: [String]) {
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey]) else { return }
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey])
                let name = entry.lastPathComponent
                if values?.isDirectory == true { walk(entry, parts + [name]); continue }
                guard values?.isRegularFile == true, entry.pathExtension.lowercased() == "cube" else { continue }
                let folder = parts.isEmpty ? "LUT" : parts.joined(separator: " / ")
                if groups[folder] == nil {
                    var mine = false
                    if let top = parts.first,
                       let owner = (try? fm.attributesOfItem(atPath: root.appendingPathComponent(top).path))?[.ownerAccountID] as? NSNumber {
                        mine = owner.uint32Value == uid
                    }
                    groups[folder] = Group(folder: folder, mine: mine, newest: 0, luts: [])
                }
                groups[folder]!.luts.append((entry.deletingPathExtension().lastPathComponent, (parts + [name]).joined(separator: "/")))
                groups[folder]!.newest = max(groups[folder]!.newest, values?.contentModificationDate?.timeIntervalSince1970 ?? 0)
            }
        }
        walk(root, [])

        let byName: (String, String) -> Bool = { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let sorted = groups.values.sorted { a, b in
            if a.mine != b.mine { return a.mine }
            if a.mine, a.newest != b.newest { return a.newest > b.newest }
            return byName(a.folder, b.folder)
        }
        let out: [[String: Any]] = sorted.map { g in
            ["folder": g.folder, "mine": g.mine,
             "luts": g.luts.sorted { byName($0.name, $1.name) }.map { ["name": $0.name, "path": $0.path] }]
        }
        return (try? JSONSerialization.data(withJSONObject: out)) ?? Data("[]".utf8)
    }

    /// One LUT, by its path inside the folder. Anything outside it is refused.
    static func file(_ relative: String) -> Data? {
        let target = root.appendingPathComponent(relative).standardizedFileURL
        guard target.path.hasPrefix(root.path + "/"), target.pathExtension.lowercased() == "cube" else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return try? Data(contentsOf: target)
    }
}
