import AVFoundation
import Foundation

/// All mutable state belongs to writerQueue, checked at each public entry point.
/// Sendability permits queue hops; it does not permit accessing state off that queue.
nonisolated final class AutoRollingVideoBuffer: @unchecked Sendable {
    private struct BufferedSample {
        let sampleBuffer: CMSampleBuffer
        let relativeTime: Double
    }

    struct PreparedClip {
        struct Segment {
            let chunkID: UUID
            let url: URL
            let range: CMTimeRange
            let timelineStart: CMTime
        }
        let segments: [Segment]
        let sourceStartTime: Double
        let duration: CMTime
        var startTime: CMTime { .zero }
        var endTime: CMTime { duration }
        var chunkID: UUID { segments[0].chunkID }

        /// Concatenate ranges without decoding or re-encoding the rolling buffer.
        /// The existing export performs the single final encode/slow-motion pass.
        func makeAsset() async throws -> AVAsset {
            let composition = AVMutableComposition()
            guard let destination = composition.addMutableTrack(withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw BufferError.clipUnavailable
            }
            var position = CMTime.zero
            var transform: CGAffineTransform?
            for segment in segments {
                let asset = AVURLAsset(url: segment.url)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw BufferError.clipUnavailable
                }
                let nextTransform = try await track.load(.preferredTransform)
                // A camera rotation cannot be represented by one track transform.
                guard transform == nil || transform == nextTransform else {
                    throw BufferError.rotationChanged
                }
                transform = nextTransform
                if segment.timelineStart > position {
                    destination.insertEmptyTimeRange(CMTimeRange(start: position, end: segment.timelineStart))
                }
                try destination.insertTimeRange(segment.range, of: track, at: segment.timelineStart)
                position = CMTimeAdd(segment.timelineStart, segment.range.duration)
            }
            destination.preferredTransform = transform ?? .identity
            return composition
        }
    }

    private struct PendingClip {
        let range: CMTimeRange
        let completion: (Result<PreparedClip, Error>) -> Void
    }

    enum BufferError: LocalizedError {
        case missingFormatDescription
        case writerCreationFailed(String)
        case clipUnavailable
        case invalidClipRange
        case rotationChanged

        var errorDescription: String? {
            switch self {
            case .missingFormatDescription:
                return "Auto capture could not read the camera frame format."
            case .writerCreationFailed(let reason):
                return "Auto capture buffer failed: \(reason)"
            case .clipUnavailable:
                return "Auto capture buffer did not contain the full swing window."
            case .rotationChanged:
                return "The phone rotated during this swing clip. Keep the camera orientation steady while collecting extra footage."
            case .invalidClipRange:
                return "Auto capture received an invalid swing window."
            }
        }
    }

    private final class Chunk: @unchecked Sendable {
        let id = UUID()
        let generation: UUID
        let url: URL
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let startRelativeTime: Double
        let startSampleTime: CMTime
        let videoRotationAngle: CGFloat
        var endRelativeTime: Double
        var isFinishing = false
        var isFinished = false
        var didMarkInputFinished = false
        var pendingExports = 0
        var pendingSamples: [BufferedSample] = []
        var pendingReadIndex = 0
        var completionHandlers: [() -> Void] = []
        var cadence = CaptureCadenceWindow()
        var nextCadenceReport = 0.0
        var sealedAt: Double?
        let sourceFPS: Double
        /// DEBUG keep-recordings folder for this chunk's file, if keeping.
        var keepDirectory: URL?

        init(
            url: URL,
            generation: UUID,
            writer: AVAssetWriter,
            input: AVAssetWriterInput,
            startRelativeTime: Double,
            startSampleTime: CMTime,
            videoRotationAngle: CGFloat,
            sourceFPS: Double
        ) {
            self.generation = generation
            self.sourceFPS = sourceFPS
            self.url = url
            self.writer = writer
            self.input = input
            self.startRelativeTime = startRelativeTime
            self.startSampleTime = startSampleTime
            self.videoRotationAngle = videoRotationAngle
            self.endRelativeTime = startRelativeTime
        }
    }

    private var chunks: [Chunk] = []
    // Exactly one chunk receives new camera frames. Sealed chunks can finish
    // asynchronously and remain available for exports without receiving frames.
    private var recordingChunk: Chunk?
    private var pendingClips: [PendingClip] = []
    private var generation = UUID()
    private var latestRelativeTime = -Double.greatestFiniteMagnitude
    private let writerQueue: DispatchQueue
    /// A rollover drops 1–5 camera frames about 50 ms after the seal (Oct 12
    /// range session), so it waits for a quiet moment instead of landing in a
    /// swing. A swing seals its chunk at export anyway; the cap bounds disk use
    /// (about 750 MB at 240 fps) when the detector stays engaged without a
    /// swing. On Oct 23 a 60 s cap fired at a takeaway; the longest open
    /// window that session was 63 s.
    private let chunkDuration = 20.0
    private let maxChunkDuration = 120.0
    private let quietMarginDuration = 1.0
    private let retentionDuration = 45.0
    // Detector engagement, mirrored from the analysis queue.
    private var swingWindowIsOpen = false
    private var swingWindowClosedAt = -Double.greatestFiniteMagnitude
    private var inputCadence = CaptureCadenceWindow()
    private var nextInputCadenceReport = 0.0

    /// DEBUG "Keep Auto recordings": finished chunks move to
    /// Documents/KeptRecordings/<buffer start time>/ instead of being deleted,
    /// so a range session can be fed back through FootageCamera. Read at reset.
    var keepsRecordings = false
    private var keepDirectory: URL?
    /// Unfinished chunks sealed by a reset, kept alive until their file is
    /// complete and moved.
    private var finishingKeptChunks: [Chunk] = []

    /// An opened writer waiting to receive the next chunk's first frame.
    /// Opening a writer and closing its predecessor each block for tens of
    /// milliseconds; at 240 fps that exhausts the camera's buffer pool. Both now
    /// happen on their own queues, so a rollover only swaps destinations.
    private struct PreparedWriter {
        let url: URL
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let format: CMFormatDescription
        let videoRotationAngle: CGFloat
        let expectedFPS: Int
        let averageBitRate: Int
        let generation: UUID
    }
    // The slot is filled on standbyQueue and taken on writerQueue, so it has its
    // own lock rather than a queue hop that a busy writerQueue would delay.
    private let standbyLock = NSLock()
    private var standbySlot: PreparedWriter?
    private var isPreparingStandby = false
    private let standbyQueue = DispatchQueue(label: "auto-buffer.standby-writer", qos: .userInitiated)
    private let finalizeQueue = DispatchQueue(label: "auto-buffer.finalize-writer", qos: .userInitiated)

    init(writerQueue: DispatchQueue) {
        self.writerQueue = writerQueue
    }

    deinit {
        discardStandby()
    }

    /// The file the next rollover will record into, once its writer is open.
    var standbyWriterURL: URL? {
        standbyLock.lock()
        defer { standbyLock.unlock() }
        return standbySlot?.url
    }

    /// Open while the detector sees a golfer at address, swinging or just after
    /// impact: footage that a saved clip may contain. Rollover waits until the
    /// window has been closed for `quietMarginDuration`.
    func setSwingWindowOpen(_ isOpen: Bool) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard isOpen != swingWindowIsOpen else { return }
        swingWindowIsOpen = isOpen
        if !isOpen { swingWindowClosedAt = latestRelativeTime }
    }

    private func rolloverReason(for chunk: Chunk, at relativeTime: Double) -> String? {
        let age = relativeTime - chunk.startRelativeTime
        if age >= maxChunkDuration { return "rollover-forced" }
        guard age >= chunkDuration, !swingWindowIsOpen,
              relativeTime - swingWindowClosedAt >= quietMarginDuration else { return nil }
        return "rollover"
    }

    func reset(preservingPendingExports: Bool = false) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        if preservingPendingExports {
            resolvePendingClips(stopping: true)
        } else {
            let cancelled = pendingClips
            pendingClips.removeAll()
            for request in cancelled { request.completion(.failure(BufferError.clipUnavailable)) }
        }
        generation = UUID()
        CaptureCadenceDiagnostics.shared.emit("buffer-reset", cadence: inputCadence.takeSummary())
        inputCadence = CaptureCadenceWindow()
        nextInputCadenceReport = 0
        var preservedChunks: [Chunk] = []
        for chunk in chunks {
            if preservingPendingExports, chunk.pendingExports > 0 {
                finish(chunk, reason: "stop")
                preservedChunks.append(chunk)
                continue
            }

            // Keep a chunk still writing, or completed with its callback still
            // queued here; move it once that callback has run. A failed or
            // cancelled writer has nothing to keep: cancel and delete as before.
            if chunk.keepDirectory != nil, !chunk.isFinished,
               chunk.writer.status == .writing || chunk.writer.status == .completed {
                // Finish rather than cancel, so the footage up to the reset is kept.
                finish(chunk, reason: "stop")
                finishingKeptChunks.append(chunk)
                chunk.completionHandlers.append { [weak self, unowned chunk] in
                    self?.removeFile(of: chunk)
                    self?.finishingKeptChunks.removeAll { $0 === chunk }
                }
                continue
            }
            if !chunk.isFinishing && !chunk.isFinished {
                chunk.pendingSamples.removeAll(keepingCapacity: false)
                chunk.writer.cancelWriting()
            }
            removeFile(of: chunk)
        }
        chunks = preservedChunks
        recordingChunk = nil
        keepDirectory = nil
        discardStandby()
        latestRelativeTime = -Double.greatestFiniteMagnitude
        swingWindowIsOpen = false
        swingWindowClosedAt = -Double.greatestFiniteMagnitude
    }

    func append(
        sampleBuffer: CMSampleBuffer,
        relativeTime: Double,
        videoRotationAngle: CGFloat,
        sourceFPS: Double,
        queueDelay: Double
    ) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard relativeTime.isFinite else { return }
        latestRelativeTime = relativeTime
        let sampleTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard sampleTime.isValid else { return }
        inputCadence.record(pts: sampleTime.seconds, expectedFPS: sourceFPS, queueDelay: queueDelay)
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextInputCadenceReport {
            nextInputCadenceReport = now + 1
            CaptureCadenceDiagnostics.shared.emit("buffer-input", cadence: inputCadence.takeSummary(), values: [
                "relativeTime": relativeTime, "sourceFPS": sourceFPS,
                "activeChunks": Double(chunks.filter { !$0.isFinished }.count),
                "recordingChunks": recordingChunk == nil ? 0 : 1
            ])
        }

        if let chunk = recordingChunk {
            if chunk.videoRotationAngle != videoRotationAngle {
                finish(chunk, reason: "rotation")
            } else if let reason = rolloverReason(for: chunk, at: relativeTime) {
                // Seal before appending the boundary frame. That frame belongs
                // only to the next file, not to both sides of the rollover.
                finish(chunk, reason: reason)
            }
        }

        if recordingChunk == nil {
            startChunk(
                sampleBuffer: sampleBuffer,
                relativeTime: relativeTime,
                sampleTime: sampleTime,
                videoRotationAngle: videoRotationAngle,
                sourceFPS: sourceFPS
            )
        }

        if let chunk = recordingChunk {
            append(sampleBuffer, to: chunk, relativeTime: relativeTime)
        }

        resolvePendingClips()
        cleanupOldChunks(currentTime: relativeTime)
    }

    /// Prepares every waiting clip from the footage recorded so far, without
    /// waiting for its end. Used when a DEBUG footage feed runs out.
    func finishPendingClips() {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        resolvePendingClips(stopping: true)
    }

    func prepareClip(in range: CMTimeRange,
                     completion: @escaping (Result<PreparedClip, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        guard range.isValid, range.start.seconds.isFinite, range.end.seconds.isFinite,
              range.duration > .zero else {
            completion(.failure(BufferError.invalidClipRange))
            return
        }
        pendingClips.append(PendingClip(range: range, completion: completion))
        resolvePendingClips()
    }

    private func resolvePendingClips(stopping: Bool = false) {
        let ready = pendingClips.filter { stopping || $0.range.end.seconds <= latestRelativeTime }
        pendingClips.removeAll { stopping || $0.range.end.seconds <= latestRelativeTime }
        let recordedEnd = chunks.filter { $0.generation == generation }.map(\.endRelativeTime).max() ?? latestRelativeTime
        for request in ready {
            let end = stopping ? min(request.range.end.seconds, recordedEnd) : request.range.end.seconds
            prepareRecordedClip(start: request.range.start.seconds, end: end, completion: request.completion)
        }
    }

    private func prepareRecordedClip(start: Double, end: Double,
                                     completion: @escaping (Result<PreparedClip, Error>) -> Void) {
        let available = chunks.filter { $0.generation == generation }
        guard let earliest = available.map(\.startRelativeTime).min() else {
            completion(.failure(BufferError.clipUnavailable))
            return
        }
        let start = max(start, earliest)
        guard end > start else {
            completion(.failure(BufferError.clipUnavailable))
            return
        }
        var cursor = start
        var selected: [Chunk] = []
        var segments: [PreparedClip.Segment] = []
        // Greedy coverage uses each source range once, dropping overlap between chunks.
        while cursor < end - 0.000001 {
            let coveringChunk = available.filter({ $0.startRelativeTime <= cursor + 0.000001 &&
                                                 $0.endRelativeTime > cursor + 0.000001 })
                .max(by: { $0.endRelativeTime < $1.endRelativeTime })
            // Finishing an export closes the current writer. If the camera drops
            // its next frame, the new chunk starts later than the old chunk ends.
            // Retain that hole on the source timeline instead of losing the clip
            // or moving every subsequent frame and detection timestamp earlier.
            let nextChunk = coveringChunk ?? available.filter {
                $0.startRelativeTime > cursor && $0.startRelativeTime < end &&
                $0.endRelativeTime > $0.startRelativeTime
            }.min(by: { $0.startRelativeTime < $1.startRelativeTime })
            guard let chunk = nextChunk else {
                if !segments.isEmpty { break }
                completion(.failure(BufferError.clipUnavailable))
                return
            }
            cursor = max(cursor, chunk.startRelativeTime)
            let segmentEnd = min(end, chunk.endRelativeTime)
            let range = CMTimeRange(
                start: Self.sourceTime(cursor - chunk.startRelativeTime),
                end: Self.sourceTime(segmentEnd - chunk.startRelativeTime)
            )
            segments.append(.init(chunkID: chunk.id, url: chunk.url, range: range,
                                  timelineStart: Self.sourceTime(cursor - start)))
            selected.append(chunk)
            cursor = segmentEnd
        }
        let prepared = PreparedClip(segments: segments, sourceStartTime: start,
                                   duration: Self.sourceTime(cursor - start))
        let finalization = DispatchGroup()
        for chunk in selected {
            chunk.pendingExports += 1
            if !chunk.isFinished {
                finalization.enter()
                chunk.completionHandlers.append { finalization.leave() }
                finish(chunk, reason: "export")
            }
        }
        finalization.notify(queue: writerQueue) {
            if let failed = selected.first(where: { $0.writer.status != .completed }) {
                self.release(prepared)
                completion(.failure(BufferError.writerCreationFailed(failed.writer.error?.localizedDescription ?? "Writer did not finish")))
            } else {
                completion(.success(prepared))
            }
        }
    }

    func release(_ preparedClip: PreparedClip) {
        dispatchPrecondition(condition: .onQueue(writerQueue))
        for segment in preparedClip.segments {
            if let chunk = chunks.first(where: { $0.id == segment.chunkID }) {
                chunk.pendingExports = max(0, chunk.pendingExports - 1)
            }
        }
        cleanupOldChunks(currentTime: latestRelativeTime)
    }

    private func startChunk(
        sampleBuffer: CMSampleBuffer,
        relativeTime: Double,
        sampleTime: CMTime,
        videoRotationAngle: CGFloat,
        sourceFPS: Double
    ) {
        do {
            guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
                throw BufferError.missingFormatDescription
            }
            let expectedFPS = max(30, Int(sourceFPS.rounded()))
            let standby = takeStandby(matching: formatDescription, rotation: videoRotationAngle, expectedFPS: expectedFPS)
            // The first chunk, a rotation or a camera format change has no
            // matching standby and opens its writer inline.
            let prepared = try standby ?? Self.makeWriter(format: formatDescription, rotation: videoRotationAngle,
                                                          expectedFPS: expectedFPS, generation: generation)

            let chunk = Chunk(
                url: prepared.url,
                generation: generation,
                writer: prepared.writer,
                input: prepared.input,
                startRelativeTime: relativeTime,
                startSampleTime: sampleTime,
                videoRotationAngle: videoRotationAngle,
                sourceFPS: sourceFPS
            )
            chunk.keepDirectory = currentKeepDirectory()
            let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
            CaptureCadenceDiagnostics.shared.emit("writer-start", id: chunk.id.uuidString, values: [
                "sourcePTS": sampleTime.seconds, "relativeTime": relativeTime,
                "sourceFPS": sourceFPS, "bitRate": Double(prepared.averageBitRate),
                "width": Double(dimensions.width), "height": Double(dimensions.height),
                "rotation": Double(videoRotationAngle)
            ], state: ["codec": "h264", "recordingPolicy": "quiet-rollover-v2",
                       "writerSource": standby == nil ? "inline" : "standby"])
            chunks.append(chunk)
            recordingChunk = chunk
            prepareStandby(format: formatDescription, rotation: videoRotationAngle, expectedFPS: expectedFPS)
        } catch {
            CaptureCadenceDiagnostics.shared.emit("writer-start-failed", state: ["error": error.localizedDescription])
            print("❌ Auto rolling buffer failed to start: \(error.localizedDescription)")
        }
    }

    private func prepareStandby(format: CMFormatDescription, rotation: CGFloat, expectedFPS: Int) {
        guard !isPreparingStandby else { return }
        isPreparingStandby = true
        let generation = generation
        standbyQueue.async { [weak self] in
            let prepared: PreparedWriter?
            do {
                prepared = try Self.makeWriter(format: format, rotation: rotation,
                                               expectedFPS: expectedFPS, generation: generation)
            } catch {
                CaptureCadenceDiagnostics.shared.emit("writer-standby-failed", state: ["error": error.localizedDescription])
                prepared = nil
            }
            guard let self else {
                prepared.map(Self.discard)
                return
            }
            self.standbyLock.lock()
            let replaced = self.standbySlot
            self.standbySlot = prepared
            self.standbyLock.unlock()
            replaced.map(Self.discard)
        }
    }

    private func takeStandby(matching format: CMFormatDescription, rotation: CGFloat,
                             expectedFPS: Int) -> PreparedWriter? {
        standbyLock.lock()
        let standby = standbySlot
        standbySlot = nil
        standbyLock.unlock()
        guard let standby else { return nil }
        // A request still in flight would only fill the slot we just emptied.
        isPreparingStandby = false
        guard standby.generation == generation, standby.videoRotationAngle == rotation,
              standby.expectedFPS == expectedFPS,
              CMFormatDescriptionEqual(standby.format, otherFormatDescription: format) else {
            Self.discard(standby)
            return nil
        }
        return standby
    }

    private func discardStandby() {
        standbyLock.lock()
        let standby = standbySlot
        standbySlot = nil
        standbyLock.unlock()
        isPreparingStandby = false
        standby.map(Self.discard)
    }

    private static func discard(_ prepared: PreparedWriter) {
        prepared.writer.cancelWriting()
        try? FileManager.default.removeItem(at: prepared.url)
    }

    /// Frames between keyframes: every quarter of a real second. A saved clip
    /// starts at the keyframe before it, so this bounds the hidden frames each
    /// clip carries, and how many frames are decoded to show any one of them.
    /// DEBUG: `-writer-keyframe-seconds <s>` overrides it for A/B runs.
    private static func keyFrameInterval(expectedFPS: Int) -> Int {
        var seconds = 0.25
        #if DEBUG
        let override = UserDefaults.standard.double(forKey: "writer-keyframe-seconds")
        if override > 0 { seconds = override }
        #endif
        return max(1, Int((Double(expectedFPS) * seconds).rounded()))
    }

    private static func makeWriter(format formatDescription: CMFormatDescription, rotation videoRotationAngle: CGFloat,
                                   expectedFPS: Int, generation: UUID) throws -> PreparedWriter {
        let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
        let averageBitRate: Int
        switch expectedFPS {
        case 180...:
            averageBitRate = 50_000_000
        case 90...:
            averageBitRate = 32_000_000
        case 45...:
            averageBitRate = 20_000_000
        default:
            averageBitRate = 14_000_000
        }
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(dimensions.width),
            AVVideoHeightKey: Int(dimensions.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: expectedFPS,
                AVVideoAverageBitRateKey: averageBitRate,
                AVVideoMaxKeyFrameIntervalKey: keyFrameInterval(expectedFPS: expectedFPS)
            ]
        ]
        let url = Self.tempURL()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: outputSettings,
            sourceFormatHint: formatDescription
        )
        input.expectsMediaDataInRealTime = true
        // Keep raw pixel buffers untouched for detector performance, and
        // record the device-aware orientation as the movie track transform.
        input.transform = Self.videoTransform(
            rotationAngle: videoRotationAngle,
            dimensions: dimensions
        )

        guard writer.canAdd(input) else {
            throw BufferError.writerCreationFailed("Video input could not be added.")
        }

        writer.add(input)
        guard writer.startWriting() else {
            throw BufferError.writerCreationFailed(writer.error?.localizedDescription ?? "Writer did not start.")
        }
        // Each chunk retimes its frames relative to its own first frame.
        writer.startSession(atSourceTime: .zero)
        return PreparedWriter(url: url, writer: writer, input: input, format: formatDescription,
                              videoRotationAngle: videoRotationAngle, expectedFPS: expectedFPS,
                              averageBitRate: averageBitRate, generation: generation)
    }

    private func append(_ sampleBuffer: CMSampleBuffer, to chunk: Chunk, relativeTime: Double) {
        guard let retimedBuffer = Self.copy(sampleBuffer, relativeTo: chunk.startSampleTime) else {
            CaptureCadenceDiagnostics.shared.emit("writer-retime-failed", id: chunk.id.uuidString)
            return
        }
        let sampleDuration = CMSampleBufferGetDuration(sampleBuffer)
        let frameDuration = sampleDuration.isNumeric && sampleDuration > .zero ? sampleDuration.seconds : 1 / chunk.sourceFPS
        chunk.endRelativeTime = max(chunk.endRelativeTime, relativeTime + frameDuration)
        chunk.pendingSamples.append(
            BufferedSample(sampleBuffer: retimedBuffer, relativeTime: relativeTime)
        )
        drainPendingSamples(for: chunk)
    }

    private func finish(_ chunk: Chunk, reason: String) {
        guard !chunk.isFinishing, !chunk.isFinished else { return }
        if recordingChunk === chunk { recordingChunk = nil }
        chunk.isFinishing = true
        chunk.sealedAt = ProcessInfo.processInfo.systemUptime
        CaptureCadenceDiagnostics.shared.emit("writer-sealed", id: chunk.id.uuidString, values: [
            "sourceEndPTS": chunk.startSampleTime.seconds + chunk.endRelativeTime - chunk.startRelativeTime,
            "endRelativeTime": chunk.endRelativeTime,
            "pendingFrames": Double(chunk.pendingSamples.count - chunk.pendingReadIndex),
            "chunkSeconds": chunk.endRelativeTime - chunk.startRelativeTime
        ], state: ["reason": reason, "swingWindow": swingWindowIsOpen ? "open" : "closed"])
        drainPendingSamples(for: chunk)
    }

    private func drainPendingSamples(for chunk: Chunk) {
        guard !chunk.isFinished, !chunk.didMarkInputFinished else { return }

        while chunk.input.isReadyForMoreMediaData,
              chunk.pendingReadIndex < chunk.pendingSamples.count {
            let sample = chunk.pendingSamples[chunk.pendingReadIndex]
            if chunk.input.append(sample.sampleBuffer) {
                chunk.cadence.record(pts: CMSampleBufferGetPresentationTimeStamp(sample.sampleBuffer).seconds,
                                     expectedFPS: chunk.sourceFPS,
                                     pendingFrames: chunk.pendingSamples.count - chunk.pendingReadIndex)
                chunk.pendingReadIndex += 1
            } else {
                let message = chunk.writer.error?.localizedDescription ?? "unknown writer error"
                let failure = chunk.writer.error as NSError?
                let underlying = failure?.userInfo[NSUnderlyingErrorKey] as? NSError
                CaptureCadenceDiagnostics.shared.emit("writer-append-failed", id: chunk.id.uuidString,
                    values: ["pendingFrames": Double(chunk.pendingSamples.count - chunk.pendingReadIndex)],
                    state: ["error": message,
                            "code": failure.map { "\($0.domain) \($0.code)" } ?? "none",
                            "underlying": underlying.map { "\($0.domain) \($0.code)" } ?? "none"])
                print("❌ Auto rolling buffer append failed: \(message)")
                chunk.pendingSamples.removeAll(keepingCapacity: false)
                chunk.pendingReadIndex = 0
                if recordingChunk === chunk { recordingChunk = nil }
                chunk.isFinishing = true
                break
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now >= chunk.nextCadenceReport {
            chunk.nextCadenceReport = now + 1
            CaptureCadenceDiagnostics.shared.emit("writer", id: chunk.id.uuidString,
                cadence: chunk.cadence.takeSummary(), values: [
                    "pendingFrames": Double(chunk.pendingSamples.count - chunk.pendingReadIndex),
                    "ready": chunk.input.isReadyForMoreMediaData ? 1 : 0,
                    "status": Double(chunk.writer.status.rawValue)
                ])
        }

        // Every buffered sample pins one pixel buffer from the camera's small
        // fixed pool; holding consumed samples starves the capture pipeline and
        // the camera stops delivering frames. Release them as soon as the
        // encoder has accepted them.
        if chunk.pendingReadIndex > 0 {
            chunk.pendingSamples.removeFirst(chunk.pendingReadIndex)
            chunk.pendingReadIndex = 0
        }

        guard chunk.isFinishing else { return }
        guard chunk.pendingReadIndex >= chunk.pendingSamples.count else {
            writerQueue.asyncAfter(deadline: .now() + 0.005) { [weak self, weak chunk] in
                guard let self, let chunk else { return }
                self.drainPendingSamples(for: chunk)
            }
            return
        }

        chunk.pendingSamples.removeAll(keepingCapacity: false)
        chunk.pendingReadIndex = 0
        chunk.didMarkInputFinished = true
        let sessionEnd = Self.sourceTime(chunk.endRelativeTime - chunk.startRelativeTime)
        let writer = chunk.writer
        let input = chunk.input
        // markAsFinished blocks while the encoder flushes. writerQueue must keep
        // accepting camera frames, and after this point it never touches the
        // writer again until the completion hop below.
        finalizeQueue.async { [weak self, weak chunk] in
            writer.endSession(atSourceTime: sessionEnd)
            input.markAsFinished()
            // finishWriting calls back on AVFoundation's own queue; all chunk
            // state is owned by writerQueue, so hop back before touching it.
            writer.finishWriting {
                guard let self, let chunk else { return }
                self.writerQueue.async {
                    CaptureCadenceDiagnostics.shared.emit("writer-end", id: chunk.id.uuidString,
                        cadence: chunk.cadence.takeSummary(), values: [
                            "status": Double(chunk.writer.status.rawValue),
                            "finalizationSeconds": chunk.sealedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
                        ],
                        state: ["error": chunk.writer.error?.localizedDescription ?? "none"])
                    chunk.isFinished = true
                    chunk.isFinishing = false
                    let handlers = chunk.completionHandlers
                    chunk.completionHandlers = []
                    for handler in handlers {
                        handler()
                    }
                }
            }
        }
    }

    private func cleanupOldChunks(currentTime: Double) {
        chunks.removeAll { chunk in
            guard chunk.isFinished,
                  chunk.pendingExports == 0,
                  (chunk.generation != generation || currentTime - chunk.endRelativeTime > retentionDuration)
            else {
                return false
            }
            // A requested trailing extension can outlive normal retention.
            // Keep only the older chunks that a pending clip still needs.
            guard !pendingClips.contains(where: {
                $0.range.start.seconds < chunk.endRelativeTime && $0.range.end.seconds > chunk.startRelativeTime
            }) else { return false }
            removeFile(of: chunk)
            return true
        }
    }

    private func currentKeepDirectory() -> URL? {
        guard keepsRecordings else { return nil }
        if let keepDirectory { return keepDirectory }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        var root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KeptRecordings", isDirectory: true)
        // The suffix keeps two resets within one second in separate folders.
        let name = formatter.string(from: Date()) + "-" + generation.uuidString.prefix(4)
        let directory = root.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Tens of gigabytes an hour: never send these to iCloud backup.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
        } catch {
            CaptureCadenceDiagnostics.shared.emit("keep-recordings-failed", state: ["error": error.localizedDescription])
            return nil
        }
        keepDirectory = directory
        return directory
    }

    /// Deletes a chunk's file, or moves a completed one into its keep folder.
    /// Names sort in recording order: the chunk's start on the capture timeline.
    private func removeFile(of chunk: Chunk) {
        if let directory = chunk.keepDirectory, chunk.isFinished, chunk.writer.status == .completed {
            let name = String(format: "%010.3f.mov", max(0, chunk.startRelativeTime))
            do {
                try FileManager.default.moveItem(at: chunk.url, to: directory.appendingPathComponent(name))
                CaptureCadenceDiagnostics.shared.emit("recording-kept", id: chunk.id.uuidString, values: [
                    "startRelativeTime": chunk.startRelativeTime, "endRelativeTime": chunk.endRelativeTime,
                ], state: ["file": directory.lastPathComponent + "/" + name])
                return
            } catch {
                // Leave the recording in tmp rather than delete footage the
                // user asked to keep; the system clears tmp eventually.
                CaptureCadenceDiagnostics.shared.emit("keep-recordings-failed", id: chunk.id.uuidString,
                                                      state: ["error": error.localizedDescription, "file": chunk.url.path])
                return
            }
        }
        try? FileManager.default.removeItem(at: chunk.url)
    }

    /// Round each boundary to the nearest tick. Truncating a floating-point
    /// difference can put a join one tick inside the preceding frame.
    private static func sourceTime(_ seconds: Double) -> CMTime {
        CMTime(value: Int64((seconds * 60000).rounded()), timescale: 60000)
    }

    private static func copy(_ sampleBuffer: CMSampleBuffer, relativeTo startTime: CMTime) -> CMSampleBuffer? {
        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0 else { return nil }

        var timingInfo = Array(
            repeating: CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: .invalid,
                decodeTimeStamp: .invalid
            ),
            count: sampleCount
        )
        var timingCount = 0
        let timingStatus = CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: sampleCount,
            arrayToFill: &timingInfo,
            entriesNeededOut: &timingCount
        )
        guard timingStatus == noErr else { return nil }

        for index in timingInfo.indices {
            if timingInfo[index].presentationTimeStamp.isValid {
                timingInfo[index].presentationTimeStamp = CMTimeSubtract(
                    timingInfo[index].presentationTimeStamp,
                    startTime
                )
            }
            if timingInfo[index].decodeTimeStamp.isValid {
                timingInfo[index].decodeTimeStamp = CMTimeSubtract(
                    timingInfo[index].decodeTimeStamp,
                    startTime
                )
            }
        }

        var copiedBuffer: CMSampleBuffer?
        let copyStatus = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: timingInfo.count,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &copiedBuffer
        )
        guard copyStatus == noErr else { return nil }
        return copiedBuffer
    }

    private static func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("auto_buffer_\(UUID().uuidString).mov")
    }

    private static func videoTransform(
        rotationAngle: CGFloat,
        dimensions: CMVideoDimensions
    ) -> CGAffineTransform {
        let width = CGFloat(dimensions.width)
        let height = CGFloat(dimensions.height)

        switch Int(rotationAngle.rounded()) % 360 {
        case 90:
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        case 180:
            return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        case 270:
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        default:
            return .identity
        }
    }
}
