//
//  ShotTracerReader.swift
//  SwingCoach
//
//  Makes a shot tracer from a saved clip: finds the ball on the ground, the
//  frame it left in, its first frames in the air, then follows it as far as
//  it can be seen. One thread, one clip at a time.
//

import AVFoundation
import CoreGraphics
import Foundation
import simd
import Vision

/// Not thread-safe: one clip at a time.
nonisolated final class ShotTracerReader: @unchecked Sendable {
    enum ReaderError: LocalizedError {
        case unreadable
        var errorDescription: String? { "The clip could not be read." }
    }

    /// Seconds spent on each part.
    struct Timing: Sendable {
        var ball = 0.0
        var strike = 0.0
        var firstFrames = 0.0
        var search = 0.0
        var follow = 0.0
        var total = 0.0
        var decodedFrames = 0
    }

    private let detector: GolfObjectDetector
    private let poseRequest = VNDetectHumanBodyPoseRequest()

    init(detector: GolfObjectDetector) {
        self.detector = detector
    }

    /// A shoulder-hip-knee-ankle line is this share of a golfer's height.
    private static let legsAndTrunk = 0.779
    /// An adult, metres: the phone doesn't know the golfer's height. Being
    /// out by a tenth moves the drawn line little; it matters for speeds,
    /// which aren't shown.
    private static let golferHeight = 1.80
    private static let usualDistance = 3.4
    /// Everything here was built and checked on 240 fps. A ball filmed any
    /// slower is off the picture in a handful of frames.
    private static let slowestFrameTime = 1.0 / 200
    /// The iPhone 17 main camera at 1080p, for clips saved without lens data.
    private static let usualFocalLength = 1354.55

    func read(asset: AVAsset, positions: SwingPositions, timeScale: Double, focalLength: Double?) async throws -> (ShotTracer, Timing) {
        var timing = Timing()
        let started = Date()
        var lap = started
        func split() -> Double {
            let now = Date()
            defer { lap = now }
            return now.timeIntervalSince(lap)
        }
        func finish(_ tracer: ShotTracer) -> (ShotTracer, Timing) {
            timing.total = Date().timeIntervalSince(started)
            return (tracer, timing)
        }

        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ReaderError.unreadable }
        let (size, transform, range, rate) = try await track.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        // 240 fps clips with dropped frames average as little as 107, so this
        // only turns away 30 and 60 fps; `strike` measures the rest.
        guard Double(rate) * timeScale > 75, abs(shown.width) == FlightCamera.width, abs(shown.height) == FlightCamera.height,
              let address = positions.positions.first(where: { $0.number == 1 })?.clipTime,
              let impact = positions.positions.first(where: { $0.number == 7 })?.clipTime
        else { return finish(.missing(.unsupportedClip)) }
        let map = UprightMap(transform: transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY)))
        let clipEnd = range.end.seconds

        // The struck ball is there before the strike and gone after it.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05 * timeScale, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        func picture(_ time: Double) async throws -> CGImage? {
            let image = try? await generator.image(at: CMTime(seconds: min(max(time, range.start.seconds), clipEnd - 0.05), preferredTimescale: 600)).image
            // A stopped reading must not pass for a clip without a ball.
            try Task.checkCancellation()
            return image
        }
        guard let addressPicture = try await picture(address) else { throw ReaderError.unreadable }
        let waiting = try await picture(address + (impact - address) * 0.5)
        var gone: [CGImage] = []
        for wait in [0.35, 0.65] { if let after = try await picture(impact + wait * timeScale) { gone.append(after) } }
        guard let ball = try struckBall(before: [addressPicture] + [waiting].compactMap { $0 }, after: gone) else {
            timing.ball = split()
            return finish(.missing(.noBall))
        }
        try Task.checkCancellation()
        let golfer = golfer(in: addressPicture, near: ball)
        let level = Horizon.row(in: addressPicture) ?? 870
        timing.ball = split()
        try Task.checkCancellation()

        let (frameTime, struck) = try strike(asset: asset, track: track, map: map, ball: ball, impact: impact, timeScale: timeScale, timing: &timing)
        timing.strike = split()
        guard frameTime < Self.slowestFrameTime else { return finish(.missing(.unsupportedClip)) }
        guard let gone = struck else { return finish(.missing(.noBall)) }

        let camera = FlightCamera(focalLength: focalLength ?? Self.usualFocalLength, levelRow: level, ball: ball)
        let distance = golfer.map { self.distance(to: $0, camera: camera) } ?? Self.usualDistance
        let follower = BallFollower(camera: camera, distance: distance, frameTime: gone.frameTime)

        // The ball's first frames, anywhere on the picture.
        let gap = 5, early = BallFollower.earlyFrames
        var held: [Int: BrightnessFrame] = [:], times: [Double] = [], dots: [MovingDot] = []
        try frames(asset: asset, track: track, from: gone.time - (Double(gap) + 0.5) * gone.frameTime * timeScale,
                   to: gone.time + Double(early + gap + 2) * gone.frameTime * timeScale, timing: &timing) { buffer, time in
            let since = (time - gone.time) / timeScale
            let index = time < gone.time - 1e-4 ? held.count - gap : times.count
            held[index] = BrightnessFrame(buffer, time: since)
            if index >= 0 { times.append(since) }
            let middle = index - gap
            if middle >= 0, middle < early, let before = held[middle - gap], let now = held[middle], let after = held[index] {
                dots += MovingDots.early(before: before, now: now, after: after, frame: middle, ball: ball, map: map)
            }
            held[index - 2 * gap] = nil
            return index < early + gap
        }
        held.removeAll()
        timing.firstFrames = split()
        guard times.count > early / 2, let first = try follower.find(dots, times: times), first.worth > 6 else {
            timing.search = split()
            return finish(.missing(.noFlight))
        }
        timing.search = split()
        try Task.checkCancellation()

        let followed = try follow(first, follower: follower, asset: asset, track: track, map: map, gone: gone,
                                  timeScale: timeScale, timing: &timing)
        timing.follow = split()
        // Anything lost sooner than this has been the clubhead, not the ball.
        guard (followed.sightings.last?.time ?? 0) - followed.flight.strikeTime > 0.08 else { return finish(.missing(.noFlight)) }
        return finish(tracer(followed, camera: camera, gone: gone, timeScale: timeScale, golferHeight: golfer?.tall))
    }

    // MARK: - The ball on the ground

    private func struckBall(before: [CGImage], after: [CGImage]) throws -> SIMD2<Double>? {
        func balls(_ image: CGImage) throws -> [(place: SIMD2<Double>, confidence: Double)] {
            try Task.checkCancellation()
            return try detector.detect(in: image).filter { $0.objectClass == .golfBallCandidate }.map {
                (SIMD2(Double($0.rect.midX) * FlightCamera.width, Double($0.rect.midY) * FlightCamera.height), $0.confidence)
            }
        }
        let there = try before.flatMap(balls), left = try after.flatMap(balls)
        let same = 9.0
        let struck = there.filter { ball in
            ball.place.y > 0.55 * FlightCamera.height && !left.contains { simd_length($0.place - ball.place) < same }
        }
        func support(_ ball: (place: SIMD2<Double>, confidence: Double)) -> Double {
            struck.filter { simd_length($0.place - ball.place) < same }.reduce(0) { $0 + $1.confidence }
        }
        return struck.max { support($0) < support($1) }?.place
    }

    private struct Golfer {
        /// Upright picture pixels.
        var joints: [VNHumanBodyPoseObservation.JointName: SIMD2<Double>]
        var tall: Double
    }

    private func golfer(in image: CGImage, near ball: SIMD2<Double>) -> Golfer? {
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([poseRequest])) != nil else { return nil }
        let golfers = (poseRequest.results ?? []).compactMap { body -> Golfer? in
            guard let points = try? body.recognizedPoints(.all) else { return nil }
            var joints: [VNHumanBodyPoseObservation.JointName: SIMD2<Double>] = [:]
            for (name, point) in points where point.confidence > 0.2 {
                joints[name] = SIMD2(Double(point.location.x) * FlightCamera.width, Double(1 - point.location.y) * FlightCamera.height)
            }
            guard let lowest = joints.values.map(\.y).max(), let highest = joints.values.map(\.y).min(), lowest - highest > 300
            else { return nil }
            return Golfer(joints: joints, tall: lowest - highest)
        }
        // Other people at the range are smaller or further from this ball.
        return golfers.max { a, b in
            func rank(_ g: Golfer) -> Double { g.tall - (g.joints.values.map { abs($0.x - ball.x) }.min() ?? 0) }
            return rank(a) < rank(b)
        }
    }

    private func distance(to golfer: Golfer, camera: FlightCamera) -> Double {
        let sides: [[VNHumanBodyPoseObservation.JointName]] = [
            [.leftShoulder, .leftHip, .leftKnee, .leftAnkle], [.rightShoulder, .rightHip, .rightKnee, .rightAnkle],
        ]
        let lengths = sides.compactMap { side -> Double? in
            let joints = side.compactMap { golfer.joints[$0] }.map(camera.ray)
            guard joints.count == side.count else { return nil }
            return zip(joints, joints.dropFirst()).reduce(0) { $0 + simd_length($1.0 - $1.1) }
        }
        guard !lengths.isEmpty else { return Self.usualDistance }
        let length = lengths.reduce(0, +) / Double(lengths.count)
        return min(max(Self.legsAndTrunk * Self.golferHeight / length, 1.9), 5.4)
    }

    // MARK: - The strike

    private struct Strike {
        /// The first frame without the ball, on the clip's timeline.
        var time: Double
        /// Real seconds between frames.
        var frameTime: Double
    }

    /// The last frame the resting ball is seen on its spot, and the real
    /// seconds between frames. The position model's own impact is only good
    /// to a thirtieth of a second.
    private func strike(asset: AVAsset, track: AVAssetTrack, map: UprightMap, ball: SIMD2<Double>, impact: Double,
                        timeScale: Double, timing: inout Timing) throws -> (frameTime: Double, strike: Strike?) {
        let reach = 11, centre = map.stored(ball)
        let part = CGRect(x: Int(centre.x.rounded()) - reach, y: Int(centre.y.rounded()) - reach, width: 2 * reach + 1, height: 2 * reach + 1)
        var times: [Double] = [], spots: [[Float]] = []
        try frames(asset: asset, track: track, from: impact - 0.2 * timeScale, to: impact + 0.3 * timeScale, timing: &timing) { buffer, time in
            if let spot = Self.brightness(buffer, in: part) {
                times.append(time)
                spots.append(spot)
            }
            return true
        }
        let steps = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
        let frameTime = steps.isEmpty ? 0 : steps[steps.count / 2] / timeScale
        guard times.count >= 50 else { return (frameTime, nil) }
        let inside = (0..<spots[0].count).filter { i in
            hypot(Double(i % (2 * reach + 1) - reach), Double(i / (2 * reach + 1) - reach)) < Double(reach)
        }
        func typical(_ frames: ArraySlice<[Float]>) -> [Float] {
            inside.map { i in frames.map { $0[i] }.sorted()[frames.count / 2] }
        }
        let there = typical(spots.prefix(20)), empty = typical(spots.suffix(15))
        let change = zip(there, empty).map { $0 - $1 }
        let power = change.reduce(0) { $0 + $1 * $1 }
        let clear = (power / Float(inside.count)).squareRoot()
        guard clear > 5 else { return (frameTime, nil) }
        // 1 when the ball is there, 0 when only the ground is.
        guard let last = spots.indices.last(where: { frame in
            var along: Float = 0, off: Float = 0
            for (k, i) in inside.enumerated() {
                let value = spots[frame][i]
                along += (value - empty[k]) * change[k]
                off += (value - there[k]) * (value - there[k])
            }
            return abs(along / power - 1) < 0.35 && (off / Float(inside.count)).squareRoot() / clear < 0.6
        }), last + 1 < times.count else { return (frameTime, nil) }
        return (frameTime, Strike(time: times[last + 1], frameTime: frameTime))
    }

    private static func brightness(_ buffer: CVPixelBuffer, in part: CGRect) -> [Float]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let whole = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0))
        guard whole.contains(part), let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var values: [Float] = []
        for y in Int(part.minY)..<Int(part.maxY) {
            for x in Int(part.minX)..<Int(part.maxX) { values.append(Float(base[y * stride + x])) }
        }
        return values
    }

    // MARK: - Up the sky

    private func follow(_ first: BallFollower.Track, follower: BallFollower, asset: AVAsset, track: AVAssetTrack, map: UprightMap,
                        gone: Strike, timeScale: Double, timing: inout Timing) throws -> BallFollower.Track {
        // Only the part of the picture the flight can reach is kept.
        let from = first.sightings.last?.time ?? 0
        let ahead = first.flight.picture(at: Array(stride(from: from, through: BallFollower.longest + 0.1, by: 0.02)), from: follower.camera)
        var box = CGRect.null
        for place in ahead {
            let p = map.stored(place)
            box = box.union(CGRect(x: p.x - 130, y: p.y - 130, width: 260, height: 260))
        }
        let longGap = 24
        var kept: [BrightnessFrame?] = []
        let earliest = gone.time + (from - Double(longGap + 1) * gone.frameTime) * timeScale
        try frames(asset: asset, track: track, from: earliest,
                   to: gone.time + (BallFollower.longest + Double(longGap + 1) * gone.frameTime) * timeScale, timing: &timing) { buffer, time in
            kept.append(BrightnessFrame(buffer, part: box, time: (time - gone.time) / timeScale))
            return true
        }
        let shortGap = 5
        return try follower.extend(first) { window in
            try Task.checkCancellation()
            var dots: [MovingDot] = [], read = 0
            for index in kept.indices {
                guard let now = kept[index], window.contains(now.time) else { continue }
                // Early on the ball leaves its place in five frames. Later it
                // crawls, so it is held against frames further off as well.
                let soon = now.time <= 110 * gone.frameTime
                if soon { read += 1 } else if index % 3 == 0 { read += 1 }
                if soon, index >= shortGap, index + shortGap < kept.count, let before = kept[index - shortGap], let after = kept[index + shortGap] {
                    dots += MovingDots.faint(before: before, now: now, after: after, frame: index, largest: 320, map: map)
                }
                if now.time > 40 * gone.frameTime, index % 3 == 0, index >= longGap, index + longGap / 2 < kept.count,
                   let before = kept[index - longGap], let after = kept[min(index + longGap, kept.count - 1)] {
                    dots += MovingDots.faint(before: before, now: now, after: after, frame: index, largest: 160, map: map)
                }
            }
            return (dots, read)
        }
    }

    private func tracer(_ track: BallFollower.Track, camera: FlightCamera, gone: Strike, timeScale: Double, golferHeight: Double?) -> ShotTracer {
        let flight = track.flight
        let fine = stride(from: 0, to: 0.4, by: 1.0 / 120), coarse = stride(from: 0.4, through: 8.5, by: 1.0 / 30)
        let times = Array(fine) + Array(coarse)
        let heights = flight.positions(at: times).map(\.y)
        let landing = times.indices.first { times[$0] > 0.05 && heights[$0] < 0 } ?? times.count - 1
        let seen = flight.picture(at: times.map { $0 + flight.strikeTime }, from: camera)
        return ShotTracer(
            strikeClipTime: gone.time + flight.strikeTime * timeScale,
            timeScale: timeScale,
            points: (0...landing).map { .init(time: times[$0], x: seen[$0].x / FlightCamera.width, y: seen[$0].y / FlightCamera.height) },
            seenUntil: (track.sightings.last?.time ?? 0) - flight.strikeTime,
            sightings: track.sightings.count,
            miss: track.miss,
            golferHeight: (golferHeight ?? 0.4 * FlightCamera.height) / FlightCamera.height
        )
    }

    // MARK: - Reading

    /// Hands over the clip's frames between two clip times, in order, until
    /// the handler returns false.
    private func frames(asset: AVAsset, track: AVAssetTrack, from start: Double, to end: Double, timing: inout Timing,
                        _ handle: (CVPixelBuffer, Double) throws -> Bool) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ReaderError.unreadable }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(start, 0), preferredTimescale: 6000),
                                       end: CMTime(seconds: end, preferredTimescale: 6000))
        guard reader.startReading() else { throw ReaderError.unreadable }
        defer { reader.cancelReading() }
        var more = true
        while more, !Task.isCancelled {
            more = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                timing.decodedFrames += 1
                return try handle(buffer, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            }
        }
        try Task.checkCancellation()
        if reader.status == .failed { throw ReaderError.unreadable }
    }
}

