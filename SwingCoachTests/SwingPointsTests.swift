import CoreML
import CoreImage
import XCTest
@testable import SwingCoach

final class SwingPointsTests: XCTestCase {
    // MARK: - Where the network looks

    private func joints(facingRight: Bool) -> [String: CoachingPoint] {
        let right: [(CoachingJoint, Double, Double)] = [
            (.nose, 0.55, 0.30), (.leftEye, 0.55, 0.29), (.rightEye, 0.54, 0.29), (.neck, 0.52, 0.36), (.root, 0.44, 0.52),
            (.leftHip, 0.45, 0.52), (.rightHip, 0.43, 0.52), (.leftKnee, 0.47, 0.66), (.rightKnee, 0.46, 0.66),
            (.leftAnkle, 0.45, 0.79), (.rightAnkle, 0.44, 0.80),
        ]
        return Dictionary(uniqueKeysWithValues: right.map { joint, x, y in
            (joint.rawValue, CoachingPoint(x: facingRight ? x : 1 - x, y: y))
        })
    }

    func testTheCutOutHoldsTheGolferWithRoomOnTheBallSideAndMirrorsForALeftHander() throws {
        let right = try XCTUnwrap(GolferCrop(joints: joints(facingRight: true), width: 1080, height: 1920))
        let left = try XCTUnwrap(GolferCrop(joints: joints(facingRight: false), width: 1080, height: 1920))
        XCTAssertFalse(right.mirrored)
        XCTAssertTrue(left.mirrored)
        XCTAssertEqual(right.height, (0.80 - 0.29) * 1920 * 1.13, accuracy: 0.5)
        XCTAssertEqual(right.rect.width / right.rect.height, 1.5 / 1.75, accuracy: 1e-9)
        // The same place in the cut-out is the same place on a mirrored golfer.
        let here = right.picture(SIMD2(0.7, 0.8)), there = left.picture(SIMD2(0.7, 0.8))
        XCTAssertEqual(here.x, 1080 - there.x, accuracy: 0.5)
        XCTAssertEqual(here.y, there.y, accuracy: 0.5)
        XCTAssertGreaterThan(here.x, there.x, "the ball side")
    }

    func testNoCutOutWithoutFeet() {
        var some = joints(facingRight: true)
        some[CoachingJoint.leftAnkle.rawValue] = nil
        some[CoachingJoint.rightAnkle.rawValue] = nil
        XCTAssertNil(GolferCrop(joints: some, width: 1080, height: 1920))
    }

    // MARK: - Reading the heatmaps

    func testAPeakBetweenTwoCellsIsPlacedBetweenThem() throws {
        let heat = try MLMultiArray(shape: [1, 2, 128, 112], dataType: .float32)
        heat.withUnsafeMutableBytes { raw, _ in raw.initializeMemory(as: Float.self, repeating: 0) }
        heat[[0, 0, 40, 30]] = 0.8
        heat[[0, 0, 40, 31]] = 0.8
        heat[[0, 1, 0, 0]] = 0.5
        let peaks = try SwingPointsReader.peaks(heat)
        XCTAssertEqual(peaks[0].place.x, 31.0 / 112, accuracy: 1e-4)
        XCTAssertEqual(peaks[0].place.y, 40.5 / 128, accuracy: 1e-4)
        XCTAssertEqual(peaks[0].score, 0.8, accuracy: 1e-6)
        XCTAssertEqual(peaks[1].place.x, 0.5 / 112, accuracy: 1e-4, "a corner has fewer cells around it")
    }

    // MARK: - The shaft's line

    func testTheShaftLineIgnoresRowsThatSawSomethingElse() throws {
        var columns = (0..<96).map { 20 + 0.1 * (Double($0) * 2 + 0.5) }
        var sure = [Double](repeating: 0.9, count: 96)
        for row in 40..<50 { columns[row] = 55 }
        for row in 0..<8 { sure[row] = 0 }
        let fit = try XCTUnwrap(ShaftReader.fit(columns: columns, sure: sure, within: 0...192))
        XCTAssertEqual(fit.slope, 0.1, accuracy: 1e-6)
        XCTAssertEqual(fit.offset, 20, accuracy: 1e-4)
        XCTAssertEqual(fit.filled, 78.0 / 88, accuracy: 1e-9)
        XCTAssertNil(ShaftReader.fit(columns: columns, sure: [Double](repeating: 0.1, count: 96), within: 0...192), "no shaft to see")
    }

    /// The networks in the app and this code, end to end on a drawn club.
    func testReadsADrawnShaftToAFractionOfADegree() throws {
        let width = 600, height = 800
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setStrokeColor(CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1))
        context.setLineWidth(5)
        // From (200, 300) to (420, 660) with y down.
        context.move(to: CGPoint(x: 200, y: height - 300))
        context.addLine(to: CGPoint(x: 420, y: height - 660))
        context.strokePath()
        let image = try XCTUnwrap(context.makeImage())
        let pixels = try XCTUnwrap(PicturePixels(image))
        // The hands and clubhead points are a little off the shaft.
        let line = try XCTUnwrap(try ShaftReader().line(in: pixels, hands: SIMD2(206, 296), clubhead: SIMD2(428, 652), golferHeight: 900))
        let angle = atan2(line.direction.y, line.direction.x) * 180 / .pi
        XCTAssertEqual(angle, atan2(360, 220) * 180 / .pi, accuracy: 0.5)
        let middle = line.nearest(SIMD2(310, 480))
        XCTAssertEqual(middle.x, 310, accuracy: 2)
        XCTAssertEqual(middle.y, 480, accuracy: 2)
    }

    /// A clip's frames, turned by orientation, must land where its pictures
    /// do, turned by the track's transform: mirrored clips too.
    func testFramesAreTurnedTheSameWayAsPictures() {
        let wide = 40.0, high = 20.0
        let turns: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (1, 0, 0, 1), (0, 1, -1, 0), (-1, 0, 0, -1), (0, -1, 1, 0),
            (-1, 0, 0, 1), (1, 0, 0, -1), (0, 1, 1, 0), (0, -1, -1, 0),
        ]
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: wide, height: high))
        for (a, b, c, d) in turns {
            let transform = CGAffineTransform(a: a, b: b, c: c, d: d, tx: 0, ty: 0)
            let shown = CGRect(x: 0, y: 0, width: wide, height: high).applying(transform)
            let place = CGPoint(x: 7, y: 3)
            var expected = place.applying(transform)
            expected.x -= shown.minX
            expected.y -= shown.minY
            // Core Image counts y from the bottom.
            let turn = image.orientationTransform(for: CoachingEvidenceExtractor.orientation(for: transform))
            let turned = CGPoint(x: place.x, y: high - place.y).applying(turn)
            XCTAssertEqual(turned.x, expected.x, accuracy: 1e-6, "\(transform)")
            XCTAssertEqual(shown.height - turned.y, expected.y, accuracy: 1e-6, "\(transform)")
        }
    }
}
