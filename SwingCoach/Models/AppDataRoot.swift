import Foundation

/// Folders that hold the library, coaching and annotations.
///
/// DEBUG: `-sandbox-data <name>` moves them to
/// Application Support/Sandboxes/<name>/, so a footage-camera run on the phone
/// saves its swings there and leaves the real library alone. Diagnostics and
/// kept recordings stay where they are. `-clear-sandboxes YES` deletes every
/// sandbox at launch.
nonisolated enum AppDataRoot {
    static var documents: URL { folder(.documentDirectory, sandboxName: "Documents") }
    static var support: URL { folder(.applicationSupportDirectory, sandboxName: "Support") }

    private static func folder(_ directory: FileManager.SearchPathDirectory, sandboxName: String) -> URL {
        let files = FileManager.default
        #if DEBUG
        _ = clearSandboxesOnce
        if let name = UserDefaults.standard.string(forKey: "sandbox-data"), !name.isEmpty {
            let url = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sandboxes", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent(sandboxName, isDirectory: true)
            try? files.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        #endif
        return files.urls(for: directory, in: .userDomainMask)[0]
    }

    #if DEBUG
    private static let clearSandboxesOnce: Void = {
        guard UserDefaults.standard.bool(forKey: "clear-sandboxes") else { return }
        let files = FileManager.default
        try? files.removeItem(at: files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sandboxes", isDirectory: true))
    }()
    #endif
}
