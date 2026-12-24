//
//  ShaftReader.swift
//  SwingCoach
//
//  Finds the line the club's shaft lies on. Hands and clubhead points give a
//  rough line, a degree or two off; a second small network (`ShaftStrip`,
//  shaft reader b in detectSwings) then looks at a straightened strip of the
//  full-size picture along it and marks the shaft in each row. The line only
//  counts when two reads from different starts land in the same place.
//

import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// An upright picture's pixels, for sampling strips out of.
nonisolated struct PicturePixels {
    let width: Int
    let height: Int
    /// Blue, green, red, unused; rows from the top.
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

/// Safe to use from several lanes at once.
nonisolated final class ShaftReader: @unchecked Sendable {
    typealias Point = SIMD2<Double>

    /// Two points on the shaft, in picture pixels.
    struct Line: Sendable {
        var from: Point
        var to: Point

        var direction: Point {
            let along = to - from
            return along / (along * along).sum().squareRoot()
        }

        /// The nearest place on the line.
        func nearest(_ point: Point) -> Point {
            from + direction * ((point - from) * direction).sum()
        }
    }

    // The strip as the network was trained on it: rows run from a little
    // above the hands to a little past the clubhead, columns 0.11 golfer
    // heights either side.
    private static let rows = 192
    private static let columns = 64
    private static let start = -0.18
    private static let end = 1.18
    private static let halfWidth = 0.11
    /// Fingers and clubhead at the two ends don't count, in golfer heights.
    private static let handsEnd = 0.055
    private static let headEnd = 0.01

    private let model: MLModel
    /// Core ML wants one caller at a time on a model; the lanes share it.
    private let turn = NSLock()
    private let pool: CVPixelBufferPool

    init(modelURL: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(contentsOf: modelURL, configuration: configuration)
        pool = try PixelPool.make(width: Self.columns, height: Self.rows)
    }

    convenience init() throws {
        guard let url = Bundle.main.url(forResource: "ShaftStrip", withExtension: "mlmodelc") else {
            throw SwingPointsReader.ReaderError.modelMissing
        }
        try self.init(modelURL: url)
    }

    /// `hands` and `clubhead` may be rough; `golferHeight` is in pixels.
    func line(in picture: PicturePixels, hands: Point, clubhead: Point, golferHeight: Double) -> Line? {
        guard length(clubhead - hands) > 0.08 * golferHeight else { return nil }
        // The second start is nudged about one percent of height.
        let nudge = 0.012 * golferHeight
        guard let one = read(picture, hands, clubhead, golferHeight),
              let two = read(picture, hands + Point(nudge, -nudge / 2), clubhead + Point(-nudge / 2, nudge), golferHeight),
              min(one.filled, two.filled) > 0.8, min(one.sure, two.sure) > 0.6
        else { return nil }
        let apart = [one.line.from, (one.line.from + one.line.to) / 2, one.line.to].map { length(two.line.nearest($0) - $0) }
        return apart.reduce(0, +) / 3 < 0.003 * golferHeight ? one.line : nil
    }

    private func length(_ v: Point) -> Double { (v * v).sum().squareRoot() }

    /// Reads along the rough line, then again along what that found.
    private func read(_ picture: PicturePixels, _ hands: Point, _ clubhead: Point, _ height: Double) -> (line: Line, filled: Double, sure: Double)? {
        var (a, b) = (hands, clubhead)
        var found: (line: Line, filled: Double, sure: Double)?
        for _ in 0..<2 {
            guard let next = readOnce(picture, a, b, height) else { return found }
            found = next
            (a, b) = (next.line.nearest(hands), next.line.nearest(clubhead))
        }
        return found
    }

    private func readOnce(_ picture: PicturePixels, _ a: Point, _ b: Point, _ height: Double) -> (line: Line, filled: Double, sure: Double)? {
        let long = length(b - a)
        guard long > 1 else { return nil }
        let along = (b - a) / long, side = Point(-along.y, along.x)
        let rowStep = along * (long * (Self.end - Self.start) / Double(Self.rows))
        let columnStep = side * (2 * Self.halfWidth * height / Double(Self.columns))
        // The picture place of the middle of row 0, column 0.
        var corner: Point = a + along * (long * Self.start)
        corner += (rowStep + columnStep) / 2
        corner -= side * (Self.halfWidth * height)

        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let strip = made else { return nil }
        Self.fill(strip, from: picture, corner: corner, rowStep: rowStep, columnStep: columnStep)
        guard let input = try? MLDictionaryFeatureProvider(dictionary: ["strip": MLFeatureValue(pixelBuffer: strip)]),
              let output = try? turn.withLock({ try model.prediction(from: input) }).featureValue(for: "rows")?.multiArrayValue, output.shape.count == 3
        else { return nil }
        let count = output.shape[2].intValue
        let columns = (0..<count).map { output[[0, 0, NSNumber(value: $0)]].doubleValue }
        let sure = (0..<count).map { output[[0, 1, NSNumber(value: $0)]].doubleValue }

        func row(_ share: Double) -> Double { (share - Self.start) / (Self.end - Self.start) * Double(Self.rows) }
        let ends = row(Self.handsEnd * height / long)...max(row(Self.handsEnd * height / long), row(1 - Self.headEnd * height / long))
        guard let fit = Self.fit(columns: columns, sure: sure, within: ends) else { return nil }
        func place(_ row: Double) -> Point {
            let column = fit.offset + fit.slope * row
            return corner + rowStep * row + columnStep * column
        }
        return (Line(from: place(fit.rows.lowerBound), to: place(fit.rows.upperBound)), fit.filled, fit.sure)
    }

    struct Fit {
        /// column = offset + slope * row, in strip pixels.
        var offset: Double
        var slope: Double
        var rows: ClosedRange<Double>
        /// Share of the rows between the first and last used that agree.
        var filled: Double
        var sure: Double
    }

    /// A straight line through the rows where the shaft was seen, dropping
    /// the ones that disagree.
    static func fit(columns: [Double], sure: [Double], within ends: ClosedRange<Double>) -> Fit? {
        let rows = columns.indices.map { Double($0) * 2 + 0.5 }
        var usable = columns.indices.filter { sure[$0] > 0.35 && ends.contains(rows[$0]) }
        if usable.count < 10 { usable = columns.indices.filter { sure[$0] > 0.35 } }
        guard usable.count >= 10 else { return nil }
        var kept = usable
        var offset = 0.0, slope = 0.0
        for _ in 0..<5 {
            var w = 0.0, x = 0.0, y = 0.0, xx = 0.0, xy = 0.0
            for i in kept {
                let weight = sure[i] * sure[i]
                w += weight; x += weight * rows[i]; y += weight * columns[i]
                xx += weight * rows[i] * rows[i]; xy += weight * rows[i] * columns[i]
            }
            let spread = w * xx - x * x
            guard spread > 1e-9 else { return nil }
            slope = (w * xy - x * y) / spread
            offset = (y - slope * x) / w
            func miss(_ i: Int) -> Double { abs(offset + slope * rows[i] - columns[i]) }
            let middle = kept.map(miss).sorted()[kept.count / 2]
            kept = usable.filter { miss($0) < max(0.8, 2.5 * middle) }
            guard kept.count >= 10 else { return nil }
        }
        let first = kept.first!, last = kept.last!
        return Fit(offset: offset, slope: slope, rows: rows[first]...rows[last],
                   filled: Double(kept.count) / Double(last - first + 1),
                   sure: kept.map { sure[$0] }.reduce(0, +) / Double(kept.count))
    }

    /// Samples the strip out of the picture, averaging where the strip is
    /// coarser than the picture. Grey past the picture's edge.
    private static func fill(_ strip: CVPixelBuffer, from picture: PicturePixels, corner: Point, rowStep: Point, columnStep: Point) {
        CVPixelBufferLockBaseAddress(strip, [])
        defer { CVPixelBufferUnlockBaseAddress(strip, []) }
        guard let base = CVPixelBufferGetBaseAddress(strip)?.assumingMemoryBound(to: UInt8.self) else { return }
        let perRow = CVPixelBufferGetBytesPerRow(strip)
        let down = max(1, Int((rowStep * rowStep).sum().squareRoot().rounded()))
        let across = max(1, Int((columnStep * columnStep).sum().squareRoot().rounded()))
        let share = 1 / Double(down * across)
        picture.bytes.withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
                for column in 0..<columns {
                    var sum = SIMD4<Double>.zero
                    for i in 0..<down {
                        for j in 0..<across {
                            let r = Double(row) + (Double(i) + 0.5) / Double(down) - 0.5
                            let c = Double(column) + (Double(j) + 0.5) / Double(across) - 0.5
                            let at: Point = corner + rowStep * r + columnStep * c
                            let left = Int(at.x.rounded(.down)), top = Int(at.y.rounded(.down))
                            let fx = at.x - Double(left), fy = at.y - Double(top)
                            for (x, y, weight) in [(left, top, (1 - fx) * (1 - fy)), (left + 1, top, fx * (1 - fy)),
                                                   (left, top + 1, (1 - fx) * fy), (left + 1, top + 1, fx * fy)] {
                                if x >= 0, y >= 0, x < picture.width, y < picture.height {
                                    let p = (y * picture.width + x) * 4
                                    sum += weight * SIMD4(Double(pixels[p]), Double(pixels[p + 1]), Double(pixels[p + 2]), 255)
                                } else {
                                    sum += weight * SIMD4(114, 114, 114, 255)
                                }
                            }
                        }
                    }
                    let out = base + row * perRow + column * 4
                    for k in 0..<4 { out[k] = UInt8(max(0, min(255, (sum[k] * share).rounded()))) }
                }
            }
        }
    }
}
