// Runs the app's shot tracer on saved clips on a Mac. For each clip it
// writes <out>/<clip>.json: the tracer, and how long each part took.
// Positions are kept beside it, so a second run only repeats the tracer.
// Built and run by run.sh in this folder.
//
// Usage: harness <SwingPositionTCN.mlmodelc> <SwingObjectsYOLO11n.mlmodelc> <timeScale> <out-dir> <clip.mp4>...
import AVFoundation
import CoreML
import Foundation

private struct Record: Encodable {
    var clip: String
    var tracer: ShotTracer
    var seconds: [String: Double]
}

@main
struct Harness {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 6, let timeScale = Double(args[3]) else {
            print("usage: harness <positions.mlmodelc> <objects.mlmodelc> <timeScale> <out-dir> <clip>...")
            exit(2)
        }
        let analyzer = try SwingPositionAnalyzer(modelURL: URL(fileURLWithPath: args[1]))
        let detector = try GolfObjectDetector(modelURL: URL(fileURLWithPath: args[2]), computeUnits: .cpuAndNeuralEngine)
        let reader = ShotTracerReader(detector: detector)
        let out = URL(fileURLWithPath: args[4])
        var drawn = 0, total = 0
        for path in args.dropFirst(5) {
            let url = URL(fileURLWithPath: path), name = url.deletingPathExtension().lastPathComponent
            let kept = out.appendingPathComponent(name + ".positions.json")
            do {
                var positions = (try? Data(contentsOf: kept)).flatMap { try? JSONDecoder().decode(SwingPositions.self, from: $0) }
                if positions == nil {
                    positions = try await analyzer.analyze(videoURL: url, timeScale: timeScale).0
                    try JSONEncoder().encode(positions).write(to: kept)
                }
                let (tracer, t) = try await reader.read(asset: AVURLAsset(url: url), positions: positions!, timeScale: timeScale, focalLength: nil)
                total += 1
                if tracer.missing == nil { drawn += 1 }
                try JSONEncoder().encode(Record(clip: path, tracer: tracer, seconds: [
                    "ball": t.ball, "strike": t.strike, "firstFrames": t.firstFrames, "search": t.search, "follow": t.follow, "total": t.total,
                ])).write(to: out.appendingPathComponent(name + ".json"))
                print(name, tracer.missing?.rawValue ?? String(format: "seen in %d frames, until %.2f s, %.1f px off", tracer.sightings, tracer.seenUntil, tracer.miss),
                      String(format: "| %.2f s: ball %.2f strike %.2f frames %.2f search %.2f follow %.2f", t.total, t.ball, t.strike, t.firstFrames, t.search, t.follow))
            } catch {
                print(name, "failed:", error.localizedDescription)
            }
        }
        print("\(drawn) of \(total) clips have a line")
    }
}
