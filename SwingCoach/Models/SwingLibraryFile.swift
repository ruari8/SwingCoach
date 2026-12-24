import Foundation

/// The library's JSON file. Saves are encoded and written off the main
/// actor, one at a time and always the newest library asked for: a burst of
/// changes is a write or two, not one each, and an older library is never
/// written over a newer one.
nonisolated final class SwingLibraryFile: @unchecked Sendable {
    enum WriteError: Error { case unreadableLibraryInTheWay }

    let url: URL
    private let queue = DispatchQueue(label: "swing-library-file", qos: .userInitiated)
    private let lock = NSLock()
    /// The newest library not on disk yet, and how many saves were asked for.
    private var waiting: [SavedSwing]?
    private var asked = 0
    /// Set when an unreadable file could not be moved aside.
    private var isBlocked = false

    init(url: URL) {
        self.url = url
    }

    /// Writes the library soon. A failure is logged: the library in memory
    /// is still right and the next change writes it again.
    func save(_ swings: [SavedSwing]) {
        put(swings)
        queue.async { [self] in
            do {
                try writeNewest()
            } catch {
                print("❌ Failed to save library: \(error)")
            }
        }
    }

    /// Returns once this library, or a newer one, is on disk. Throws if it
    /// could not be written. On the main actor like the library, so no newer
    /// change can come between taking this copy and asking for its write.
    @MainActor
    func saveNow(_ swings: [SavedSwing]) async throws {
        put(swings)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                continuation.resume(with: Result { try writeNewest() })
            }
        }
    }

    /// Returns once every save asked for so far is on disk.
    func waitForSaves() {
        queue.sync {}
    }

    private func put(_ swings: [SavedSwing]) {
        lock.withLock {
            waiting = swings
            asked += 1
        }
    }

    /// On `queue`. Nothing is waiting when an earlier turn wrote it. A
    /// library that could not be written keeps waiting for the next turn.
    private func writeNewest() throws {
        let (newest, number, blocked) = lock.withLock { (waiting, asked, isBlocked) }
        guard let newest else { return }
        guard !blocked else { throw WriteError.unreadableLibraryInTheWay }
        // Atomic, so being killed mid-write leaves the last library whole.
        try JSONEncoder().encode(newest).write(to: url, options: .atomic)
        lock.withLock { if asked == number { waiting = nil } }
    }

    /// The saved library, empty when there is none. A file that can't be
    /// read is set aside beside this one, never saved over: the clips are
    /// still on the phone and it says what they are. If it can't be set
    /// aside either, it stays where it is and nothing is saved.
    func load() -> [SavedSwing] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            return try JSONDecoder().decode([SavedSwing].self, from: Data(contentsOf: url))
        } catch {
            print("❌ Failed to load library: \(error)")
            let kept = url.deletingPathExtension()
                .appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4)).json")
            do {
                try FileManager.default.moveItem(at: url, to: kept)
            } catch {
                print("❌ Failed to set the unreadable library aside: \(error)")
                lock.withLock { isBlocked = true }
            }
            return []
        }
    }
}
