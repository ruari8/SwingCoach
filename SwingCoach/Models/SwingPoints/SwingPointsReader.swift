//
//  SwingPointsReader.swift
//  SwingCoach
//
//  Finds the golfer's body, hands, club and ball in one picture with one
//  small network (`SwingPoints`, run v12a in detectSwings), about 2 ms a
//  picture on an iPhone 17. The network looks at a fixed cut-out around the
//  golfer, set once from the address frame, so other people and spare clubs
//  outside it can't be picked up.
//

import CoreImage
import CoreML
import CoreVideo
import Foundation

/// The network's points, in the order of its heatmaps. Lead and trail, not
/// left and right: a left-hander's picture is mirrored first.
nonisolated enum SwingPoint: Int, CaseIterable, Sendable {
    case clubhead, hands, ball, anyBall, shaft, head, neck
    case leadShoulder, leadElbow, leadWrist, leadHip, leadKnee, leadAnkle
    case trailShoulder, trailElbow, trailWrist, trailHip, trailKnee, trailAnkle
    case leadToe, trailToe, leadHeel, trailHeel, backside, gripEnd, hosel
}

/// The cut-out the network sees, in pixels of the upright picture, y down.
nonisolated struct GolferCrop: Equatable, Sendable {
    /// Middle of the golfer's box at address.
    var centre: SIMD2<Double>
    /// The golfer's standing height at address, head to sole.
    var height: Double
    /// Mirrored for a golfer facing left, so the ball is always on the right.
    var mirrored: Bool

    /// The cut-out in golfer heights from the centre, ball side positive.
    static let across = -0.80...0.70
    static let down = -1.15...0.60

    /// Left, top, width and height in the picture.
    var rect: CGRect {
        let across = mirrored ? -Self.across.upperBound...(-Self.across.lowerBound) : Self.across
        return CGRect(x: centre.x + across.lowerBound * height, y: centre.y + Self.down.lowerBound * height,
                      width: (across.upperBound - across.lowerBound) * height,
                      height: (Self.down.upperBound - Self.down.lowerBound) * height)
    }

    /// A point given as shares of the cut-out, back in the picture.
    func picture(_ share: SIMD2<Double>) -> SIMD2<Double> {
        let rect = rect
        return SIMD2(rect.minX + (mirrored ? 1 - share.x : share.x) * rect.width, rect.minY + share.y * rect.height)
    }

    init(centre: SIMD2<Double>, height: Double, mirrored: Bool) {
        self.centre = centre
        self.height = height
        self.mirrored = mirrored
    }

    /// From Vision's joints on the address frame. Nil when too little of the
    /// golfer is seen to place the cut-out.
    init?(joints: [String: CoachingPoint], width: Double, height pictureHeight: Double) {
        let seen = joints.filter { $0.value.confidence >= 0.3 }
        let feet = [CoachingJoint.leftAnkle, .rightAnkle].compactMap { seen[$0.rawValue]?.y }
        guard seen.count >= 9, let sole = feet.max(), let top = seen.values.map(\.y).min(),
              let left = seen.values.map(\.x).min(), let right = seen.values.map(\.x).max()
        else { return nil }
        // Vision's joints stop at the eyes and ankles.
        let tall = (sole - top) * pictureHeight * 1.13
        guard tall > 0.2 * pictureHeight else { return nil }
        height = tall
        centre = SIMD2((left + right) / 2 * width, sole * pictureHeight + 0.045 * tall - tall / 2)
        // A golfer bends toward the ball: the head and neck sit on its side
        // of the hips.
        let hips = [CoachingJoint.leftHip, .rightHip, .root].compactMap { seen[$0.rawValue]?.x }
        let upper = [CoachingJoint.nose, .neck].compactMap { seen[$0.rawValue]?.x }
        guard !hips.isEmpty, !upper.isEmpty else { return nil }
        mirrored = upper.reduce(0, +) / Double(upper.count) < hips.reduce(0, +) / Double(hips.count)
    }
}

nonisolated struct SwingPointsReading: Sendable {
    /// Where each point is, in pixels of the upright picture, y down, and
    /// the network's score: over 0.15 for a body point and 0.3 for the
    /// clubhead and ball means it was seen.
    var places: [SIMD2<Double>]
    var scores: [Double]

    func seen(_ point: SwingPoint, over score: Double = 0.15) -> SIMD2<Double>? {
        scores[point.rawValue] > score ? places[point.rawValue] : nil
    }

    func score(_ point: SwingPoint) -> Double { scores[point.rawValue] }
}

