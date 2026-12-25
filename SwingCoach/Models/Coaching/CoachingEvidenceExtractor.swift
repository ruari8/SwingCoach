//
//  CoachingEvidenceExtractor.swift
//  SwingCoach
//
//  Builds a swing's coaching evidence: from its saved clip, or during
//  Auto from the small copies of the camera's frames kept in memory. It
//  follows the club from address to follow-through, uses that to time the
//  club-defined positions, then records the body, club and ball on the
//  frame at each position. One small network finds them all
//  (`SwingPointsReader`); Vision places the golfer in the address frame and
//  outlines them.
//

import AVFoundation
import CoreGraphics
import CoreImage
import CoreML
import Vision

/// Not thread-safe: run one extraction at a time. Inside one extraction the
/// frames are shared out over a few lanes: the network, Vision and the video
/// decoder run on different parts of the chip, so one frame at a time leaves
/// most of it idle.
nonisolated final class CoachingEvidenceExtractor: @unchecked Sendable {
    enum ExtractorError: LocalizedError {
        case noVideoTrack
        case frameUnreadable(position: Int)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "The clip has no video track."
            case .frameUnreadable(let position): "The frame at P\(position) could not be read."
            }
        }
    }

    /// Seconds spent on each kind of work. The position frames are read
    /// beside the club track, so these add up to more than `totalSeconds`.
    struct Timing: Sendable {
        var totalSeconds = 0.0
        var frameSeconds = 0.0
        var poseSeconds = 0.0
        var outlineSeconds = 0.0
        var pointsSeconds = 0.0
        var trackSeconds = 0.0
        var trackSamples = 0

        fileprivate mutating func add(_ other: Timing) {
            frameSeconds += other.frameSeconds
            poseSeconds += other.poseSeconds
            outlineSeconds += other.outlineSeconds
            pointsSeconds += other.pointsSeconds
        }
    }

    private static let silhouetteRows = 160
    private static let maskThreshold: UInt8 = 128

    private static let joints: [(CoachingJoint, VNHumanBodyPoseObservation.JointName)] = [
        (.nose, .nose), (.leftEye, .leftEye), (.rightEye, .rightEye), (.leftEar, .leftEar), (.rightEar, .rightEar),
        (.neck, .neck), (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
        (.leftElbow, .leftElbow), (.rightElbow, .rightElbow), (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
        (.root, .root), (.leftHip, .leftHip), (.rightHip, .rightHip),
        (.leftKnee, .leftKnee), (.rightKnee, .rightKnee), (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
    ]

    /// One frame's worth of Vision work at a time.
    private final class Lane: @unchecked Sendable {
        let poseRequest = VNDetectHumanBodyPoseRequest()
        let outlineRequest: VNGeneratePersonSegmentationRequest = {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .accurate
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            return request
        }()
    }

    private let points: SwingPointsReader
    private let shafts: ShaftReader

    /// Reads the position frames, and Auto's copies.
    private let stillLane = Lane()
    /// More position frames at once, after the club has been followed.
    private let spareLanes = [Lane(), Lane()]

    /// Frames of the club track read at once, and handed over at a time.
    /// Three batches of full-size frames are held at most, about 3 MB a frame.
    private static let trackReaders = 2
    private static let trackBatch = 4

    init(points: SwingPointsReader, shafts: ShaftReader) {
        self.points = points
        self.shafts = shafts
    }

    convenience init() throws {
        self.init(points: try SwingPointsReader(), shafts: try ShaftReader())
    }

    /// What the extractor reads from the clip.
    struct Configuration {
        /// How often the club is followed, in real swing time.
        var trackRate = 60.0
        /// The same through the downswing: every frame of a 240 fps capture.
        var downswingTrackRate = 240.0
        /// Frames are reduced to this width before they are read;
        /// nil keeps them full size.
        var frameWidth: Int?
        /// Read the clip the way Auto's copies are read: each position's
        /// frame is the nearest sampled frame, and the club isn't followed
        /// between them.
        var positionsFromTrack = false

        /// The saved clip at full size: the most accurate, a few seconds a swing.
        static let clip = Configuration()
        /// What Auto holds in memory when a swing is declared: copies 480
        /// wide as the sensor sees them, so 270 across once upright, 30 per
        /// second of real time (LiveSwingPoses). Reads a saved clip the
        /// same way, for the Mac harness.
        static let liveCopies = Configuration(trackRate: 30, downswingTrackRate: 30, frameWidth: 270, positionsFromTrack: true)
    }

    private struct KeptFrame {
        var time: Double
        var image: CGImage
    }

    private struct Track: @unchecked Sendable {
        var samples: [CoachingFrameEvidence] = []
        var images: [KeptFrame] = []
    }

    /// One slot of the position model's 30 fps grid, in real seconds.
    private static let slot = 1.0 / 30

    private static let trackJoints: Set<String> = Set([
        CoachingJoint.neck, .leftShoulder, .rightShoulder, .leftElbow, .rightElbow, .leftWrist, .rightWrist,
    ].map(\.rawValue))

    private let imageContext = CIContext(options: [.cacheIntermediates: false])

    /// `timeScale` is how many times slower than real time the clip plays.
    /// `onFrame` receives each position's frame as it is read (the Mac
    /// harness saves them for review sheets).
    func extract(
        asset: AVAsset,
        positions: SwingPositions,
        timeScale: Double,
        configuration: Configuration = .clip,
        onFrame: (@Sendable (Int, CGImage) -> Void)? = nil
    ) async throws -> (SwingCoachingEvidence, Timing) {
        let started = Date()
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExtractorError.noVideoTrack
        }
        let modelTimes = Dictionary(positions.positions.map { ($0.number, $0.clipTime) }) { _, last in last }
        guard modelTimes[1] != nil else { throw ExtractorError.frameUnreadable(position: 1) }

        if configuration.positionsFromTrack {
            let (followed, seconds) = try await timedClubTrack(asset: asset, track: track, modelTimes: modelTimes,
                                                               timeScale: timeScale, configuration: configuration)
            var timing = Timing()
            timing.trackSeconds = seconds
            var crop: GolferCrop?
            let swing = try assemble(positions: positions, modelTimes: modelTimes, timeScale: timeScale,
                                     track: [], fromLiveCopies: true) { position, clipTime in
                try Task.checkCancellation()
                guard let nearest = followed.images.min(by: { abs($0.time - clipTime) < abs($1.time - clipTime) })
                else { throw ExtractorError.frameUnreadable(position: position) }
                onFrame?(position, nearest.image)
                if position == 1 { crop = golferCrop(in: nearest.image, timing: &timing) }
                return (evidence(in: nearest.image, crop: crop, on: stillLane, position: position, clipTime: nearest.time, timing: &timing), nearest.image)
            }
            timing.totalSeconds = Date().timeIntervalSince(started)
            return (swing, timing)
        }

        // The address frame says where the golfer stands, and so where to
        // look in every other frame.
        var placing = Timing()
        let addressStarted = Date()
        guard let time = modelTimes[1], let addressPicture = await picture(in: asset, configuration: configuration)(time) else {
            throw ExtractorError.frameUnreadable(position: 1)
        }
        placing.frameSeconds = Date().timeIntervalSince(addressStarted)
        let crop = golferCrop(in: addressPicture, timing: &placing)

        // Follow the club while the frames whose time it can't change are read.
        async let following = timedClubTrack(asset: asset, track: track, modelTimes: modelTimes, crop: crop,
                                             timeScale: timeScale, configuration: configuration)
        async let fixed = stills(asset: asset, crop: crop, address: addressPicture, on: stillLane, configuration: configuration, onFrame: onFrame, at: positions.positions
            .filter { !CoachingCheckpointTiming.clubTimed.contains($0.number) }
            .map { ($0.number, $0.clipTime) })
        var (frames, timing) = try await fixed
        let (followed, trackSeconds) = try await following
        timing.add(placing)
        timing.trackSeconds = trackSeconds
        timing.trackSamples = followed.samples.count

        guard let address = frames[1] else { throw ExtractorError.frameUnreadable(position: 1) }
        var swing = SwingCoachingEvidence(frameWidth: address.width, frameHeight: address.height, timeScale: timeScale,
                                          frames: [address.evidence], track: followed.samples)
        let times = Self.refinedTimes(for: swing, modelTimes: modelTimes, timeScale: timeScale)
        // The club has been followed: one position each.
        let timed = positions.positions.filter { frames[$0.number] == nil }
        try await withThrowingTaskGroup(of: ([Int: Still], Timing).self) { group in
            let lanes = [stillLane] + spareLanes
            for (index, lane) in lanes.enumerated() {
                let share = timed.indices.filter { $0 % lanes.count == index }.map { timed[$0] }
                guard !share.isEmpty else { continue }
                group.addTask {
                    try await self.stills(asset: asset, crop: crop, address: nil, on: lane, configuration: configuration, onFrame: onFrame,
                                          at: share.map { ($0.number, times[$0.number] ?? $0.clipTime) })
                }
            }
            for try await (stills, stillTiming) in group {
                frames.merge(stills) { first, _ in first }
                timing.add(stillTiming)
            }
        }

        for position in positions.positions where position.number != 1 {
            guard let still = frames[position.number] else { throw ExtractorError.frameUnreadable(position: position.number) }
            swing.frames.append(still.evidence)
        }
        timing.totalSeconds = Date().timeIntervalSince(started)
        return (swing, timing)
    }

    private struct Still: Sendable {
        var evidence: CoachingFrameEvidence
        var width: Int
        var height: Int
    }

    /// Gives the clip's exact upright frame at a clip time.
    private func picture(in asset: AVAsset, configuration: Configuration) -> (Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return { clipTime in
            let image = try? await generator.image(at: CMTime(seconds: clipTime, preferredTimescale: 600)).image
            guard let image, let width = configuration.frameWidth else { return image }
            return self.reduced(image, toWidth: width)
        }
    }

    /// Reads the clip's exact frame at each position's time. `address` is
    /// P1's, when it is already in hand.
    private func stills(
        asset: AVAsset,
        crop: GolferCrop?,
        address: CGImage?,
        on lane: Lane,
        configuration: Configuration,
        onFrame: (@Sendable (Int, CGImage) -> Void)?,
        at positions: [(number: Int, clipTime: Double)]
    ) async throws -> ([Int: Still], Timing) {
        let picture = picture(in: asset, configuration: configuration)
        var stills: [Int: Still] = [:]
        var timing = Timing()
        for position in positions {
            // The store cancels a run when Auto starts recording again.
            try Task.checkCancellation()
            let frameStarted = Date()
            var frame = position.number == 1 ? address : nil
            if frame == nil { frame = await picture(position.clipTime) }
            guard let frame else { throw ExtractorError.frameUnreadable(position: position.number) }
            timing.frameSeconds += Date().timeIntervalSince(frameStarted)
            onFrame?(position.number, frame)
            stills[position.number] = Still(
                evidence: evidence(in: frame, crop: crop, on: lane, position: position.number, clipTime: position.clipTime, timing: &timing),
                width: frame.width, height: frame.height)
        }
        return (stills, timing)
    }

    /// The club track and how long it took. A track that can't be read is
    /// empty: the positions then keep the model's times.
    private func timedClubTrack(
        asset: AVAsset,
        track: AVAssetTrack,
        modelTimes: [Int: Double],
        crop: GolferCrop? = nil,
        timeScale: Double,
        configuration: Configuration
    ) async throws -> (Track, seconds: Double) {
        let started = Date()
        var followed = Track()
        do {
            followed = try await clubTrack(asset: asset, track: track, modelTimes: modelTimes, crop: crop,
                                           timeScale: timeScale, configuration: configuration)
        } catch is CancellationError {
            throw CancellationError()
        } catch {}
        return (followed, Date().timeIntervalSince(started))
    }

    /// The model's times, with the positions the club defines re-timed off
    /// the club. Needs the address frame, which gives the golfer's size.
    private static func refinedTimes(for swing: SwingCoachingEvidence, modelTimes: [Int: Double],
                                     timeScale: Double) -> [Int: Double] {
        guard let geometry = CoachingSwingGeometry(evidence: swing) else { return modelTimes }
        let refined = CoachingCheckpointTiming.refine(geometry: geometry, modelTimes: modelTimes)
        return CoachingCheckpointTiming.accepting(refined, over: modelTimes, timeScale: timeScale)
    }

    /// Reads each position's frame in turn, address first.
    private func assemble(
        positions: SwingPositions,
        modelTimes: [Int: Double],
        timeScale: Double,
        track: [CoachingFrameEvidence],
        fromLiveCopies: Bool,
        checkpoint: (Int, Double) throws -> (CoachingFrameEvidence, CGImage)
    ) throws -> SwingCoachingEvidence {
        guard let addressTime = modelTimes[1] else { throw ExtractorError.frameUnreadable(position: 1) }
        let (address, addressImage) = try checkpoint(1, addressTime)
        var swing = SwingCoachingEvidence(frameWidth: addressImage.width, frameHeight: addressImage.height,
                                          timeScale: timeScale, frames: [address], track: track,
                                          fromLiveCopies: fromLiveCopies ? true : nil)

        let times = Self.refinedTimes(for: swing, modelTimes: modelTimes, timeScale: timeScale)

        for position in positions.positions where position.number != 1 {
            let (frame, _) = try checkpoint(position.number, times[position.number] ?? position.clipTime)
            swing.frames.append(frame)
        }
        return swing
    }

    /// Evidence from Auto's copies of the swing's frames, so a swing can
    /// be coached before its clip is saved. `positions` are on the
    /// recording's timeline like the copies; the evidence comes back on
    /// it too, in real time (`timeScale` 1).
    ///
    /// Only the ten position frames are read. The club isn't followed
    /// between them: the checks made from these copies are the body ones
    /// (`CoachingMetricDefinition.needsClip`), and following the club
    /// changed none of them on three range sessions.
    func extract(copies: [SwingLiveCopy], positions: SwingPositions) async throws -> (SwingCoachingEvidence, Timing) {
        var modelTimes: [Int: Double] = [:]
        for position in positions.positions { modelTimes[position.number] = position.clipTime }
        var timing = Timing()
        var crop: GolferCrop?
        func checkpoint(_ position: Int, time: Double) throws -> (CoachingFrameEvidence, CGImage) {
            try Task.checkCancellation()
            let frameStarted = Date()
            guard let copy = copies.min(by: { abs($0.time - time) < abs($1.time - time) }),
                  abs(copy.time - time) <= Self.slot,
                  let image = imageContext.createCGImage(
                      CIImage(cvPixelBuffer: copy.buffer).oriented(copy.orientation),
                      from: CGRect(origin: .zero, size: Self.uprightSize(of: copy)))
            else { throw ExtractorError.frameUnreadable(position: position) }
            timing.frameSeconds += Date().timeIntervalSince(frameStarted)
            if position == 1 { crop = golferCrop(in: image, timing: &timing) }
            return (evidence(in: image, crop: crop, on: stillLane, position: position, clipTime: copy.time, timing: &timing), image)
        }
        let swing = try assemble(positions: positions, modelTimes: modelTimes, timeScale: 1,
                                       track: [], fromLiveCopies: true, checkpoint: checkpoint)
        return (swing, timing)
    }

    private static func uprightSize(of copy: SwingLiveCopy) -> CGSize {
        let width = CVPixelBufferGetWidth(copy.buffer), height = CVPixelBufferGetHeight(copy.buffer)
        switch copy.orientation {
        case .left, .right, .leftMirrored, .rightMirrored: return CGSize(width: height, height: width)
        default: return CGSize(width: width, height: height)
        }
    }

    /// Reads the clip from address to follow-through once and records the
    /// arms, club and ball on a schedule of frames. With `positionsFromTrack`
    /// it reads on to the finish and keeps each sampled frame.
    private func clubTrack(
        asset: AVAsset,
        track: AVAssetTrack,
        modelTimes: [Int: Double],
        crop: GolferCrop?,
        timeScale: Double,
        configuration: Configuration
    ) async throws -> Track {
        guard crop != nil || configuration.positionsFromTrack else { return Track() }
        let last = configuration.positionsFromTrack ? modelTimes[10] : nil
        guard let start = modelTimes[1], let end = last ?? modelTimes[9] ?? modelTimes[8], end > start else { return Track() }
        var dense: ClosedRange<Double>?
        if let halfwayDown = modelTimes[5], let impact = modelTimes[7], impact > halfwayDown {
            dense = (halfwayDown - Self.slot * timeScale)...(impact + 2.5 * Self.slot * timeScale)
        }

        let transform = try await track.load(.preferredTransform)
        let orientation = Self.orientation(for: transform)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        // A little past the end, so the last position has a sample at or after it.
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end + Self.slot * timeScale, preferredTimescale: 600))
        guard reader.startReading() else { return Track() }

        var images: [KeptFrame] = []
        var lastSampled = -Double.infinity
        /// The clip's next frame on the schedule.
        func nextFrame() throws -> TrackFrame? {
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { continue }
                let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                guard time.isFinite else { continue }
                let rate = dense?.contains(time) == true ? configuration.downswingTrackRate : configuration.trackRate
                // Half a frame of slack, so a 240 fps clip is read at every
                // frame, not every other one, at the downswing rate.
                guard time - lastSampled >= timeScale / rate - timeScale / 480 else { continue }
                lastSampled = time
                return TrackFrame(buffer: buffer, pixels: pixels, time: time)
            }
            return nil
        }

        do {
            if configuration.positionsFromTrack {
                // Only the frames are wanted: the club isn't followed from
                // Auto's copies (see `extract(copies:)`).
                while let frame = try nextFrame() {
                    autoreleasepool {
                        if let image = small(frame.pixels, orientation: orientation, width: configuration.frameWidth) {
                            images.append(KeptFrame(time: frame.time, image: image))
                        }
                    }
                }
                return Track(images: images)
            }
            guard let crop else { return Track() }
            // The next few frames are decoded while the last few are read.
            let samples = try await withThrowingTaskGroup(of: [CoachingFrameEvidence].self) { group in
                var samples: [CoachingFrameEvidence] = []
                var reading = 0
                while true {
                    var batch: [TrackFrame] = []
                    while batch.count < Self.trackBatch, let frame = try nextFrame() { batch.append(frame) }
                    if batch.isEmpty { break }
                    if reading == Self.trackReaders, let done = try await group.next() {
                        samples += done
                        reading -= 1
                    }
                    reading += 1
                    group.addTask { [batch] in
                        try batch.compactMap { frame in
                            try Task.checkCancellation()
                            return self.trackSample(frame, crop: crop, orientation: orientation)
                        }
                    }
                }
                for try await done in group { samples += done }
                return samples
            }
            return Track(samples: samples.sorted { $0.clipTime < $1.clipTime })
        } catch {
            reader.cancelReading()
            throw error
        }
    }

    /// A decoded frame on its way to be read. Nothing writes to it.
    private struct TrackFrame: @unchecked Sendable {
        let buffer: CMSampleBuffer
        let pixels: CVImageBuffer
        let time: Double
    }

    /// The arms, club and ball in one frame of the track.
    private func trackSample(_ frame: TrackFrame, crop: GolferCrop, orientation: CGImagePropertyOrientation) -> CoachingFrameEvidence? {
        // Core Image and Core ML leave autoreleased buffers behind; drain
        // them every frame instead of at the end of the swing.
        autoreleasepool {
            let upright = CIImage(cvPixelBuffer: frame.pixels).oriented(orientation)
            guard let seen = try? points.read(upright, crop: crop) else { return nil }
            var sample = CoachingFrameEvidence(position: 0, clipTime: frame.time)
            fill(&sample, from: seen, crop: crop, size: upright.extent.size, shaft: nil)
            sample.joints = sample.joints.filter { Self.trackJoints.contains($0.key) }
            return sample
        }
    }

    /// The small upright copy Auto would hold.
    private func small(_ pixels: CVImageBuffer, orientation: CGImagePropertyOrientation, width: Int?) -> CGImage? {
        let upright = CIImage(cvPixelBuffer: pixels).oriented(orientation)
        let scale = width.map { CGFloat($0) / upright.extent.width } ?? 1
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return imageContext.createCGImage(small, from: small.extent)
    }

    private func reduced(_ image: CGImage, toWidth width: Int) -> CGImage? {
        let source = CIImage(cgImage: image)
        let scale = CGFloat(width) / source.extent.width
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return imageContext.createCGImage(small, from: small.extent)
    }

    /// The same way up, and the same way round, as the clip's pictures.
    static func orientation(for transform: CGAffineTransform) -> CGImagePropertyOrientation {
        if transform.a * transform.d - transform.b * transform.c < 0 {
            if abs(transform.a) > abs(transform.b) { return transform.a < 0 ? .upMirrored : .downMirrored }
            return transform.b > 0 ? .leftMirrored : .rightMirrored
        }
        let degrees = (Int(atan2(transform.b, transform.a) * 180 / .pi) + 360) % 360
        switch degrees {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }

    /// Four decimals is a fifth of a pixel at 1080p and keeps stored
    /// evidence small.
    private static func rounded(_ value: Double, places: Double = 10_000) -> Double {
        (value * places).rounded() / places
    }

    /// Positions whose outline a metric reads: address, the top and impact.
    private static let outlined: Set<Int> = [1, 4, 7]

    private func evidence(in image: CGImage, crop: GolferCrop?, on lane: Lane, position: Int, clipTime: Double,
                          timing: inout Timing) -> CoachingFrameEvidence {
        var frame = CoachingFrameEvidence(position: position, clipTime: clipTime)
        guard let crop else { return frame }

        let pointsStarted = Date()
        if let seen = try? points.read(CIImage(cgImage: image), crop: crop) {
            fill(&frame, from: seen, crop: crop, size: CGSize(width: image.width, height: image.height),
                 shaft: shaftLine(in: image, seen: seen, crop: crop))
        }
        timing.pointsSeconds += Date().timeIntervalSince(pointsStarted)

        guard Self.outlined.contains(position) else { return frame }
        let outlineStarted = Date()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        if (try? handler.perform([lane.outlineRequest])) != nil, let mask = lane.outlineRequest.results?.first?.pixelBuffer {
            frame.silhouette = Self.silhouette(from: mask, joints: frame.joints)
        }
        timing.outlineSeconds += Date().timeIntervalSince(outlineStarted)
        return frame
    }

    // MARK: - Body, club and ball

    /// Scores over this are the network saying it saw the clubhead or ball.
    private static let clubSeen = 0.3
    /// Sides of the boxes stored for the clubhead and ball, in golfer heights.
    private static let clubheadSize = 0.06
    private static let ballSize = 0.024

    /// The shaft's own line. Weak points will do for a start: the reader
    /// only answers when two reads agree.
    private func shaftLine(in image: CGImage, seen: SwingPointsReading, crop: GolferCrop) -> ShaftReader.Line? {
        guard let hands = seen.seen(.hands, over: 0.1), let clubhead = seen.seen(.clubhead, over: 0.06),
              let pixels = PicturePixels(image)
        else { return nil }
        return shafts.line(in: pixels, hands: hands, clubhead: clubhead, golferHeight: crop.height)
    }

    /// Writes what the network saw into `frame`, as shares of the picture.
    private func fill(_ frame: inout CoachingFrameEvidence, from seen: SwingPointsReading, crop: GolferCrop, size: CGSize, shaft: ShaftReader.Line?) {
        // A body point scores 0.15 when it is only just there; the metrics
        // ask for 0.3.
        func sure(_ score: Double) -> Double { Self.rounded(min(1, 2 * score), places: 100) }
        func share(_ place: SIMD2<Double>, _ score: Double) -> CoachingPoint {
            CoachingPoint(x: Self.rounded(place.x / size.width), y: Self.rounded(place.y / size.height), confidence: sure(score))
        }
        for (point, joint) in crop.mirrored ? Self.leftHandedJoints : Self.rightHandedJoints where seen.score(point) > 0.02 {
            frame.joints[joint.rawValue] = share(seen.places[point.rawValue], seen.score(point))
        }

        func box(_ point: SwingPoint, _ side: Double) -> CoachingBox {
            let place = seen.places[point.rawValue], pixels = side * crop.height
            return CoachingBox(x: Self.rounded((place.x - pixels / 2) / size.width), y: Self.rounded((place.y - pixels / 2) / size.height),
                               width: Self.rounded(pixels / size.width), height: Self.rounded(pixels / size.height), confidence: sure(seen.score(point)))
        }
        if seen.score(.ball) > Self.clubSeen {
            var ball = box(.ball, Self.ballSize)
            // The score as it is: how it falls tells a tee from the ball.
            ball.confidence = Self.rounded(seen.score(.ball), places: 100)
            frame.balls = [ball]
        }

        let clubhead = seen.places[SwingPoint.clubhead.rawValue]
        var headSeen = seen.score(.clubhead) > Self.clubSeen
        if let shaft {
            // The clubhead sits at the end of the shaft, or it is something else.
            let off = clubhead - shaft.nearest(clubhead), past = ((clubhead - shaft.to) * shaft.direction).sum()
            if (off * off).sum().squareRoot() > 0.09 * crop.height || past < -0.08 * crop.height { headSeen = false }
        }
        if headSeen { frame.clubheads = [box(.clubhead, Self.clubheadSize)] }

        if let shaft, let hands = seen.seen(.hands, over: 0.1) {
            let head = headSeen ? clubhead : shaft.to
            let score = max(0.4, min(seen.score(.hands), headSeen ? seen.score(.clubhead) : 1))
            frame.club = CoachingClub(grip: share(hands, score), head: share(head, score), headSeen: headSeen, confidence: sure(score),
                                      shaftGrip: share(shaft.nearest(hands), score), shaftHead: share(shaft.nearest(head), score))
        } else if headSeen, let hands = seen.seen(.hands) {
            let score = 0.7 * min(seen.score(.hands), seen.score(.clubhead))
            frame.club = CoachingClub(grip: share(hands, score), head: share(clubhead, score), headSeen: true, confidence: sure(score))
        }
    }

    private static let rightHandedJoints: [(SwingPoint, CoachingJoint)] = [
        (.head, .head), (.neck, .neck),
        (.leadShoulder, .leftShoulder), (.leadElbow, .leftElbow), (.leadWrist, .leftWrist),
        (.leadHip, .leftHip), (.leadKnee, .leftKnee), (.leadAnkle, .leftAnkle),
        (.trailShoulder, .rightShoulder), (.trailElbow, .rightElbow), (.trailWrist, .rightWrist),
        (.trailHip, .rightHip), (.trailKnee, .rightKnee), (.trailAnkle, .rightAnkle),
    ]

    private static let leftHandedJoints: [(SwingPoint, CoachingJoint)] = [
        (.head, .head), (.neck, .neck),
        (.leadShoulder, .rightShoulder), (.leadElbow, .rightElbow), (.leadWrist, .rightWrist),
        (.leadHip, .rightHip), (.leadKnee, .rightKnee), (.leadAnkle, .rightAnkle),
        (.trailShoulder, .leftShoulder), (.trailElbow, .leftElbow), (.trailWrist, .leftWrist),
        (.trailHip, .leftHip), (.trailKnee, .leftKnee), (.trailAnkle, .leftAnkle),
    ]

    /// Where the golfer stands, from Vision's body pose on the address frame.
    private func golferCrop(in image: CGImage, timing: inout Timing) -> GolferCrop? {
        let started = Date()
        defer { timing.poseSeconds += Date().timeIntervalSince(started) }
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([stillLane.poseRequest])) != nil else { return nil }
        return GolferCrop(joints: Self.golferJoints(from: stillLane.poseRequest.results ?? []),
                          width: Double(image.width), height: Double(image.height))
    }

    // MARK: - Pose

    /// The golfer is the person who takes up the most of the frame; other
    /// range users behind are smaller.
    private static func golferJoints(from observations: [VNHumanBodyPoseObservation]) -> [String: CoachingPoint] {
        var best: (area: Double, joints: [String: CoachingPoint])?
        for observation in observations {
            guard let points = try? observation.recognizedPoints(.all) else { continue }
            var joints: [String: CoachingPoint] = [:]
            var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0
            for (joint, name) in Self.joints {
                guard let point = points[name], point.confidence > 0 else { continue }
                let x = rounded(Double(point.location.x)), y = rounded(Double(1 - point.location.y))
                joints[joint.rawValue] = CoachingPoint(x: x, y: y, confidence: rounded(Double(point.confidence), places: 100))
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
            guard !joints.isEmpty else { continue }
            let area = (maxX - minX) * (maxY - minY)
            if best == nil || area > best!.area {
                best = (area, joints)
            }
        }
        return best?.joints ?? [:]
    }

    // MARK: - Outline

    /// Row-by-row left and right edge of the person the joints belong to.
    /// The mask is reduced to a small grid, and only the connected region
    /// containing the golfer's hips is kept, so other people are left out.
    static func silhouette(from mask: CVPixelBuffer, joints: [String: CoachingPoint]) -> CoachingSilhouette? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let width = CVPixelBufferGetWidth(mask)
        let height = CVPixelBufferGetHeight(mask)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(mask)
        guard width > 0, height > 0 else { return nil }
        let pixels = base.assumingMemoryBound(to: UInt8.self)

        let rows = silhouetteRows
        let columns = max(1, Int((Double(rows) * Double(width) / Double(height)).rounded()))
        var grid = [Bool](repeating: false, count: rows * columns)
        for row in 0..<rows {
            let sourceY = min(height - 1, Int((Double(row) + 0.5) / Double(rows) * Double(height)))
            for column in 0..<columns {
                let sourceX = min(width - 1, Int((Double(column) + 0.5) / Double(columns) * Double(width)))
                grid[row * columns + column] = pixels[sourceY * bytesPerRow + sourceX] >= maskThreshold
            }
        }

        guard let seed = seedCell(grid: grid, rows: rows, columns: columns, joints: joints) else { return nil }
        var kept = [Bool](repeating: false, count: rows * columns)
        var stack = [seed]
        kept[seed] = true
        while let cell = stack.popLast() {
            let row = cell / columns, column = cell % columns
            for (nextRow, nextColumn) in [(row - 1, column), (row + 1, column), (row, column - 1), (row, column + 1)] {
                guard nextRow >= 0, nextRow < rows, nextColumn >= 0, nextColumn < columns else { continue }
                let next = nextRow * columns + nextColumn
                guard grid[next], !kept[next] else { continue }
                kept[next] = true
                stack.append(next)
            }
        }

        var left = [Double](repeating: -1, count: rows)
        var right = [Double](repeating: -1, count: rows)
        for row in 0..<rows {
            var first: Int?, last: Int?
            for column in 0..<columns where kept[row * columns + column] {
                if first == nil { first = column }
                last = column
            }
            if let first, let last {
                left[row] = rounded(Double(first) / Double(columns))
                right[row] = rounded(Double(last + 1) / Double(columns))
            }
        }
        return CoachingSilhouette(left: left, right: right)
    }

    /// The mask cell at the golfer's hips, or the nearest mask cell to it.
    private static func seedCell(grid: [Bool], rows: Int, columns: Int, joints: [String: CoachingPoint]) -> Int? {
        let hipNames: [CoachingJoint] = [.root, .leftHip, .rightHip]
        let hips = hipNames.compactMap { joints[$0.rawValue] }
        let anchors = hips.isEmpty ? Array(joints.values) : hips
        guard !anchors.isEmpty else { return nil }
        let x = anchors.map(\.x).reduce(0, +) / Double(anchors.count)
        let y = anchors.map(\.y).reduce(0, +) / Double(anchors.count)
        let seedRow = min(max(Int(y * Double(rows)), 0), rows - 1)
        let seedColumn = min(max(Int(x * Double(columns)), 0), columns - 1)
        if grid[seedRow * columns + seedColumn] { return seedRow * columns + seedColumn }

        var best: (distance: Int, cell: Int)?
        let reach = rows / 8
        for row in max(0, seedRow - reach)...min(rows - 1, seedRow + reach) {
            for column in max(0, seedColumn - reach)...min(columns - 1, seedColumn + reach) where grid[row * columns + column] {
                let distance = (row - seedRow) * (row - seedRow) + (column - seedColumn) * (column - seedColumn)
                if best == nil || distance < best!.distance {
                    best = (distance, row * columns + column)
                }
            }
        }
        return best?.cell
    }
}
