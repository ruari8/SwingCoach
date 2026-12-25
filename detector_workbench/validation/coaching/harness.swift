// Runs the app's swing-position and coaching-evidence code on saved clips on
// a Mac. For each clip it writes <out>/<clip>/evidence.json (positions and
// evidence), the frame at each position as p01.jpg ... p10.jpg, and
// report.json (the metrics). Evidence is reused when present; the report is
// always recomputed.
// Built and run by run.sh in this folder.
//
// Usage: harness <folder of compiled models> <timeScale> <out-dir> <clip.mp4>...
import AVFoundation
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ClipRecord: Codable {
    /// How the evidence was read: "clip" or "live". Cached evidence is
    /// reused only for the same mode and time scale.
    var mode: String?
    var clip: String
    var positions: SwingPositions
    var evidence: SwingCoachingEvidence
    /// Camera lens data joined from the export folder's `metadata.json`, if present.
    var lens: CameraLensData?
}

struct ExportManifest: Decodable {
    struct Item: Decodable {
        let filename: String
        let lens: CameraLensData?

        enum CodingKeys: String, CodingKey { case filename, lens }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            filename = try container.decode(String.self, forKey: .filename)
            do {
                lens = try container.decodeIfPresent(CameraLensData.self, forKey: .lens)
            } catch {
                fputs("warning: could not decode lens for \(filename): \(error.localizedDescription)\n", stderr)
                lens = nil
            }
        }
    }
    let swings: [Item]
}

private func loadLensByClip(from folder: URL) -> [String: CameraLensData] {
    let manifestURL = folder.appendingPathComponent("metadata.json")
    guard FileManager.default.fileExists(atPath: manifestURL.path) else { return [:] }
    let manifest: ExportManifest
    do {
        let data = try Data(contentsOf: manifestURL)
        manifest = try JSONDecoder().decode(ExportManifest.self, from: data)
    } catch {
        fputs("warning: could not read \(manifestURL.lastPathComponent): \(error.localizedDescription)\n", stderr)
        return [:]
    }
    var result: [String: CameraLensData] = [:]
    for item in manifest.swings {
        guard let lens = item.lens else { continue }
        result[item.filename] = lens
        result[item.filename.lowercased()] = lens
    }
    return result
}

@main
struct Harness {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 5 else {
            print("usage: harness <models> <timeScale> <out-dir> <clip>...")
            exit(2)
        }
        func model(_ name: String) -> URL { URL(fileURLWithPath: args[1]).appendingPathComponent(name + ".mlmodelc") }
        let analyzer = try SwingPositionAnalyzer(modelURL: model("SwingPositionTCN"))
        let extractor = CoachingEvidenceExtractor(points: try SwingPointsReader(modelURL: model("SwingPoints")),
                                                  shafts: try ShaftReader(modelURL: model("ShaftStrip")))
        let timeScale = Double(args[2])!
        let outRoot = URL(fileURLWithPath: args[3])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let decoder = JSONDecoder()

        // The metric table, so review.py doesn't keep its own copy.
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
        let definitions: [[String: Any]] = CoachingMetricDefinition.all.map {
            ["id": $0.id.rawValue, "title": $0.title, "position": $0.position, "unit": $0.unit.rawValue,
             "zoneLow": $0.zone.lowerBound, "zoneHigh": $0.zone.upperBound, "step": $0.step,
             "below": $0.below, "above": $0.above, "measures": $0.measures, "scored": $0.scored,
             "dependsOnCamera": $0.dependsOnCamera]
        }
        try JSONSerialization.data(withJSONObject: definitions, options: [.prettyPrinted])
            .write(to: outRoot.appendingPathComponent("definitions.json"))