/// Safe to use from several lanes at once.
nonisolated final class SwingPointsReader: @unchecked Sendable {
    enum ReaderError: Error {
        case modelMissing
        case unexpectedOutput
        case noBuffer
    }

    private static let width = 448
    private static let height = 512

    private let model: MLModel
    /// Core ML wants one caller at a time on a model; the lanes share it.
    private let turn = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    private let pool: CVPixelBufferPool
    /// The grey the network was trained to see past the picture's edge.
    private static let grey = CIImage(color: CIColor(red: 114 / 255, green: 114 / 255, blue: 114 / 255))

    init(modelURL: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(contentsOf: modelURL, configuration: configuration)
        pool = try PixelPool.make(width: Self.width, height: Self.height)
    }

    convenience init() throws {
        guard let url = Bundle.main.url(forResource: "SwingPoints", withExtension: "mlmodelc") else { throw ReaderError.modelMissing }
        try self.init(modelURL: url)
    }

    /// `image` is the upright picture with its corner at the origin.
    func read(_ image: CIImage, crop: GolferCrop) throws -> SwingPointsReading {
        let rect = crop.rect
        let bounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        // Core Image counts y from the bottom.
        var fit = CGAffineTransform(translationX: -rect.minX, y: -(image.extent.height - rect.maxY))
            .concatenating(CGAffineTransform(scaleX: bounds.width / rect.width, y: bounds.height / rect.height))
        if crop.mirrored { fit = fit.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: bounds.width, ty: 0)) }
        let picture = image.transformed(by: fit, highQualityDownsample: true).composited(over: Self.grey).cropped(to: bounds)
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { throw ReaderError.noBuffer }
        context.render(picture, to: buffer, bounds: bounds, colorSpace: nil)

        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        let output = try turn.withLock { try model.prediction(from: input) }
        guard let heat = output.featureValue(for: "heat")?.multiArrayValue, heat.shape.count == 4,
              heat.shape[1].intValue == SwingPoint.allCases.count
        else { throw ReaderError.unexpectedOutput }
        let peaks = try Self.peaks(heat)
        return SwingPointsReading(places: peaks.map { crop.picture($0.place) }, scores: peaks.map(\.score))
    }

    /// The strongest spot of each heatmap, settled between its cells by the
    /// squared weight of the 5 by 5 around it. Places are shares of the map.
    static func peaks(_ heat: MLMultiArray) throws -> [(place: SIMD2<Double>, score: Double)] {
        let channels = heat.shape[1].intValue, rows = heat.shape[2].intValue, columns = heat.shape[3].intValue
        let steps = heat.strides.map(\.intValue)
        func find<Value: BinaryFloatingPoint>(_ values: UnsafePointer<Value>) -> [(place: SIMD2<Double>, score: Double)] {
            (0..<channels).map { channel in
                let map = values + channel * steps[1]
                var best = -Value.infinity, bestRow = 0, bestColumn = 0
                for row in 0..<rows {
                    let line = map + row * steps[2]
                    for column in 0..<columns where line[column * steps[3]] > best {
                        best = line[column * steps[3]]
                        bestRow = row
                        bestColumn = column
                    }
                }
                var total = 0.0, x = 0.0, y = 0.0
                for row in max(0, bestRow - 2)...min(rows - 1, bestRow + 2) {
                    for column in max(0, bestColumn - 2)...min(columns - 1, bestColumn + 2) {
                        let value = Double(map[row * steps[2] + column * steps[3]])
                        let weight = value * value + 1e-9
                        total += weight
                        x += weight * Double(column)
                        y += weight * Double(row)
                    }
                }
                return (SIMD2((x / total + 0.5) / Double(columns), (y / total + 0.5) / Double(rows)), Double(best))
            }
        }
        switch heat.dataType {
        case .float32: return heat.withUnsafeBytes { find($0.bindMemory(to: Float.self).baseAddress!) }
        case .float16: return heat.withUnsafeBytes { find($0.bindMemory(to: Float16.self).baseAddress!) }
        default: throw ReaderError.unexpectedOutput
        }
    }
}

nonisolated enum PixelPool {
    /// BGRA pictures the Neural Engine can read without a copy.
    static func make(width: Int, height: Int) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &pool)
        guard let pool else { throw SwingPointsReader.ReaderError.noBuffer }
        return pool
    }
}
