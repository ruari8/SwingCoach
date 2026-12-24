import simd
import XCTest
@testable import SwingCoach

final class ShotTracerTests: XCTestCase {
    private let camera = FlightCamera(focalLength: 1354.55, levelRow: 870, ball: SIMD2(735, 1384))
    /// 150 mph, 14 degrees up, 3 degrees left, struck 2 ms before the frame
    /// the ball was gone in.
    private let drive = BallFlight(values: [log(150 / 2.237), 0.244, -0.052, log(2600 / 9.55), 0.05, log(3.4), 0.002])
    private let frame = 1.0 / 240

    private func dot(_ frameNumber: Int, _ place: SIMD2<Double>, across: Double = 6, peak: Double = 40) -> MovingDot {
        MovingDot(frame: frameNumber, time: Double(frameNumber) * frame, place: place, area: 20, peak: peak, across: across, isBright: true)
    }

    private func ball(_ frameNumber: Int) -> SIMD2<Double> {
        drive.picture(at: [Double(frameNumber) * frame], from: camera)[0]
    }

    func testTheBallStartsOnItsSpotAndComesDownFarAway() {
        let start = drive.picture(at: [drive.strikeTime], from: camera)[0]
        XCTAssertLessThan(simd_length(start - camera.ball), 0.01)
        let path = drive.positions(at: Array(stride(from: 0, through: 8, by: 0.1)))
        let landing = path.dropFirst(5).first { $0.y < 0 }
        XCTAssertNotNil(landing)
        // A 150 mph range-ball drive: about 200 yards.
        XCTAssertEqual(landing!.z, 190, accuracy: 30)
        XCTAssertLessThan(landing!.x, 0, "it started left")
    }

    func testAPicturePointGoesOutToTheRangeAndBackAgain() {
        // A tilted phone: the far edge of the range is well off the middle.
        let tilted = FlightCamera(focalLength: 1354.55, levelRow: 700, ball: SIMD2(735, 1384))
        let shoulder = SIMD2(600.0, 760.0), distance = 3.4
        let point = (tilted.ray(shoulder) - tilted.ray(tilted.ball)) * distance
        XCTAssertLessThan(simd_length(tilted.project([point], distance: distance)[0] - shoulder), 1e-6)
        // The level row is at the lens's own height.
        XCTAssertEqual(tilted.ray(SIMD2(540, 700)).y, 0, accuracy: 1e-9)
    }

    func testFitFindsTheFlightFromItsSightings() {
        let frames = Array(2...60)
        let fit = BallFlight.solve(times: frames.map { Double($0) * frame }, points: frames.map(ball), camera: camera,
                                   from: BallFlight(values: [log(50), 0.3, 0, log(400), 0, log(3.4), 0]),
                                   usual: [log(60), 0.3, 0, log(300), 0, log(3.4), 0], spread: [0.6, 0.5, 0.6, 0.5, 0.2, 0.012, 0.008],
                                   iterations: 30)
        XCTAssertEqual(fit.flight.speed, drive.speed, accuracy: 1.5)
        XCTAssertEqual(fit.flight.launch, drive.launch, accuracy: 0.01)
        XCTAssertEqual(fit.flight.values[2], drive.values[2], accuracy: 0.01)
    }

    func testFollowerPicksTheBallOutOfClutterAndFollowsIt() throws {
        let follower = BallFollower(camera: camera, distance: 3.4, frameTime: frame)
        var random = SystemRandomNumberGenerator()
        func clutter(_ frameNumber: Int, count: Int) -> [MovingDot] {
            (0..<count).map { _ in
                dot(frameNumber, SIMD2(.random(in: 100...980, using: &random), .random(in: 300...1300, using: &random)),
                    across: .random(in: 2...14, using: &random), peak: .random(in: 10...60, using: &random))
            }
        }
        let size = 1354.55 * 0.0427 / 3.4
        func across(_ frameNumber: Int) -> Double {
            let tau = 3.4 / drive.speed
            return 1 + size * tau / (tau + Double(frameNumber) * frame)
        }
        let dots = (1..<44).flatMap { [dot($0, ball($0), across: across($0))] + clutter($0, count: 12) }
        let first = try XCTUnwrap(try follower.find(dots, times: (0..<49).map { Double($0) * frame }))
        XCTAssertGreaterThan(first.worth, 6)
        let track = follower.extend(first) { window in
            let frames = (45...200).filter { window.contains(Double($0) * frame) }
            return (frames.flatMap { [dot($0, ball($0))] + clutter($0, count: 12) }, frames.count)
        }
        XCTAssertGreaterThan(track.sightings.last!.time, 0.7)
        let check = Array(stride(from: 0.1, through: 3, by: 0.1))
        for (a, b) in zip(track.flight.picture(at: check, from: camera), drive.picture(at: check, from: camera)) {
            XCTAssertLessThan(simd_length(a - b), 12)
        }
    }

