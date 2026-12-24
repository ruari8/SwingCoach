import XCTest
@testable import SwingCoach

final class LeftoverRecordingsTests: XCTestCase {
    private var directory: URL!
    private let launch = Date()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("leftovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ name: String, secondsFromLaunch: Double) throws {
        let url = directory.appendingPathComponent(name)
        try Data([1]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: launch.addingTimeInterval(secondsFromLaunch)],
                                              ofItemAtPath: url.path)
    }

    private var left: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    func testClearsWhatAnEarlierRunLeftAndNothingElse() throws {
        try write("auto_buffer_old.mov", secondsFromLaunch: -60)
        try write("auto_swing_old.mp4", secondsFromLaunch: -60)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("SwingCoachExport-old"),
                                                withIntermediateDirectories: true)
        try write("SwingCoachExport-old/clip.mp4", secondsFromLaunch: -60)
        try FileManager.default.setAttributes([.modificationDate: launch.addingTimeInterval(-60)],
                                              ofItemAtPath: directory.appendingPathComponent("SwingCoachExport-old").path)
        try write("auto_buffer_recording-now.mov", secondsFromLaunch: 5)
        try write("a-manual-recording.mov", secondsFromLaunch: -60)

        LeftoverRecordings.clear(in: directory, before: launch, keepsChunks: false)
        XCTAssertEqual(left, ["a-manual-recording.mov", "auto_buffer_recording-now.mov"])
    }

    func testKeepsChunksWhileAutoRecordingsAreKept() throws {
        try write("auto_buffer_old.mov", secondsFromLaunch: -60)
        try write("auto_swing_old.mp4", secondsFromLaunch: -60)
        LeftoverRecordings.clear(in: directory, before: launch, keepsChunks: true)
        XCTAssertEqual(left, ["auto_buffer_old.mov"])
    }
}
