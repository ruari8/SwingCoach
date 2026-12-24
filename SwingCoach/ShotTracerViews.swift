//
//  ShotTracerViews.swift
//  SwingCoach
//
//  Draws a shot tracer over its clip.
//

import CoreMedia
import SwiftUI

/// The shot's line up to the playhead: thick at the tee and thin at the
/// top, as the ball shrinks. Solid while it follows the real ball, dashed
/// where it is worked out. The tee end fades once the line runs on, so the
/// shape of the shot is what is left.
struct ShotTracerLayer: View {
    let tracer: ShotTracer
    let clipEnd: Double
    let aspectRatio: Double?
    let currentTime: CMTime

    static let colour = Color(red: 1, green: 0.23, blue: 0.19)

    var body: some View {
        GeometryReader { geometry in
            if let aspectRatio, tracer.missing == nil {
                let rect = VideoDisplayGeometry.contentRect(in: geometry.size, aspectRatio: aspectRatio)
                Canvas { context, _ in
                    // The line can leave the picture; it never leaves the video.
                    context.clip(to: Path(rect))
                    draw(in: &context, rect: rect, upTo: tracer.drawnTime(at: CMTimeGetSeconds(currentTime), clipEnd: clipEnd))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Shot tracer")
        .accessibilityIdentifier("shot-tracer")
    }

    private func draw(in context: inout GraphicsContext, rect: CGRect, upTo now: Double) {
        guard now > 0, let landing = tracer.points.last?.time, let tee = tracer.points.first else { return }
        func place(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var line = tracer.points.prefix { $0.time <= now }.map { ($0.time, place($0.x, $0.y)) }
        if line.count < tracer.points.count, let last = line.last {
            // The tip moves smoothly between points.
            let next = tracer.points[line.count], share = (now - last.0) / (next.time - last.0), end = place(next.x, next.y)
            line.append((now, CGPoint(x: last.1.x + (end.x - last.1.x) * share, y: last.1.y + (end.y - last.1.y) * share)))
        }
        guard line.count >= 2 else { return }
        let highest = tracer.points.map(\.y).min() ?? 0, rise = max(tee.y - highest, 0.01)
        let thickest = max(tracer.golferHeight * rect.height * 0.017, 4)
        // How far along its whole length each point is.
        let all = tracer.points.map { place($0.x, $0.y) }
        let length = zip(all, all.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        let ranOn = landing > tracer.seenUntil ? min(max((now - tracer.seenUntil) / (landing - tracer.seenUntil), 0), 1) : 0
        let fadeStart = -0.55 + 0.6 * ranOn

        var travelled = 0.0, sinceSeen = 0.0
        for (previous, point) in zip(line, line.dropFirst()) {
            let step = hypot(point.1.x - previous.1.x, point.1.y - previous.1.y)
            travelled += step
            let height = min(max((tee.y - (previous.1.y - rect.minY) / rect.height) / rise, 0), 1)
            let width = max(thickest * (1 - 0.72 * height), 2)
            let isSeen = point.0 <= tracer.seenUntil + 1e-6
            if !isSeen {
                sinceSeen += step
                if sinceSeen.truncatingRemainder(dividingBy: 11) > 7 { continue }
            }
            let along = min(max((travelled / max(length, 1) - fadeStart) / 0.55, 0), 1)
            let strength = along * along * (3 - 2 * along)
            guard strength > 0.02 else { continue }
            var segment = Path()
            segment.move(to: previous.1)
            segment.addLine(to: point.1)
            let cap: CGLineCap = isSeen ? .round : .butt
            context.stroke(segment, with: .color(.black.opacity(0.22 * strength)), style: StrokeStyle(lineWidth: width + 2, lineCap: cap))
            context.stroke(segment, with: .color(Self.colour.opacity(strength)), style: StrokeStyle(lineWidth: width, lineCap: cap))
        }
    }
}