        // COACH_MODE=live coaches from what Auto holds in memory at impact
        // (copies 270 across, 30 a second) instead of the saved clip.
        let live = ProcessInfo.processInfo.environment["COACH_MODE"] == "live"
        var manifestCache: [URL: [String: CameraLensData]] = [:]
        var session: [(name: String, report: SwingCoachingReport, lens: CameraLensData?, tempo: SwingTempo?)] = []
        for path in args.dropFirst(4) {
            let url = URL(fileURLWithPath: path)
            let folder = url.deletingLastPathComponent()
            if manifestCache[folder] == nil {
                manifestCache[folder] = loadLensByClip(from: folder)
            }
            let manifestLens = manifestCache[folder]?[url.lastPathComponent]
                ?? manifestCache[folder]?[url.lastPathComponent.lowercased()]
            let name = url.deletingPathExtension().lastPathComponent
            let outDir = outRoot.appendingPathComponent(name)
            let evidenceFile = outDir.appendingPathComponent("evidence.json")
            do {
                var record: ClipRecord
                if let cached = try? decoder.decode(ClipRecord.self, from: Data(contentsOf: evidenceFile)),
                   cached.evidence.version == SwingCoachingEvidence.currentVersion,
                   (cached.mode ?? "clip") == (live ? "live" : "clip"), cached.evidence.timeScale == timeScale {
                    record = cached
                    if let manifestLens, record.lens != manifestLens {
                        record.lens = manifestLens
                        try encoder.encode(record).write(to: evidenceFile)
                    }
                } else {
                    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                    let (positions, _) = try await analyzer.analyze(videoURL: url, timeScale: timeScale)
                    let (evidence, timing) = try await extractor.extract(asset: AVURLAsset(url: url), positions: positions, timeScale: timeScale,
                                                                               configuration: live ? .liveCopies : .clip) { position, image in
                        let file = outDir.appendingPathComponent(String(format: "p%02d.jpg", position))
                        if let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                            CGImageDestinationFinalize(destination)
                        }
                    }
                    record = ClipRecord(mode: live ? "live" : "clip", clip: url.lastPathComponent, positions: positions,
                                        evidence: evidence, lens: manifestLens)
                    try encoder.encode(record).write(to: evidenceFile)
                    let moved = [2, 6, 7].map { number -> String in
                        let model = positions.positions.first { $0.number == number }?.clipTime ?? 0
                        let used = evidence.frame(number)?.clipTime ?? model
                        return String(format: "P%d %+.0f", number, (used - model) / timeScale * 240)
                    }.joined(separator: " ")
                    let lensText = manifestLens?.summaryText ?? "unknown"
                    print(name, String(format: "total %.2fs frames %.2fs pose %.2fs outline %.2fs points %.2fs track %.2fs (%d)",
                                       timing.totalSeconds, timing.frameSeconds, timing.poseSeconds, timing.outlineSeconds, timing.pointsSeconds,
                                       timing.trackSeconds, timing.trackSamples), "| moved (240 fps frames):", moved, "| lens:", lensText)
                }
                // Records cached before evidence said where it came from.
                if live { record.evidence.fromLiveCopies = true }
                // Metrics are cheap and change often: always recomputed.
                let reportFile = outDir.appendingPathComponent("report.json")
                if let report = CoachingAnalyzer.analyze(record.evidence, positions: record.positions, lens: record.lens) {
                    try encoder.encode(report).write(to: reportFile)
                    let retimed = CoachingCheckpointTiming.retimed(record.positions, by: record.evidence)
                    let tempo = report.exclusion == nil
                        ? SwingTempo.measure(positions: retimed, timeScale: timeScale)
                        : nil
                    session.append((name, report, record.lens, tempo))
                } else {
                    try? FileManager.default.removeItem(at: reportFile)
                    print(name, "no report: address frame lacks the golfer")
                }
            } catch {
                print(name, "FAILED:", error.localizedDescription)
            }
        }

        // The session as the app would see it: swings in the order they were
        // hit (clip names end in their capture time), each judged against
        // the ones before it.
        session.sort { $0.name.suffix(15) < $1.name.suffix(15) }
        var verdicts: [[String: Any]] = []
        for (index, swing) in session.enumerated() {
            let verdict = CoachingFeedback.verdict(for: swing.report, earlier: session[..<index].map(\.report))
            var entry: [String: Any] = ["clip": swing.name, "headline": verdict.headline]
            if let lens = swing.lens {
                entry["lens"] = [
                    "focalLengthPixels": lens.focalLengthPixels,
                    "focalLengthSource": lens.focalLengthSource.rawValue,
                    "videoFieldOfView": lens.videoFieldOfView,
                    "videoZoomFactor": lens.videoZoomFactor,
                    "recordedWidth": lens.recordedWidth,
                    "recordedHeight": lens.recordedHeight
                ] as [String: Any]
            }
            if let tempo = swing.tempo {
                entry["tempo"] = [
                    "backswingMs": tempo.backswingMS,
                    "downswingMs": tempo.downswingMS,
                    "ratio": (tempo.ratio * 10).rounded() / 10,
                    "lowConfidence": tempo.isLowConfidence,
                    "takeawayStartClipTime": tempo.takeawayStartClipTime,
                ] as [String: Any]
            }
            // Where the camera stood, and whether the club checks were judged.
            if let placement = swing.report.cameraPlacement {
                var camera: [String: Any] = ["verdict": Self.words(placement.verdict),
                                             "held": swing.report.metrics.filter(\.heldForCamera).map(\.id.rawValue)]
                camera["heightAboveHands"] = placement.heightAboveHands
                camera["offHandLine"] = placement.offHandLine
                camera["lineUncertainty"] = placement.lineUncertainty
                camera["distance"] = placement.distance
                entry["camera"] = camera
            }
            // The same swing judged on its own, with no session behind it.
            switch CoachingFeedback.verdict(for: swing.report) {
            case .notJudged(let why): entry["alone"] = why.rawValue
            case .good, .better: entry["alone"] = "good"
            case .focus(let finding): entry["alone"] = "focus"; entry["aloneFault"] = finding.fault.rawValue
            }
            entry["findings"] = CoachingFeedback.findings(in: swing.report).map {
                ["fault": $0.fault.rawValue, "metric": $0.metric.rawValue, "level": $0.level, "score": $0.score,
                 "supporting": $0.supporting.count] as [String: Any]
            }
            switch verdict {
            case .notJudged(let why): entry["kind"] = why.rawValue
            case .good: entry["kind"] = "good"
            case .better(let fault): entry["kind"] = "better"; entry["fault"] = fault.rawValue
            case .focus(let finding):
                entry["kind"] = "focus"; entry["fault"] = finding.fault.rawValue
                entry["metric"] = finding.metric.rawValue; entry["level"] = finding.level
            }
            verdicts.append(entry)
        }
        let themes: [[String: Any]] = CoachingFeedback.themes(in: session.map(\.report)).map {
            ["fault": $0.fault.rawValue, "title": $0.fault.title, "metric": $0.metric.rawValue, "position": $0.position,
             "text": $0.text, "swings": $0.swings, "measured": $0.measured, "medianLevel": $0.medianLevel, "score": $0.score]
        }
        let tempoTrend = SwingTempoTrend.build(from: session.map {
            (id: UUID(), tempo: $0.tempo, excluded: $0.report.exclusion != nil)
        })
        var sessionJSON: [String: Any] = ["themes": themes, "verdicts": verdicts]
        if let ratio = tempoTrend.medianRatio,
           let back = tempoTrend.medianBackswingMS,
           let down = tempoTrend.medianDownswingMS {
            var tempoSummary: [String: Any] = [
                "swings": tempoTrend.samples.count,
                "totalSwings": tempoTrend.totalSwings,
                "medianRatio": (ratio * 10).rounded() / 10,
                "medianBackswingMs": back,
                "medianDownswingMs": down,
            ]
            if let direction = tempoTrend.direction { tempoSummary["direction"] = direction.label }
            sessionJSON["tempo"] = tempoSummary
            let dirText = tempoTrend.direction.map { " (\($0.label))" } ?? ""
            print(String(format: "tempo: median %.1f:1 (%d / %d ms), %d/%d swings%@",
                         ratio, back, down, tempoTrend.samples.count, tempoTrend.totalSwings, dirText))
        }
        try JSONSerialization.data(withJSONObject: sessionJSON, options: [.prettyPrinted])
            .write(to: outRoot.appendingPathComponent("session.json"))
        for theme in themes {
            print("theme:", theme["title"]!, "-", theme["text"]!, "\(theme["swings"]!)/\(theme["measured"]!) swings, median level", theme["medianLevel"]!)
        }
        let placements = session.compactMap(\.report.cameraPlacement)
        let counts = Dictionary(grouping: placements.map { Self.words($0.verdict) }, by: { $0 }).mapValues(\.count)
        print("camera placement:", counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", "),
              "of \(session.count) swings")
    }

    /// A placement verdict in words: "good", "unsure", "off: high towardFeet".
    static func words(_ verdict: CoachingCameraPlacement.Verdict) -> String {
        switch verdict {
        case .good: "good"
        case .unsure: "unsure"
        case .off(let problems): "off: " + problems.map(\.rawValue).joined(separator: " ")
        }
    }
}