/// Finds the far edge of the range, where trees or sky turn into field: the
/// row at the lens's own height, near enough. Ported from detectSwings
/// `tracers/ball3d/horizon.py`.
nonisolated enum Horizon {
    static func row(in image: CGImage) -> Double? {
        let columns = 30, height = Int(FlightCamera.height)
        var pixels = [UInt8](repeating: 0, count: columns * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: columns, height: height, bitsPerComponent: 8,
                                          bytesPerRow: columns * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: height))
            return true
        }
        guard drawn else { return nil }
        let rows = Int(0.29 * Double(height))..<Int(0.56 * Double(height))
        var votes = [Double](repeating: 0, count: height)
        for column in 0..<columns {
            var totals = [SIMD3<Double>.zero]
            for row in 0..<height {
                let i = (row * columns + column) * 4
                totals.append(totals[row] + lab(pixels[i], pixels[i + 1], pixels[i + 2]))
            }
            func mean(_ from: Int, _ to: Int) -> SIMD3<Double> { (totals[to] - totals[from]) / Double(to - from) }
            var best = (score: 0.0, row: 0)
            for row in rows {
                let above = mean(row - 16, row - 2), below = mean(row + 2, row + 16), far = mean(row + 16, row + 90)
                // Brighter, greener and yellower below.
                let edge = (below.x - above.x) * 0.6 + (above.y - below.y) * 1.2 + (below.z - above.z)
                guard edge > 6 else { continue }
                let score = min(edge, 45) - 0.6 * simd_reduce_add(simd_abs(far - below))
                if score > best.score { best = (score, row) }
            }
            if best.score > 0 { votes[best.row] += min(1, best.score / 20) }
        }
        var strongest = (votes: 0.0, row: 0)
        for row in rows {
            var sum = 0.0
            for offset in -15...15 { sum += votes[row + offset] * exp(-Double(offset * offset) / 50) }
            if sum > strongest.votes { strongest = (sum, row) }
        }
        return strongest.votes > 0 ? Double(strongest.row) : nil
    }

    /// Lightness, green to red and blue to yellow, on OpenCV's 0-255 scale.
    private static func lab(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> SIMD3<Double> {
        func linear(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linear(red), g = linear(green), b = linear(blue)
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        let x = f((0.412453 * r + 0.357580 * g + 0.180423 * b) / 0.950456)
        let y = f(0.212671 * r + 0.715160 * g + 0.072169 * b)
        let z = f((0.019334 * r + 0.119193 * g + 0.950227 * b) / 1.088754)
        return SIMD3((116 * y - 16) * 255 / 100, 500 * (x - y), 200 * (y - z))
    }
}
