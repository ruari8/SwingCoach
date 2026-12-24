//
//  ShotTracer.swift
//  SwingCoach
//
//  The line a shot flew, as drawn over its clip. The first part is the
//  ball itself, frame by frame; the rest is where a ball leaving like that
//  would go. Kept beside the library, one small file a swing.
//

import CoreGraphics
import Foundation

nonisolated struct ShotTracer: Codable, Equatable, Sendable {
    /// Raise it when the tracer would come out differently, and saved ones
    /// are made again.
    static let currentVersion = 1

    enum Missing: String, Codable, Sendable {
        /// No ball lies still before the strike and is gone after it.
        case noBall
        /// The strike was found but nothing flew off from there in a line.
        case noFlight
        /// Not an upright 1080p clip from the app's own camera.
        case unsupportedClip
    }

    struct Point: Codable, Equatable, Sendable {
        /// Real seconds after the strike.
        var time: Double
        /// Place on the upright picture, 0 to 1 from the top left. The line
        /// may leave the picture.
        var x: Double
        var y: Double
    }

    var version = ShotTracer.currentVersion
    /// Why there is no line; nil when there is one.
    var missing: Missing?
    /// The strike on the clip's timeline.
    var strikeClipTime = 0.0
    /// How many times slower than real time the clip plays.
    var timeScale = 1.0
    /// From the tee to the ground.
    var points: [Point] = []
    /// The ball was last seen this long after the strike, real seconds. The
    /// line after it is worked out, not seen.
    var seenUntil = 0.0
    /// Frames the ball was found in.
    var sightings = 0
    /// Typical distance from the line to the ball where it was seen, pixels
    /// of a 1080-wide frame.
    var miss = 0.0
    /// The golfer's height as a share of the picture's, which sets how thick
    /// the line is drawn.
    var golferHeight = 0.4

    static func missing(_ reason: Missing) -> ShotTracer { ShotTracer(missing: reason) }
}

// MARK: - Drawing

nonisolated extension ShotTracer {
    /// How far along its flight the line is drawn, real seconds after the
    /// strike, when the clip shows `clipTime`. The line stays on the ball
    /// while the ball was seen. A clip ends long before the ball lands, so
    /// from there the line runs ahead to finish just before the clip does.
    func drawnTime(at clipTime: Double, clipEnd: Double) -> Double {
        guard let landing = points.last?.time else { return 0 }
        let since = (clipTime - strikeClipTime) / timeScale
        let left = (clipEnd - strikeClipTime) / timeScale * 0.92
        guard since > seenUntil, left > seenUntil, landing > seenUntil else { return min(since, landing) }
        let share = min((since - seenUntil) / (left - seenUntil), 1)
        // Leaves at the ball's own pace and gathers speed: no jump at the join.
        let ownPace = min((left - seenUntil) / (landing - seenUntil), 1)
        return seenUntil + (landing - seenUntil) * (ownPace * share + (1 - ownPace) * share * share)
    }
}
