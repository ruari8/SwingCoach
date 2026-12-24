//
//  BallFlight.swift
//  SwingCoach
//
//  Golf ball flight as the phone sees it from behind the golfer: drag, lift
//  from spin and gravity, projected through the camera. `solve` finds the
//  flight that passes through the ball's sightings. Ported from detectSwings
//  `tracers/ball3d/phys.py` and `tracers/night/flight.py`; the drag and lift
//  were fitted there to range-ball flights filmed to the ground.
//

import Foundation
import simd

/// Where the phone stood and how it sees, for a 1080 x 1920 upright frame.
nonisolated struct FlightCamera: Equatable {
    static let width = 1080.0
    static let height = 1920.0

    /// Focal length in pixels of the upright frame.
    var focalLength: Double
    /// The picture row at the lens's own height: where flat ground would end.
    var levelRow: Double
    /// The resting ball.
    var ball: SIMD2<Double>

    private var tilt: Double { atan((Self.height / 2 - levelRow) / focalLength) }

    /// The resting ball's place in metres (right, up, away from the lens)
    /// when it lies `distance` in front.
    private func rest(distance: Double) -> SIMD3<Double> {
        ray(ball) * distance
    }

    /// Where a picture point lies (right, up, away from the lens) for each
    /// metre of level distance.
    func ray(_ place: SIMD2<Double>) -> SIMD3<Double> {
        let x = (place.x - Self.width / 2) / focalLength, y = (Self.height / 2 - place.y) / focalLength
        let c = cos(tilt), s = sin(tilt)
        let ray = SIMD3(x, y * c - s, c + y * s)
        return ray / ray.z
    }

    /// Pictures points given in metres from the resting ball.
    func project(_ points: [SIMD3<Double>], distance: Double) -> [SIMD2<Double>] {
        let start = rest(distance: distance), c = cos(tilt), s = sin(tilt)
        return points.map { point in
            let p = point + start
            let depth = max(p.z * c - p.y * s, 0.1), up = p.y * c + p.z * s
            return SIMD2(Self.width / 2 + focalLength * p.x / depth, Self.height / 2 - focalLength * up / depth)
        }
    }
}

