import AVFoundation
import XCTest
@testable import SwingCoach

/// What keeps a library of hundreds of swings quick and whole: its file,
/// its posters, its grouping and its sessions' verdicts.
@MainActor
final class LibraryAtScaleTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("library-at-scale-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func swing(minutes: Double, vantage: Vantage = .dtl, starred: Bool = false) -> SavedSwing {
        SavedSwing(id: UUID(), photoAssetID: "", vantage: vantage, duration: 3,
                   createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + minutes * 60), notes: nil, isFavorite: starred)
    }

    // MARK: The library's file

    func testABurstOfSavesLeavesTheNewestLibraryOnDisk() {
        let file = SwingLibraryFile(url: folder.appendingPathComponent("library.json"))
        var swings: [SavedSwing] = []
        for minute in 0..<200 {
            swings.append(swing(minutes: Double(minute)))
            file.save(swings)
        }
        file.waitForSaves()
        XCTAssertEqual(file.load(), swings)
    }

    func testAnUnreadableLibraryIsSetAsideNotSavedOver() throws {
        let url = folder.appendingPathComponent("library.json")
        // A write cut short, as a kill mid-save used to leave it.
        let whole = try JSONEncoder().encode([swing(minutes: 0), swing(minutes: 1)])
        let cut = whole.prefix(whole.count / 2)
        try cut.write(to: url)

        let file = SwingLibraryFile(url: url)
        XCTAssertEqual(file.load(), [])
        file.save([swing(minutes: 2)])
        file.waitForSaves()

        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("unreadable") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(kept.first)), Data(cut))
        XCTAssertEqual(file.load().count, 1)
    }

    func testAnUnreadableLibraryThatCannotBeSetAsideIsNeverSavedOver() async throws {
        let url = folder.appendingPathComponent("library.json")
        let unreadable = Data("not a library".utf8)
        try unreadable.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let file = SwingLibraryFile(url: url)
        XCTAssertEqual(file.load(), [])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        do {
            try await file.saveNow([swing(minutes: 0)])
            XCTFail("Reported a save it must not make")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), unreadable)
    }

    /// A save that is waited for, then a newer change: the turns on the
    /// writer must not put the older library back.
    func testAWaitedForSaveNeverPutsAnOlderLibraryBack() async throws {
        let file = SwingLibraryFile(url: folder.appendingPathComponent("library.json"))
        let filler = (0..<300).map { swing(minutes: Double($0)) }
        for round in 0..<20 {
            let older = filler + [swing(minutes: 400 + Double(round))]
            let newer = older + [swing(minutes: 500 + Double(round))]
            file.save(filler)
            // From setting this to asking for its write, nothing else runs
            // on the main actor.
            var asked = false
            let waited = Task { @MainActor in
                asked = true
                try await file.saveNow(older)
            }
            while !asked { await Task.yield() }
            file.save(newer)
            try await waited.value
            file.waitForSaves()
            XCTAssertEqual(file.load(), newer, "round \(round)")
        }
    }

    // MARK: Grouping

    func testCollectionGroupsStarsAndFindsEachSwingsSession() {
        let morning = (0..<3).map { swing(minutes: Double($0)) }
        let later = [swing(minutes: 90, starred: true), swing(minutes: 91)]
        let collection = SwingLibrary.Collection(morning + later)
        XCTAssertEqual(collection.swings.map(\.id), (morning + later).reversed().map(\.id))
        XCTAssertEqual(collection.starred.map(\.id), [later[0].id])
        XCTAssertEqual(collection.sessions.map(\.swings.count), [2, 3])
        XCTAssertEqual(collection.session(of: morning[1].id)?.swings.count, 3)
        XCTAssertNil(collection.session(of: UUID()))
    }

    // MARK: Session verdicts

    /// The running tally gives each swing the verdict it gets when judged
    /// against the swings before it from scratch.
    func testRunningVerdictsMatchJudgingEachSwingFromScratch() {
        let steep = UITestFixture.fixtureCoachingReport(steep: true)
        let clean = UITestFixture.fixtureCoachingReport(steep: false)
        var short = steep
        short.swingLength = .short
        let session = [steep, clean, short, steep, steep, clean, steep, short, steep, clean, clean, steep]
        XCTAssertEqual(CoachingFeedback.sessionVerdicts(session), session.indices.map {
            CoachingFeedback.verdict(for: session[$0], earlier: Array(session[..<$0]))
        })
        let gap: [SwingCoachingReport?] = [steep, steep, steep, steep, nil, clean]
        XCTAssertEqual(CoachingFeedback.placedVerdicts(gap).map { $0 == nil }, [false, false, false, false, true, false])
        XCTAssertEqual(CoachingFeedback.placedVerdicts(gap).last, CoachingFeedback.verdict(for: clean))
    }

    // MARK: Posters

    /// A clip's keyframes can be two seconds of real time apart; the
    /// poster is the frame asked for, not the keyframe near it.
    func testPosterIsTheExactFrameAndIsReadFromTheClipOnce() async throws {
        let clip = folder.appendingPathComponent("clip.mp4")
        try await writeRamp(to: clip)
        let store = SwingPosterStore(directory: folder.appendingPathComponent("posters"))
        let id = UUID()
        let found = await store.picture(for: id, clip: clip, time: 40.0 / 30, side: 64)
        let poster = try XCTUnwrap(found)
        XCTAssertEqual(try brightness(of: poster), 160, accuracy: 12)

        // Without the clip, the stored picture still answers.
        try FileManager.default.removeItem(at: clip)
        let again = await store.picture(for: id, clip: clip, time: 40.0 / 30, side: 32)
        XCTAssertEqual(try brightness(of: XCTUnwrap(again)), 160, accuracy: 12)
        let moved = await store.picture(for: id, clip: clip, time: 10.0 / 30, side: 32)
        XCTAssertNil(moved, "A moved poster frame is read from the clip, not answered with the old one")
    }

    /// 60 grey frames at 30 fps, each four levels brighter than the last,
    /// with one keyframe at the start.
    private func writeRamp(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 180, AVVideoHeightKey: 320,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 60, AVVideoAllowFrameReorderingKey: false],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 180, kCVPixelBufferHeightKey as String: 320,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 4), CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private func brightness(of image: UIImage) throws -> Double {
        let source = try XCTUnwrap(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        try XCTUnwrap(context).draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel[0])
    }
}