    func testClutterAloneGivesNoLine() throws {
        let follower = BallFollower(camera: camera, distance: 3.4, frameTime: frame)
        // Leaves: the same small places flickering in every frame.
        var dots: [MovingDot] = []
        for number in 1..<44 {
            for leaf in 0..<30 {
                let place = SIMD2(200 + Double(leaf * 22), 700 + Double((leaf * 7 + number) % 9))
                dots.append(dot(number, place, across: 3, peak: 15))
            }
        }
        XCTAssertLessThan(try follower.find(dots, times: (0..<49).map { Double($0) * frame })?.worth ?? 0, 6)
    }

    // MARK: - Drawing

    private var tracer: ShotTracer {
        ShotTracer(strikeClipTime: 16, timeScale: 8, points: (0...50).map { .init(time: Double($0) / 10, x: 0.5, y: 0.5) },
                   seenUntil: 0.4, sightings: 80)
    }

    func testLineStaysOnTheBallWhileItWasSeenThenRunsAheadToFinishBeforeTheClip() {
        XCTAssertLessThan(tracer.drawnTime(at: 15.9, clipEnd: 23.2), 0, "nothing before the strike")
        XCTAssertEqual(tracer.drawnTime(at: 16 + 8 * 0.3, clipEnd: 23.2), 0.3, accuracy: 1e-9)
        XCTAssertEqual(tracer.drawnTime(at: 23.2, clipEnd: 23.2), 5, accuracy: 1e-9)
        var last = 0.0
        var lastStep = 0.05 / 8
        for clipTime in stride(from: 16.0, through: 23.2, by: 0.05) {
            let drawn = tracer.drawnTime(at: clipTime, clipEnd: 23.2)
            XCTAssertGreaterThanOrEqual(drawn, last)
            // No jump where the seen part ends: the pace only ever builds up.
            if clipTime > 16 { XCTAssertLessThan(drawn - last - lastStep, 0.01) }
            if clipTime > 16 { lastStep = drawn - last }
            last = drawn
        }
    }

    func testAClipThatEndsWhileTheBallIsStillSeenDrawsOnlyThatFar() {
        XCTAssertEqual(tracer.drawnTime(at: 18.4, clipEnd: 18.4), 0.3, accuracy: 1e-9)
    }

    func testTracerSurvivesSavingAndLoading() throws {
        let data = try JSONEncoder().encode(tracer)
        XCTAssertEqual(try JSONDecoder().decode(ShotTracer.self, from: data), tracer)
    }

    // MARK: - Turns

    func testTracersWaitForAutoCoachingAndACoolPhone() {
        let (a, b) = (UUID(), UUID())
        func next(watched: UUID? = nil, recording: Bool = false, coaching: Set<UUID> = [], reading: Bool = false,
                  heat: ProcessInfo.ThermalState = .nominal) -> UUID? {
            ShotTracerStore.next(in: [a, b], watched: watched, autoIsRecording: recording, coaching: coaching,
                                 coachingIsReading: reading, thermalState: heat)
        }
        XCTAssertEqual(next(), a)
        XCTAssertNil(next(watched: a, recording: true), "never while Auto records")
        XCTAssertNil(next(coaching: [UUID()]), "coaching first")
        XCTAssertEqual(next(watched: b, coaching: [UUID()]), b, "the swing on screen goes between two coaching reads")
        XCTAssertNil(next(watched: b, coaching: [UUID()], reading: true), "but never beside one")
        XCTAssertNil(next(watched: b, coaching: [b]), "but its own coaching comes first")
        XCTAssertNil(next(heat: .serious))
        XCTAssertEqual(next(watched: b, heat: .serious), b)
        XCTAssertNil(next(watched: b, heat: .critical))
    }

    func testTracerIsOnUnlessTurnedOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "shot-tracer-tests"))
        defaults.removePersistentDomain(forName: "shot-tracer-tests")
        XCTAssertTrue(ShotTracerStore.isOn(in: defaults))
        defaults.set(false, forKey: ExperimentalSettingKey.shotTracer)
        XCTAssertFalse(ShotTracerStore.isOn(in: defaults))
    }
}
