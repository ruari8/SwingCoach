import Foundation

/// The library's JSON file. Saves are encoded and written off the main
/// actor, one at a time: while one is being written only the newest library
/// waits, so a burst of changes is a write or two, not one each.
nonisolated final class SwingLibraryFile: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "swing-library-file", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting: [SavedSwing]?

    init(url: URL) {
        self.url = url
    }

    /// Writes the library soon. A failure is logged: the library in memory
    /// is still right and the next change writes it again.
    func save(_ swings: [SavedSwing]) {
        let alreadyQueued = lock.withLock {
            defer { waiting = swings }
            return waiting != nil
        }
        guard !alreadyQueued else { return }
        queue.async { [self] in
            guard let newest = lock.withLock({ () -> [SavedSwing]? in
                defer { waiting = nil }
                return waiting
            }) else { return }
            do {
                try write(newest)
            } catch {
                print("❌ Failed to save library: \(error)")
            }
        }
    }

    /// Writes the library now, after anything already waiting, and throws
    /// if it could not be written.
    func saveNow(_ swings: [SavedSwing]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                continuation.resume(with: Result { try write(swings) })
            }
        }
    }

    /// Returns once every save asked for so far is on disk.
    func waitForSaves() {
        queue.sync {}
    }

    /// Atomic, so being killed mid-write leaves the last library whole.
    private func write(_ swings: [SavedSwing]) throws {
        try JSONEncoder().encode(swings).write(to: url, options: .atomic)
    }

    /// The saved library, empty when there is none. A file that can't be
    /// read is set aside beside this one, never saved over: the clips are
    /// still on the phone and it says what they are.
    func load() -> [SavedSwing] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            return try JSONDecoder().decode([SavedSwing].self, from: Data(contentsOf: url))
        } catch {
            print("❌ Failed to load library: \(error)")
            let kept = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: kept)
            return []
        }
    }
}
