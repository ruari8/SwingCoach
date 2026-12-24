import Foundation

/// Clears the video files an earlier run of the app was still using when it
/// ended. Auto's rolling recording deletes its own chunks, but only while
/// the app runs: iOS ending it in the background, a crash or a force-quit
/// leaves up to about a gigabyte in tmp each time, and iOS had not cleared
/// any of it in six weeks (10.7 GB on one phone, Dec 2026).
nonisolated enum LeftoverRecordings {
    /// Auto's rolling chunks, its cut clips, and copies made for a share.
    private static let chunkPrefix = "auto_buffer_"
    private static let otherPrefixes = ["auto_swing_", "SwingCoachExport-"]

    /// Removes the leftovers last written before `launch`, off the main
    /// thread. Anything this run makes is newer, so it is never touched.
    static func clear(before launch: Date = Date()) {
        // With "Keep Auto recordings" on, an unmoved chunk is footage the
        // golfer asked to keep.
        let keepsChunks = UserDefaults.standard.bool(forKey: ExperimentalSettingKey.keepAutoRecordings)
        DispatchQueue.global(qos: .utility).async {
            clear(in: FileManager.default.temporaryDirectory, before: launch, keepsChunks: keepsChunks)
        }
    }

    static func clear(in directory: URL, before launch: Date, keepsChunks: Bool) {
        let prefixes = keepsChunks ? otherPrefixes : otherPrefixes + [chunkPrefix]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where prefixes.contains(where: file.lastPathComponent.hasPrefix) {
            guard let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  written < launch
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
