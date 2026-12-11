import AVFoundation
import XCTest
@testable import SwingCoach

final class FootageCameraTests: XCTestCase {
    func testLaunchOptionsReadFoldersInNameOrderWithDefaults() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["000020.000.mov", "000000.000.mov", "notes.txt", "clip.MP4"] {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "FootageCameraTests"))
        defer { defaults.removePersistentDomain(forName: "FootageCameraTests") }

        XCTAssertNil(FootageCamera.Configuration.fromLaunchArguments(defaults), "off without -footage-camera")

        defaults.set(folder.path, forKey: "footage-camera")
        let folderConfiguration = try XCTUnwrap(FootageCamera.Configuration.fromLaunchArguments(defaults))
        XCTAssertEqual(folderConfiguration.urls.map(\.lastPathComponent), ["000000.000.mov", "000020.000.mov", "clip.MP4"])
        XCTAssertEqual(folderConfiguration.timeScale, 1)
        XCTAssertEqual(folderConfiguration.bufferCount, 15)
        XCTAssertEqual(folderConfiguration.impacts, [])
        #if targetEnvironment(simulator)
        XCTAssertTrue(folderConfiguration.everyFrame, "every frame by default on the Simulator")
        #else
        XCTAssertFalse(folderConfiguration.everyFrame, "real time by default on a phone")
        #endif

        defaults.set(folder.appendingPathComponent("clip.MP4").path + "," + folder.appendingPathComponent("missing.mov").path,
                     forKey: "footage-camera")
        defaults.set("8", forKey: "footage-camera-time-scale")
        defaults.set("6", forKey: "footage-camera-buffers")
        defaults.set("41.3, 19.5,bad", forKey: "footage-camera-impacts")
        let fileConfiguration = try XCTUnwrap(FootageCamera.Configuration.fromLaunchArguments(defaults))
        XCTAssertEqual(fileConfiguration.urls.map(\.lastPathComponent), ["clip.MP4"], "missing files are skipped")
        XCTAssertEqual(fileConfiguration.timeScale, 8)
        XCTAssertEqual(fileConfiguration.bufferCount, 6)
        XCTAssertEqual(fileConfiguration.impacts, [19.5, 41.3])

        defaults.set("NO", forKey: "footage-camera-every-frame")
        XCTAssertEqual(FootageCamera.Configuration.fromLaunchArguments(defaults)?.everyFrame, false)
        defaults.set("YES", forKey: "footage-camera-every-frame")
        XCTAssertEqual(FootageCamera.Configuration.fromLaunchArguments(defaults)?.everyFrame, true)
    }

    func testLaunchOptionsReadTheReadAheadSize() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "FootageCameraReadAheadTests"))
        defer { defaults.removePersistentDomain(forName: "FootageCameraReadAheadTests") }
        defaults.set(file.path, forKey: "footage-camera")
        XCTAssertEqual(FootageCamera.Configuration.fromLaunchArguments(defaults)?.readAheadFrames, 24)
        defaults.set("32", forKey: "footage-camera-read-ahead")
        XCTAssertEqual(FootageCamera.Configuration.fromLaunchArguments(defaults)?.readAheadFrames, 32)
    }

    // MARK: - Feed

    /// Real time: once the app holds every buffer, frames drop as
    /// outOfBuffers, and the next frame is delivered as soon as one is freed.
    func testHeldFramesStarveTheFeedUntilOneIsReleased() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("long.mov")
        try await writeVideo(to: url, frames: 180)
        let queue = DispatchQueue(label: "FootageCameraTests.delivery")
        let configuration = FootageCamera.Configuration(urls: [url], timeScale: 1, bufferCount: 3, impacts: [],
                                                        everyFrame: false)
        let camera = try XCTUnwrap(FootageCamera(configuration: configuration, deliveryQueue: queue))
        let feed = Feed()
        let starved = expectation(description: "drops while every buffer is held")
        starved.assertForOverFulfill = false
        camera.onFrame = { feed.held.append($0) }
        camera.onDrop = { reason in
            guard reason == "outOfBuffers" else { return }
            feed.starvedDrops += 1
            if feed.starvedDrops == 5 { starved.fulfill() }
        }
        camera.start()
        await fulfillment(of: [starved], timeout: 10)
        queue.sync {
            XCTAssertEqual(feed.held.count, 3, "nothing is delivered past the pool size")
        }
        XCTAssertEqual(camera.heldFrameCount, 3)

        let recovered = expectation(description: "a frame follows the release")
        queue.sync {
            camera.onFrame = { frame in
                feed.held.append(frame)
                recovered.fulfill()
                camera.onFrame = nil
            }
            feed.held.removeFirst()
        }
        await fulfillment(of: [recovered], timeout: 1)

        camera.stop()
        try waitUntilStopped(camera)
        queue.sync {
            XCTAssertEqual(feed.held.count, 3, "one released, one more delivered")
            XCTAssertEqual(camera.heldFrameCount, 3)
            feed.held.removeLast()
            XCTAssertEqual(camera.heldFrameCount, 2, "a buffer is free the moment the app lets go of it")
            // Holding only the pixel buffer holds the pool buffer, as with the camera.
            let pixelBuffers = feed.held.compactMap { CMSampleBufferGetImageBuffer($0) }
            feed.held.removeAll()
            XCTAssertEqual(camera.heldFrameCount, 2)
            withExtendedLifetime(pixelBuffers) {}
        }
        XCTAssertEqual(camera.heldFrameCount, 0)
    }

    /// Every frame of every file arrives once, in order, stamped on one
    /// continuous footage timeline, through a read-ahead smaller than a file.
    func testReadAheadKeepsFrameOrderAndTimesAcrossFiles() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let counts = [12, 9, 15]
        var urls: [URL] = []
        var first = 0
        for (index, count) in counts.enumerated() {
            let url = folder.appendingPathComponent("\(index).mov")
            try await writeVideo(to: url, frames: count, firstFrame: first, rotated: index == 1)
            urls.append(url)
            first += count
        }
        let queue = DispatchQueue(label: "FootageCameraTests.delivery")
        var configuration = FootageCamera.Configuration(urls: urls, timeScale: 8, bufferCount: 15, impacts: [],
                                                        everyFrame: true)
        configuration.readAheadFrames = 4
        let camera = try XCTUnwrap(FootageCamera(configuration: configuration, deliveryQueue: queue))
        XCTAssertEqual(camera.sourceFPS, 240, accuracy: 0.01)
        let feed = Feed()
        let finished = expectation(description: "footage finished")
        camera.onFrame = { feed.record($0) }
        camera.onFinish = { finished.fulfill() }
        camera.start()
        await fulfillment(of: [finished], timeout: 20)
        try waitUntilStopped(camera)

        let total = counts.reduce(0, +)
        XCTAssertEqual(feed.levels, (0..<total).map { $0 % Self.levelCount }, "every frame once, in order")
        XCTAssertEqual(feed.footageTimes.count, total)
        for (index, time) in feed.footageTimes.enumerated() {
            XCTAssertEqual(time, Double(index) / 240, accuracy: 1e-6, "frame \(index)")
        }
        for (earlier, later) in zip(feed.presentationTimes, feed.presentationTimes.dropFirst()) {
            XCTAssertEqual(later - earlier, 1.0 / 240, accuracy: 1e-6, "host-clock stamps follow the footage clock")
        }
        XCTAssertEqual(feed.rotations, Array(repeating: 0, count: 12) + Array(repeating: 90, count: 9)
            + Array(repeating: 0, count: 15))
        XCTAssertEqual(camera.heldFrameCount, 0, "nothing is held once the app has let every frame go")
    }

    /// stop() ends both threads, start() carries on with the next frame, in
    /// either file, and replay() plays it all again.
    func testStopStartAndReplayRestartTheFeedCleanly() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = [folder.appendingPathComponent("0.mov"), folder.appendingPathComponent("1.mov")]
        try await writeVideo(to: urls[0], frames: 10)
        try await writeVideo(to: urls[1], frames: 10, firstFrame: 10)
        let queue = DispatchQueue(label: "FootageCameraTests.delivery")
        var configuration = FootageCamera.Configuration(urls: urls, timeScale: 8, bufferCount: 15, impacts: [],
                                                        everyFrame: true)
        configuration.readAheadFrames = 6
        let camera = try XCTUnwrap(FootageCamera(configuration: configuration, deliveryQueue: queue))
        let feed = Feed()
        var finished = expectation(description: "footage finished")
        camera.onFinish = { finished.fulfill() }
        for stopAfter in [5, 14] {
            camera.onFrame = { frame in
                feed.record(frame)
                if feed.levels.count == stopAfter { camera.stop() }
            }
            camera.start()
            try waitUntilStopped(camera)
            queue.sync { XCTAssertEqual(feed.levels.count, stopAfter, "no frame follows a stop") }
        }
        camera.onFrame = { feed.record($0) }
        camera.start()
        await fulfillment(of: [finished], timeout: 20)
        try waitUntilStopped(camera)
        let once = (0..<20).map { $0 % Self.levelCount }
        XCTAssertEqual(feed.levels, once, "a resumed feed neither repeats nor skips a frame")
        for (index, time) in feed.footageTimes.enumerated() {
            XCTAssertEqual(time, Double(index) / 240, accuracy: 1e-6, "frame \(index)")
        }

        finished = expectation(description: "replay finished")
        camera.replay()
        await fulfillment(of: [finished], timeout: 20)
        try waitUntilStopped(camera)
        XCTAssertEqual(feed.levels, once + once)
        for (index, time) in feed.footageTimes.dropFirst(20).enumerated() {
            XCTAssertEqual(time, Double(index) / 240, accuracy: 1e-6, "replayed frame \(index)")
        }
        XCTAssertEqual(camera.heldFrameCount, 0)
    }

    // MARK: - Helpers

    /// What the app saw; touched only on the delivery queue while the feed runs.
    private final class Feed: @unchecked Sendable {
        var held: [CMSampleBuffer] = []
        var starvedDrops = 0
        var levels: [Int] = []
        var footageTimes: [Double] = []
        var presentationTimes: [Double] = []
        var rotations: [Int] = []

        func record(_ frame: CMSampleBuffer) {
            levels.append(FootageCameraTests.level(of: frame))
            footageTimes.append((CMGetAttachment(frame, key: FootageCamera.footageTimeKey, attachmentModeOut: nil)
                as? NSNumber)?.doubleValue ?? -1)
            presentationTimes.append(CMSampleBufferGetPresentationTimeStamp(frame).seconds)
            rotations.append((CMGetAttachment(frame, key: FootageCamera.rotationKey, attachmentModeOut: nil)
                as? NSNumber)?.intValue ?? -1)
        }
    }

    private static let levelCount = 16

    /// Frame `index` is a flat grey that names it: one of 16 levels, 12 apart.
    private static func grey(forFrame index: Int) -> UInt8 {
        UInt8(40 + (index % levelCount) * 12)
    }

    /// Which grey level a delivered frame shows, or -1.
    private static func level(of frame: CMSampleBuffer) -> Int {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(frame),
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return -1 }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return -1 }
        let row = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) / 2
        let column = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) / 2
        let value = luma.load(fromByteOffset: row * CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) + column,
                              as: UInt8.self)
        return Int(((Double(value) - 40) / 12).rounded())
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func waitUntilStopped(_ camera: FootageCamera, file: StaticString = #filePath, line: UInt = #line) throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while camera.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertFalse(camera.isRunning, "feed and decode threads still running", file: file, line: line)
    }

    /// A 30 fps H.264 file whose frames are numbered from `firstFrame` by their grey level.
    private func writeVideo(to url: URL, frames: Int, firstFrame: Int = 0, rotated: Bool = false) async throws {
        let width = 320, height = 240
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer),
                           kCVReturnSuccess)
            let pixelBuffer = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            memset(CVPixelBufferGetBaseAddress(pixelBuffer), Int32(Self.grey(forFrame: firstFrame + frame)),
                   CVPixelBufferGetDataSize(pixelBuffer))
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            for _ in 0..<500 where !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame) * 20, timescale: 600)))
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames) * 20, timescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
    }
}