nonisolated struct BallFlight: Equatable {
    /// ln speed (m/s), launch, start line, ln spin (rad/s), spin tilt,
    /// ln distance to the ball (m), strike time shift (s). Angles in radians.
    static let count = 7
    var values: [Double]

    var speed: Double { exp(values[0]) }
    var launch: Double { values[1] }
    var distance: Double { exp(values[5]) }
    /// The strike, on the clock the sightings use.
    var strikeTime: Double { -values[6] }

    static let lowest = [1.5, -0.35, -1.35, 3.5, -1.6, 0.6, -0.08]
    static let highest = [4.6, 1.3, 1.35, 7.4, 1.6, 1.7, 0.08]
    private static let nudge = [1e-3, 1e-3, 1e-3, 1e-2, 1e-2, 1e-3, 1e-4]

    // MARK: - Flight

    private static let fineStep = 1.0 / 120, coarseStep = 1.0 / 30, fineSteps = 36
    private static let longest = 8.5

    private static func time(_ index: Int) -> Double {
        index <= fineSteps ? Double(index) * fineStep : Double(fineSteps) * fineStep + Double(index - fineSteps) * coarseStep
    }

    /// Positions in metres from the resting ball (right, up, away), at
    /// `times` seconds after the strike.
    func positions(at times: [Double]) -> [SIMD3<Double>] {
        let end = min((times.max() ?? 0) + 0.1, Self.longest)
        let speed = self.speed, spin = exp(values[3]), tilt = values[4]
        var velocity = speed * SIMD3(cos(values[1]) * sin(values[2]), sin(values[1]), cos(values[1]) * cos(values[2]))
        let cosTilt = cos(tilt), sinTilt = sin(tilt)
        func acceleration(_ v: SIMD3<Double>, _ t: Double) -> SIMD3<Double> {
            let s = max(simd_length(v), 1e-6), u = v / s
            let spinRatio = min(0.02135 * spin * exp(-t / 25) / s, 0.4)
            let drag = 0.2758 + 0.5083 * spinRatio, lift = 2.4681 * spinRatio - 4.5994 * spinRatio * spinRatio
            var right = SIMD3(u.z, 0, -u.x)
            right /= simd_length(right) + 1e-9
            var up = simd_cross(u, right)
            if up.y < 0 { up = -up }
            return 0.0187 * s * s * (-drag * u + lift * (up * cosTilt + right * sinTilt)) + SIMD3(0, -9.81, 0)
        }
        var path = [SIMD3<Double>.zero], position = SIMD3<Double>.zero, index = 0
        while Self.time(index) < end {
            let t = Self.time(index), step = Self.time(index + 1) - t
            let middle = velocity + acceleration(velocity, t) * step / 2
            position += middle * step
            velocity += acceleration(middle, t + step / 2) * step
            path.append(position)
            index += 1
        }
        return times.map { time in
            let t = max(time, 0)
            let fineEnd = Double(Self.fineSteps) * Self.fineStep
            let place = t <= fineEnd ? t / Self.fineStep : Double(Self.fineSteps) + (t - fineEnd) / Self.coarseStep
            let low = min(Int(place), path.count - 1), high = min(low + 1, path.count - 1)
            return path[low] + (path[high] - path[low]) * min(place - Double(low), 1)
        }
    }

    /// Where the camera sees the ball at `times` on the sightings' clock.
    func picture(at times: [Double], from camera: FlightCamera) -> [SIMD2<Double>] {
        camera.project(positions(at: times.map { max($0 + values[6], 0) }), distance: distance)
    }

    // MARK: - Fit

    struct Fit {
        var flight: BallFlight
        /// How far each number could be out, as a 7 x 7 covariance.
        var covariance: [[Double]]
        var cost: Double
    }

    /// Robust Gauss-Newton with a prior: `usual` and how loosely it holds.
    static func solve(times: [Double], points: [SIMD2<Double>], camera: FlightCamera, from start: BallFlight,
                      usual: [Double], spread: [Double], iterations: Int = 12, pixelNoise: Double = 1.5) -> Fit {
        let hold = spread.map { 1 / ($0 * $0) }
        var q = zip(start.values.indices, start.values).map { min(max($1, lowest[$0]), highest[$0]) }
        var damping = 1e-2
        var best: (cost: Double, q: [Double], a: [[Double]], g: [Double])?
        for _ in 0..<iterations {
            let seen = BallFlight(values: q).picture(at: times, from: camera)
            var cost = 0.0, weights = [Double](repeating: 0, count: times.count)
            for i in times.indices {
                let miss = simd_length(seen[i] - points[i]) / pixelNoise
                cost += log1p(miss * miss / 4) * 4
                weights[i] = 1 / (1 + miss * miss / 4)
            }
            for k in 0..<count { cost += (q[k] - usual[k]) * (q[k] - usual[k]) * hold[k] }
            if best == nil || cost < best!.cost {
                let settled = best.map { $0.cost - cost < 1e-3 } ?? false
                let slopes: [[SIMD2<Double>]] = (0..<count).map { k in
                    var moved = q
                    moved[k] += nudge[k]
                    let there = BallFlight(values: moved).picture(at: times, from: camera)
                    return zip(there, seen).map { ($0 - $1) / (nudge[k] * pixelNoise) }
                }
                var a = [[Double]](repeating: [Double](repeating: 0, count: count), count: count)
                var g = [Double](repeating: 0, count: count)
                for k in 0..<count {
                    for i in times.indices { g[k] += weights[i] * simd_dot(slopes[k][i], (seen[i] - points[i]) / pixelNoise) }
                    g[k] += hold[k] * (q[k] - usual[k])
                    for l in k..<count {
                        var sum = 0.0
                        for i in times.indices { sum += weights[i] * simd_dot(slopes[k][i], slopes[l][i]) }
                        a[k][l] = sum
                        a[l][k] = sum
                    }
                    a[k][k] += hold[k]
                }
                best = (cost, q, a, g)
                damping *= 0.3
                if settled { break }
            } else {
                damping *= 6
            }
            guard let best else { break }
            var damped = best.a
            for k in 0..<count { damped[k][k] *= 1 + damping }
            guard let step = linearSolve(damped, [best.g].transposed())?.map({ $0[0] }) else { break }
            q = (0..<count).map { min(max(best.q[$0] - min(max(step[$0], -0.4), 0.4), lowest[$0]), highest[$0]) }
        }
        let found = best!
        let identity = (0..<count).map { row in (0..<count).map { $0 == row ? 1.0 : 0 } }
        return Fit(flight: BallFlight(values: found.q),
                   covariance: linearSolve(found.a, identity) ?? identity, cost: found.cost)
    }

    /// How far each picture point could be out, pixels, from a fit's covariance.
    static func pictureSpread(of fit: Fit, at times: [Double], from camera: FlightCamera) -> [Double] {
        let seen = fit.flight.picture(at: times, from: camera)
        let slopes: [[SIMD2<Double>]] = (0..<count).map { k in
            var moved = fit.flight
            moved.values[k] += nudge[k]
            return zip(moved.picture(at: times, from: camera), seen).map { ($0 - $1) / nudge[k] }
        }
        return times.indices.map { i in
            var sum = 0.0
            for k in 0..<count { for l in 0..<count { sum += fit.covariance[k][l] * simd_dot(slopes[k][i], slopes[l][i]) } }
            return max(sum, 0).squareRoot()
        }
    }

    /// Solves a x = b for each column of b.
    private static func linearSolve(_ a: [[Double]], _ b: [[Double]]) -> [[Double]]? {
        let n = a.count
        var m = zip(a, b).map { $0 + $1 }
        for column in 0..<n {
            guard let pivot = (column..<n).max(by: { abs(m[$0][column]) < abs(m[$1][column]) }), abs(m[pivot][column]) > 1e-300
            else { return nil }
            m.swapAt(column, pivot)
            let lead = m[column][column]
            for j in column..<m[column].count { m[column][j] /= lead }
            for row in 0..<n where row != column {
                let factor = m[row][column]
                guard factor != 0 else { continue }
                for j in column..<m[row].count { m[row][j] -= factor * m[column][j] }
            }
        }
        return m.map { Array($0[n...]) }
    }
}

private nonisolated extension Array where Element == [Double] {
    func transposed() -> [[Double]] {
        guard let first else { return [] }
        return first.indices.map { column in map { $0[column] } }
    }
}
