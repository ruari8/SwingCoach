//
//  MovingDots.swift
//  SwingCoach
//
//  Finds small things that are in one frame and in neither the frame
//  before nor the frame after: a ball in flight, among leaves, legs and
//  noise. Brightness only. Works on the frame as the sensor stored it and
//  reports places on the upright picture.
//

import Accelerate
import CoreGraphics
import CoreVideo
import simd

/// Turns places on the stored frame into places on the upright picture.
nonisolated struct UprightMap: Sendable {
    let transform: CGAffineTransform

    func upright(_ x: Double, _ y: Double) -> SIMD2<Double> {
        let p = CGPoint(x: x + 0.5, y: y + 0.5).applying(transform)
        return SIMD2(Double(p.x) - 0.5, Double(p.y) - 0.5)
    }

    func stored(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let q = CGPoint(x: p.x + 0.5, y: p.y + 0.5).applying(transform.inverted())
        return SIMD2(Double(q.x) - 0.5, Double(q.y) - 0.5)
    }

    /// Which way one step along a stored row points on the upright picture.
    var alongRow: SIMD2<Double> { SIMD2(Double(transform.a), Double(transform.b)) }
    var downColumn: SIMD2<Double> { SIMD2(Double(transform.c), Double(transform.d)) }
}

/// Part of a frame's brightness, lightly blurred.
nonisolated final class BrightnessFrame: @unchecked Sendable {
    let left: Int, top: Int, width: Int, height: Int
    /// Real seconds after the frame the flight is timed from.
    let time: Double
    fileprivate let bytes: UnsafeMutablePointer<UInt8>

    /// `part` is in the stored frame's pixels; nil takes all of it.
    init?(_ buffer: CVPixelBuffer, part: CGRect? = nil, time: Double) {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0))
        let area = (part ?? whole).integral.intersection(whole)
        guard area.width >= 8, area.height >= 8 else { return nil }
        (left, top, width, height) = (Int(area.minX), Int(area.minY), Int(area.width), Int(area.height))
        self.time = time
        bytes = .allocate(capacity: width * height)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var source = vImage_Buffer(data: base + top * stride + left, height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: stride)
        var target = vImage_Buffer(data: bytes, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
        let kernel: [Int16] = [1, 2, 1, 2, 4, 2, 1, 2, 1]
        vImageConvolve_Planar8(&source, &target, nil, 0, 0, kernel, 3, 3, 16, 0, vImage_Flags(kvImageEdgeExtend))
    }

    deinit { bytes.deallocate() }
}

/// One small moving thing, on the upright picture.
nonisolated struct MovingDot: Equatable {
    var frame: Int
    var time: Double
    var place: SIMD2<Double>
    var area: Int
    /// The most it stands out from the frames either side.
    var peak: Double
    /// Its size across the line from the ball, as a disc's diameter.
    var across: Double
    /// Brighter than what is behind it, not darker.
    var isBright: Bool
}

