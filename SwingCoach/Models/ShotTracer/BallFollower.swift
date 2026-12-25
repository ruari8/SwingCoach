//
//  BallFollower.swift
//  SwingCoach
//
//  Picks the struck ball out of everything that moved, and follows it.
//
//  A ball leaving a known spot in a straight line runs along one ray of the
//  picture, and one over its distance from the spot is a straight line in
//  one over time. So any two dots and a guess at the strike say where every
//  other dot must be. `search` tries many pairs and keeps the lines most
//  frames agree with; `refine` puts them through the flight model;
//  `extend` carries on up the sky for as long as dots agree with the
//  flight. Ported from detectSwings `tracers/night/first.py` and `follow.py`.
//

import Foundation
import simd

nonisolated struct BallFollower {
    let camera: FlightCamera
    /// Metres from the lens to the ball, as well as it is known.
    let distance: Double
    /// One frame of the capture, seconds.
    let frameTime: Double

    /// Frames of `MovingDots.early` that `find` reads.
    static let earlyFrames = 44
    /// How far the distance could be out, as a share.
    private static let distanceSpread = 0.05

    /// The ball's size on the picture before it is hit, pixels.
    private var restingSize: Double { camera.focalLength * 0.0427 / distance }

    struct Track {
        var flight: BallFlight
        var sightings: [(time: Double, place: SIMD2<Double>)]
        /// Typical distance from the flight to the sightings, pixels.
        var miss: Double
        /// How far to believe it: about one per frame the ball was seen in.
        /// 93 clips told a wrong strike gave none over 6 in detectSwings.
        var worth: Double
    }

    private struct Line {
        var score: Double
        var far: Double, tau: Double, strike: Double, angle: Double
        var dots: [Int]
    }

    // MARK: - First frames

    /// `times` holds each frame's real time after the frame the ball was gone in.
    func find(_ dots: [MovingDot], times: [Double]) throws -> Track? {
        var best: Track?
        // Some clips are out of focus: look again for a bigger ball.
        for size in [restingSize, restingSize * 1.7] {
            if let best, best.worth > 9 { break }
            for line in try search(dots, times: times, size: size) {
                if let track = refine(line, dots: dots, size: size), track.worth > best?.worth ?? -.infinity { best = track }
            }
        }
        return best
    }

    private func search(_ all: [MovingDot], times: [Double], size: Double) throws -> [Line] {
        struct Candidate { var index: Int, s: Double, angle: Double, frame: Int, time: Double, across: Double, worth: Double, peak: Double }
        var byFrame: [Int: [SIMD2<Double>]] = [:]
        var usable: [(Int, Double, Double)] = []
        for (index, dot) in all.enumerated() {
            let x = dot.place.x - camera.ball.x, y = camera.ball.y - dot.place.y
            let s = hypot(x, y), angle = atan2(x, y)
            guard s > 18, abs(angle) < 1.62, dot.frame > 0, dot.isBright || dot.place.y < camera.levelRow + 15 else { continue }
            usable.append((index, s, angle))
            byFrame[dot.frame, default: []].append(dot.place)
        }
        guard usable.count >= 4 else { return [] }
        var dots: [Candidate] = []
        for (index, s, angle) in usable {
            let dot = all[index]
            var crowd = -1
            for other in byFrame[dot.frame] ?? [] where simd_reduce_max(simd_abs(other - dot.place)) < 50 { crowd += 1 }
            // A dot among many others says little.
            let chance: Double = (Double(crowd) + 0.02) / 1e4 * 3.14 * 9
            let least = s < 250 ? 0.8 : 0.05
            let rare = min(max(-log(chance), least), 4)
            dots.append(Candidate(index: index, s: s, angle: angle, frame: dot.frame, time: dot.time, across: dot.across,
                                  worth: rare * min(dot.peak / 20, 1), peak: dot.peak))
        }
        dots.sort { $0.angle < $1.angle }

        // Pairs along one ray, the later one further out.
        let brightest = Set(dots.indices.sorted { dots[$0].peak > dots[$1].peak }.prefix(1500))
        var pairs: [(a: Int, b: Int)] = []
        for a in dots.indices where dots[a].frame <= 26 && brightest.contains(a) {
            let near = 1.5 / dots[a].s + 0.02
            func consider(_ b: Int) {
                let (p, q) = (dots[a], dots[b])
                if q.frame > p.frame + 1, q.frame <= p.frame + 14, q.s > p.s * 1.08, brightest.contains(b) { pairs.append((a, b)) }
            }
            var b = a + 1
            while b < dots.count, dots[b].angle - dots[a].angle < near { consider(b); b += 1 }
            b = a - 1
            while b >= 0, dots[a].angle - dots[b].angle < near { consider(b); b -= 1 }
        }
        let most = 6000
        if pairs.count > most {
            // The likelier a pair, the likelier it is kept. The same clip
            // always draws the same ones.
            var random = SplitMix(state: 0x5357)
            var keyed: [(key: Double, pair: (a: Int, b: Int))] = []
            for pair in pairs {
                let weight = dots[pair.a].worth * dots[pair.b].worth + 0.02
                keyed.append((log(random.unit()) / weight, pair))
            }
            keyed.sort { $0.key > $1.key }
            pairs = keyed.prefix(most).map { $0.pair }
        }

        // Dots near the tee can sit well off the ray; the rest only just.
        let nearTee = dots.indices.filter { dots[$0].s < 100 }
        let away = dots.indices.filter { dots[$0].s >= 100 }
        let awayAngles = away.map { dots[$0].angle }
        let widest = 2.5 + 18 * (times[min(Self.earlyFrames, times.count) - 1])
        func firstAway(from angle: Double) -> Int {
            var low = 0, high = awayAngles.count
            while low < high {
                let middle = (low + high) / 2
                if awayAngles[middle] < angle { low = middle + 1 } else { high = middle }
            }
            return low
        }

        var best: [Int: (score: Double, a: Double, b: Double, strike: Double, pair: Int)] = [:]
        var seen = [Double](repeating: 0, count: Self.earlyFrames)

        func agrees(_ i: Int, a: Double, b: Double, strike: Double, tau: Double, ray: Double) -> Bool {
            let dot = dots[i], since = dot.time - strike
            guard since > 0.002 else { return false }
            let tolerance = 2.5 + 18 * dot.time
            guard abs(dot.angle - ray) * dot.s < tolerance, abs(1 / (a + b / since) - dot.s) < tolerance else { return false }
            let wide = 1 + size * tau / (tau + since)
            return dot.across < 1.75 * wide + 1 && dot.across > 0.45 * wide - 0.5
        }

        for halfFrames in -12...6 {
            try Task.checkCancellation()
            // Half a frame apart round the strike, whole frames further off.
            let offset = Double(halfFrames) / 2
            if offset < -2.5 && offset != offset.rounded() { continue }
            let strike = offset * frameTime
            let late = 1.5 * max(0, abs(offset + 1) - 1.5)
            for (number, pair) in pairs.enumerated() {
                let p = dots[pair.a], q = dots[pair.b]
                let ta = p.time - strike, tb = q.time - strike
                guard ta > 0.002 else { continue }
                let b = (1 / p.s - 1 / q.s) / (1 / ta - 1 / tb), a = 1 / q.s - b / tb
                guard a > 1.0 / 4000, a < 1.0 / 60 else { continue }
                let tau = b / a
                guard tau > 0.03, tau < 0.5 else { continue }
                let ray = Self.ray(p.angle, p.s, q.angle, q.s)
                var touched: [Int] = []
                func count(_ i: Int) {
                    guard agrees(i, a: a, b: b, strike: strike, tau: tau, ray: ray) else { return }
                    if seen[dots[i].frame] == 0 { touched.append(dots[i].frame) }
                    seen[dots[i].frame] = max(seen[dots[i].frame], dots[i].worth)
                }
                for i in nearTee { count(i) }
                var j = firstAway(from: ray - widest / 100)
                while j < away.count, awayAngles[j] < ray + widest / 100 { count(away[j]); j += 1 }
                var score = -late
                for frame in touched { score += seen[frame]; seen[frame] = 0 }
                // The best line in every six degrees.
                let sector = Int((p.angle * 180 / .pi / 6).rounded(.down))
                if score > best[sector]?.score ?? 8 { best[sector] = (score, a, b, strike, number) }
            }
        }

        return best.sorted { ($0.value.score, $1.key) > ($1.value.score, $0.key) }.prefix(6).map { _, line in
            let p = dots[pairs[line.pair].a], q = dots[pairs[line.pair].b]
            let ray = Self.ray(p.angle, p.s, q.angle, q.s)
            var nearest: [Int: (miss: Double, index: Int)] = [:]
            for i in dots.indices where agrees(i, a: line.a, b: line.b, strike: line.strike, tau: line.b / line.a, ray: ray) {
                let miss = abs(1 / (line.a + line.b / max(dots[i].time - line.strike, 1e-4)) - dots[i].s)
                if miss < nearest[dots[i].frame]?.miss ?? .infinity { nearest[dots[i].frame] = (miss, i) }
            }
            let kept = nearest.sorted { $0.key < $1.key }.map(\.value.index)
            let angles = kept.map { dots[$0].angle }.sorted()
            return Line(score: line.score, far: 1 / line.a, tau: line.b / line.a, strike: line.strike,
                        angle: angles.isEmpty ? ray : angles[angles.count / 2], dots: kept.map { dots[$0].index })
        }
    }

    /// The ray through two dots, the further one counting for more.
    private static func ray(_ angle: Double, _ s: Double, _ otherAngle: Double, _ otherS: Double) -> Double {
        let sum: Double = angle * s + otherAngle * otherS
        return sum / (s + otherS)
    }

    /// The same sightings through the flight model, then every dot that
    /// agrees with it, near the tee as well as far away.
    private func refine(_ line: Line, dots: [MovingDot], size: Double) -> Track? {
        guard line.dots.count >= 3 else { return nil }
        let end = camera.ball + line.far * SIMD2(sin(line.angle), -cos(line.angle))
        let side = atan((end.x - FlightCamera.width / 2) / camera.focalLength)
        let up = atan((camera.levelRow - end.y) / camera.focalLength * cos(side))
        let speed = distance / line.tau / max(cos(up) * cos(side), 0.3)
        let usual: [Double] = [log(min(max(speed, 6), 85)), up, side, log(400.0), 0, log(distance), -line.strike]
        let spread = [0.6, 0.5, 0.6, 0.5, 0.2, 0.012, 0.008]
        var flight = BallFlight(values: usual)
        var used = line.dots
        let times = dots.map(\.time)
        var miss = 0.0
        for tolerance in [11.0, 8, 6, 5, 4] {
            flight = BallFlight.solve(times: used.map { dots[$0].time }, points: used.map { dots[$0].place }, camera: camera,
                                      from: flight, usual: usual, spread: spread).flight
            let seen = flight.picture(at: times, from: camera), tau = distance / flight.speed
            var nearest: [Int: (miss: Double, index: Int)] = [:]
            for i in dots.indices {
                let since = times[i] - flight.strikeTime, off = simd_length(seen[i] - dots[i].place)
                let wide: Double = 1 + size * tau / (tau + max(since, 0))
                let across = dots[i].across
                guard off < tolerance, since > 0.002, across < 1.8 * wide + 1.5, across > 0.4 * wide - 0.5 else { continue }
                if let other = nearest[dots[i].frame], other.miss <= off { continue }
                nearest[dots[i].frame] = (off, i)
            }
            guard nearest.count >= 4 else { return nil }
            let kept = nearest.sorted { $0.key < $1.key }.map(\.value)
            used = kept.map(\.index)
            miss = (kept.reduce(0) { $0 + $1.miss * $1.miss } / Double(kept.count)).squareRoot()
        }
        let frames = used.map { Double(dots[$0].frame) }, first = flight.strikeTime / frameTime
        let solid = Double(used.count) / (frames.last! - max(first, 0) + 1)
        // Less for a ball first seen late, a rough fit, or a strike that is
        // frames from where the ball vanished.
        var worth: Double = Double(used.count) * min(1, solid * 1.2)
        worth -= 0.6 * (frames[0] - first)
        worth -= 2 * max(0, miss - 1.5)
        worth -= 0.8 * max(0, abs(flight.values[6] / frameTime - 1) - 3)
        return Track(flight: flight, sightings: used.map { (dots[$0].time, dots[$0].place) }, miss: miss, worth: worth)
    }

    // MARK: - Up the sky

    /// Seconds after the strike the ball is looked for.
    static let longest = 0.85

    /// What spin to expect: a phone can't see it. Fast low flights are the
    /// driver's.
    private static func usualSpin(_ flight: BallFlight) -> (rpm: Double, spread: Double) {
        let fast = min(max((flight.speed * 2.237 - 120) / 20, 0), 1), low = min(max((0.42 - flight.launch) / 0.1, 0), 1)
        return (5000 + (2600 - 5000) * fast * low, 0.35)
    }

    /// Follows the ball from its first frames. `faint` gives the dots seen
    /// between two times, and `frames` how many frames were read there.
    func extend(_ track: Track, faint: (ClosedRange<Double>) throws -> (dots: [MovingDot], frames: Int)) rethrows -> Track {
        let (rpm, spinSpread) = Self.usualSpin(track.flight)
        let usual = [log(130 / 2.237), 0.32, 0, log(rpm / 9.55), 0, log(distance), track.flight.values[6]]
        let spread = [0.6, 0.5, 0.7, spinSpread, 0.2, Self.distanceSpread, 0.02]
        var used = track.sightings
        func fit(_ sightings: [(time: Double, place: SIMD2<Double>)], from flight: BallFlight, iterations: Int = 12) -> (BallFlight.Fit, [Double]) {
            let fit = BallFlight.solve(times: sightings.map(\.time), points: sightings.map(\.place), camera: camera,
                                       from: flight, usual: usual, spread: spread, iterations: iterations)
            return (fit, misses(sightings, fit.flight))
        }
        var (current, missed) = fit(used, from: track.flight)
        var low = used.last?.time ?? 0, empty = 0.0
        while low < Self.longest, empty < 0.3 {
            let step = low < 0.5 ? 0.05 : 0.08
            let high = low + step
            let read = try faint((low + 1e-6)...high)
            defer { low = high }
            let seen = current.flight.picture(at: read.dots.map(\.time), from: camera)
            let spreads = BallFlight.pictureSpread(of: current, at: read.dots.map(\.time), from: camera)
            let near = read.dots.indices.filter {
                simd_length(seen[$0] - read.dots[$0].place) < min(4 + 4 * spreads[$0], 60)
            }.sorted { simd_length(seen[$0] - read.dots[$0].place) < simd_length(seen[$1] - read.dots[$1].place) }
            guard near.count >= 4 else { empty += step; continue }
            // The offset from the flight that most dots share.
            let typical = near.reduce(0) { $0 + spreads[$1] } / Double(near.count)
            var best: (score: Double, dots: [Int])?
            for i in near.prefix(12) {
                let offset = read.dots[i].place - seen[i]
                let shared = near.filter { simd_length(seen[$0] + offset - read.dots[$0].place) < 2.5 }
                let score = Double(Set(shared.map { read.dots[$0].frame }).count) - 0.15 * simd_length(offset) / (1 + typical)
                if score > best?.score ?? -.infinity { best = (score, shared) }
            }
            var frames: Set<Int> = []
            let found = (best?.dots ?? []).filter { frames.insert(read.dots[$0].frame).inserted }
                .sorted { read.dots[$0].frame < read.dots[$1].frame }
                .map { (time: read.dots[$0].time, place: read.dots[$0].place) }
            guard Double(found.count) >= max(4, 0.45 * Double(read.frames)) else { empty += step; continue }
            let together = used + found
            let (longer, longerMissed) = fit(together, from: current.flight)
            let before = Self.median(missed), old = Self.median(Array(longerMissed.prefix(used.count)))
            if Self.median(Array(longerMissed.suffix(found.count))) < 2.2, old < before + 0.7 {
                used = zip(together, longerMissed).filter { $0.1 < 5 }.map(\.0)
                current = longer
                missed = misses(used, current.flight)
                empty = 0
            } else {
                empty += step
            }
        }
        (current, missed) = fit(used, from: current.flight, iterations: 20)
        used = zip(used, missed).filter { $0.1 < 4 }.map(\.0)
        guard used.count >= 4 else { return track }
        (current, missed) = fit(used, from: current.flight, iterations: 20)
        let miss = (missed.reduce(0) { $0 + $1 * $1 } / Double(missed.count)).squareRoot()
        return Track(flight: current.flight, sightings: used, miss: miss, worth: track.worth)
    }

    private func misses(_ sightings: [(time: Double, place: SIMD2<Double>)], _ flight: BallFlight) -> [Double] {
        zip(flight.picture(at: sightings.map(\.time), from: camera), sightings).map { simd_length($0 - $1.place) }
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

/// A small fixed-seed random source, so a clip always gives the same line.
private nonisolated struct SplitMix {
    var state: UInt64

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (Double((z ^ (z >> 31)) >> 11) + 0.5) / Double(1 << 53)
    }
}
