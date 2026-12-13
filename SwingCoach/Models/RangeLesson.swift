import Foundation

nonisolated struct RangeWords: Codable, Equatable {
    let why: String
    let voice: String
}

nonisolated struct RangeLesson: Identifiable {
    let metric: CoachingMetricID
    let source: String
    let local: RangeWords
    var id: String { metric.rawValue }

    static let all: [CoachingMetricID: RangeLesson] = {
        guard let url = Bundle.main.url(forResource: "RangeLessons", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        var lessons = [CoachingMetricID: RangeLesson]()
        for (key, row) in rows where row.count == 2 {
            guard let metric = CoachingMetricID(rawValue: key) else { continue }
            lessons[metric] = RangeLesson(metric: metric, source: row[0],
                local: RangeWords(why: row[1], voice: CoachingMetricDefinition.definition(metric).measures))
        }
        return lessons
    }()
}

nonisolated struct RangeDrill {
    let feel: String
    let range: String
    let home: String
    let source: String

    init(_ theme: CoachingTheme) {
        let over = theme.direction > 0
        switch theme.metric {
        case .headHeightImpact:
            feel = "Turn through to a balanced finish"
            range = "Make one slow turn through the strike. Let your head move naturally. Pick a target and hit a smooth shot, then check the circle again."
            home = "Cross your arms in front of a mirror. Turn through slowly and notice when you start to rise. Avoid forcing your head down."
            source = "vGGIn2IAW-Q · C04–05"
        case .hipDepthImpact, .postureImpact, .trailKneeImpact:
            feel = "Lead pocket turns back"
            range = "Make two slow turns through impact. Let your lead pocket turn behind you, then hit an easy shot to a target."
            home = "Without a club, rest your hands on your hip creases. Turn through slowly and feel the lead crease close."
            source = "p_HZJ2u0TIo · E08"
        case .handDepthTop, .leadArmTop:
            if theme.metric == .handDepthTop {
                feel = over ? "Hands back toward the heel line" : "Hands a little less behind me"
            } else {
                feel = over ? "Arms ride the turn" : "A little lift with the turn"
            }
            range = "Pause at the top once at half speed. Picture the shoulder and heel lines, then swing to a target without pausing."
            home = "With empty hands, turn side-on to a mirror. Pause at the top and compare your hands with your back heel."
            source = "DVI2JDpDC5Z · E02"
        case .hipDepthTop where over:
            feel = "Fold the trail hip crease"
            range = "Rehearse a slow turn into the trail hip twice. Keep the trail foot planted, then hit an easy shot."
            home = "Put two fingers at your trail hip crease. Feel it close as you turn back without rolling onto the outside of your foot."
            source = "p_HZJ2u0TIo · E04"
        case .takeawayClub, .shaftHalfwayBack, .transition, .shaftHalfwayDown:
            feel = "Slow enough to see the shaft"
            range = "Stop once at the pictured point. Notice where the shaft points. Make a smooth swing to a target, then compare the same frame."
            home = "Rehearse the checkpoint with a short towel held between your hands. Pause and picture the angle from the replay."
            source = "DcqwwGio81y"
        default:
            feel = "Easy turn, balanced finish"
            range = "Make a slow rehearsal and notice \(CoachingMetricDefinition.definition(theme.metric).title.lowercased()). Pick a target and hit a smooth shot without holding a position."
            home = "Cross your arms and make a slow turn beside a mirror. Pause at the pictured point, then turn all the way to a balanced finish."
            source = "vGGIn2IAW-Q · C04–05"
        }
    }
}

protocol RangeExplaining {
    func words(for lesson: RangeLesson) async throws -> RangeWords
}

struct OfflineExplainer: RangeExplaining {
    func words(for lesson: RangeLesson) async throws -> RangeWords { lesson.local }
}

#if DEBUG
struct NeonExplainer: RangeExplaining {
    func words(for lesson: RangeLesson) async throws -> RangeWords {
        let url = URL(string: "http://127.0.0.1:8765/lesson/")!.appendingPathComponent(lesson.id)
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 65))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let words = try JSONDecoder().decode(RangeWords.self, from: data)
        guard (1...240).contains(words.why.count), (1...90).contains(words.voice.count) else {
            throw URLError(.cannotParseResponse)
        }
        return words
    }
}
#endif

@MainActor final class RangeExplainer {
    static let shared = RangeExplainer()
    private let provider: any RangeExplaining
    private var cache = [String: RangeWords]()
    private var pending = Set<String>()

    init(provider: (any RangeExplaining)? = nil) {
        #if DEBUG
        if provider == nil, ProcessInfo.processInfo.arguments.contains("-range-neon") {
            self.provider = NeonExplainer()
            return
        }
        #endif
        self.provider = provider ?? OfflineExplainer()
    }

    func snapshot(_ lesson: RangeLesson) -> RangeWords { cache[lesson.id] ?? lesson.local }

    func warm(_ lesson: RangeLesson) async {
        guard cache[lesson.id] == nil, pending.insert(lesson.id).inserted else { return }
        defer { pending.remove(lesson.id) }
        cache[lesson.id] = try? await provider.words(for: lesson)
    }
}