nonisolated enum MovingDots {
    private struct Run {
        var row: Int, start: Int, end: Int, label: Int
    }

    private struct Patch {
        var area = 0
        var minX = Int.max, maxX = 0, minY = Int.max, maxY = 0
        var peak: Float = 0
        var sum = 0.0, sumX = 0.0, sumY = 0.0
        var plainX = 0.0, plainY = 0.0
        var runs: [Run] = []
    }

    /// The ball's first frames: anywhere on the frame, bright and dark things
    /// kept apart, weighed by how much they stand out.
    static func early(before: BrightnessFrame, now: BrightnessFrame, after: BrightnessFrame, frame: Int,
                      ball: SIMD2<Double>, map: UprightMap) -> [MovingDot] {
        var found: [MovingDot] = []
        let differences = Differences(before: before, now: now, after: after)
        for bright in [true, false] {
            let values = bright ? differences.brighter : differences.darker
            for patch in patches(values, width: now.width, height: now.height, over: 9)
            where patch.area >= 6 && patch.area < 1600 && patch.maxX - patch.minX < 89 && patch.maxY - patch.minY < 89 {
                let x = patch.sumX / patch.sum, y = patch.sumY / patch.sum
                let place = map.upright(x + Double(now.left), y + Double(now.top))
                var ray = place - ball
                ray /= simd_length(ray) + 1e-6
                // Distance from the line, along a stored row and down a column.
                let side = SIMD2(-ray.y, ray.x)
                let perX = simd_dot(map.alongRow, side), perY = simd_dot(map.downColumn, side)
                var spread = 0.0
                for run in patch.runs {
                    for column in run.start..<run.end {
                        let offset = (Double(column) - x) * perX + (Double(run.row) - y) * perY
                        spread += offset * offset
                    }
                }
                found.append(MovingDot(frame: frame, time: now.time, place: place, area: patch.area, peak: Double(patch.peak),
                                       across: 4 * (spread / Double(patch.area) + 0.08).squareRoot(), isBright: bright))
            }
        }
        return found
    }

    /// Fainter dots for following the ball up the sky. Places where a lot
    /// moves at once (leaves, the golfer) are left out.
    static func faint(before: BrightnessFrame, now: BrightnessFrame, after: BrightnessFrame, frame: Int,
                      largest: Int, map: UprightMap) -> [MovingDot] {
        let differences = Differences(before: before, now: now, after: after)
        let width = now.width, height = now.height
        var either = [Float](repeating: 0, count: width * height)
        vDSP_vmax(differences.brighter, 1, differences.darker, 1, &either, 1, vDSP_Length(either.count))
        let kept = patches(either, width: width, height: height, over: 5).filter { $0.area >= 2 && $0.area < largest }
        guard !kept.isEmpty else { return [] }
        let busy = changedCounts(before: before, now: now, after: after, over: 5)
        let most = 6 * largest / 4 + 60, reach = 30
        return kept.compactMap { patch in
            let x = patch.plainX / Double(patch.area), y = patch.plainY / Double(patch.area)
            let x0 = max(Int(x) - reach, 0), x1 = min(Int(x) + reach + 1, width)
            let y0 = max(Int(y) - reach, 0), y1 = min(Int(y) + reach + 1, height)
            let row = width + 1
            let crowd = busy[y1 * row + x1] - busy[y0 * row + x1] - busy[y1 * row + x0] + busy[y0 * row + x0]
            guard crowd < most else { return nil }
            return MovingDot(frame: frame, time: now.time, place: map.upright(x + Double(now.left), y + Double(now.top)),
                             area: patch.area, peak: Double(patch.peak), across: 0, isBright: true)
        }
    }

    private struct Differences {
        /// How much brighter each pixel is than the brighter of the frames
        /// either side, and how much darker than the darker one.
        var brighter: [Float]
        var darker: [Float]

        init(before: BrightnessFrame, now: BrightnessFrame, after: BrightnessFrame) {
            let count = now.width * now.height
            brighter = [Float](repeating: 0, count: count)
            darker = [Float](repeating: 0, count: count)
            // In strips, so each stays in the fast memory.
            let strip = 32 * 1024
            var a = [Float](repeating: 0, count: strip), b = a, c = a
            brighter.withUnsafeMutableBufferPointer { brighter in
                darker.withUnsafeMutableBufferPointer { darker in
                    var start = 0
                    while start < count {
                        let n = vDSP_Length(min(strip, count - start))
                        vDSP_vfltu8(before.bytes + start, 1, &a, 1, n)
                        vDSP_vfltu8(now.bytes + start, 1, &b, 1, n)
                        vDSP_vfltu8(after.bytes + start, 1, &c, 1, n)
                        let up = brighter.baseAddress! + start, down = darker.baseAddress! + start
                        // vDSP_vsub takes the first from the second.
                        vDSP_vmax(a, 1, c, 1, up, 1, n)
                        vDSP_vsub(up, 1, b, 1, up, 1, n)
                        vDSP_vmin(a, 1, c, 1, down, 1, n)
                        vDSP_vsub(b, 1, down, 1, down, 1, n)
                        start += strip
                    }
                }
            }
        }

    }

    /// Running totals of the pixels that changed against either frame.
    private static func changedCounts(before: BrightnessFrame, now: BrightnessFrame, after: BrightnessFrame,
                                      over threshold: Float) -> [Int32] {
        let width = now.width, height = now.height, n = vDSP_Length(width)
        var totals = [Int32](repeating: 0, count: (width + 1) * (height + 1))
        var a = [Float](repeating: 0, count: width), b = a, c = a, low = a, high = a, change = a
        for y in 0..<height {
            vDSP_vfltu8(before.bytes + y * width, 1, &a, 1, n)
            vDSP_vfltu8(now.bytes + y * width, 1, &b, 1, n)
            vDSP_vfltu8(after.bytes + y * width, 1, &c, 1, n)
            vDSP_vmin(a, 1, c, 1, &low, 1, n)
            vDSP_vmax(a, 1, c, 1, &high, 1, n)
            vDSP_vsub(low, 1, b, 1, &a, 1, n)
            vDSP_vsub(b, 1, high, 1, &c, 1, n)
            vDSP_vmax(a, 1, c, 1, &change, 1, n)
            var row: Int32 = 0
            for x in 0..<width {
                if change[x] > threshold { row += 1 }
                totals[(y + 1) * (width + 1) + x + 1] = totals[y * (width + 1) + x + 1] + row
            }
        }
        return totals
    }

    /// Groups touching pixels over the threshold, corners included.
    private static func patches(_ values: [Float], width: Int, height: Int, over threshold: Float) -> [Patch] {
        var runs: [Run] = [], parents: [Int] = []
        func root(_ label: Int) -> Int {
            var label = label
            while parents[label] != label {
                parents[label] = parents[parents[label]]
                label = parents[label]
            }
            return label
        }
        let block = 40
        var above = 0..<0
        values.withUnsafeBufferPointer { values in
            for row in 0..<height {
                let line = values.baseAddress! + row * width
                let first = runs.count
                var open: Int?
                var x = 0
                while x < width {
                    let n = min(block, width - x)
                    var top: Float = 0
                    vDSP_maxv(line + x, 1, &top, vDSP_Length(n))
                    if top > threshold {
                        for column in x..<(x + n) {
                            if line[column] > threshold {
                                if open == nil { open = column }
                            } else if let start = open {
                                runs.append(Run(row: row, start: start, end: column, label: -1))
                                open = nil
                            }
                        }
                    } else if let start = open {
                        runs.append(Run(row: row, start: start, end: x, label: -1))
                        open = nil
                    }
                    x += n
                }
                if let start = open { runs.append(Run(row: row, start: start, end: width, label: -1)) }
                var candidate = above.lowerBound
                for index in first..<runs.count {
                    let run = runs[index]
                    var label = -1
                    while candidate < above.upperBound, runs[candidate].end < run.start { candidate += 1 }
                    var other = candidate
                    while other < above.upperBound, runs[other].start <= run.end {
                        let theirs = root(runs[other].label)
                        if label == -1 { label = theirs } else if label != theirs { parents[theirs] = label }
                        other += 1
                    }
                    if label == -1 {
                        label = parents.count
                        parents.append(label)
                    }
                    runs[index].label = label
                }
                above = first..<runs.count
            }
        }
        var found: [Int: Patch] = [:]
        for run in runs {
            let label = root(run.label)
            var patch = found.removeValue(forKey: label) ?? Patch()
            patch.area += run.end - run.start
            patch.minX = min(patch.minX, run.start)
            patch.maxX = max(patch.maxX, run.end - 1)
            patch.minY = min(patch.minY, run.row)
            patch.maxY = max(patch.maxY, run.row)
            if patch.area < 1600 {
                for column in run.start..<run.end {
                    let value = values[run.row * width + column]
                    patch.peak = max(patch.peak, value)
                    patch.sum += Double(value)
                    patch.sumX += Double(value) * Double(column)
                    patch.sumY += Double(value) * Double(run.row)
                    patch.plainX += Double(column)
                    patch.plainY += Double(run.row)
                }
                patch.runs.append(run)
            }
            found[label] = patch
        }
        // In reading order, so the same clip always gives the same line.
        return found.sorted { $0.key < $1.key }.map(\.value)
    }
}
