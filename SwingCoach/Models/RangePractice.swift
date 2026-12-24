import AVFoundation
import Combine
import os

nonisolated struct RangePractice: Identifiable {
    struct Rep: Identifiable {
        let id: UUID
        let level: Int
        func label(direction: Int) -> String {
            if level == 0 { return "In zone" }
            if abs(level) == 1 { return "Just outside" }
            return level.signum() == direction ? "Same side" : "Other side"
        }
    }

    let id = UUID()
    let theme: CoachingTheme
    let baseline: Set<UUID>
    var reps = [Rep]()
    var skipped: String?
    var stopped = false
    var complete: Bool { stopped || reps.count == 3 }
    var inZone: Int { reps.filter { $0.level == 0 }.count }

    mutating func record(_ id: UUID, report: SwingCoachingReport?) {
        guard !complete, !baseline.contains(id), !reps.contains(where: { $0.id == id }) else { return }
        guard let report, report.exclusion == nil, let result = report.countedMetric(theme.metric),
              result.isJudged else {
            switch report?.exclusion {
            case .shortSwing: skipped = "Short swing"
            case .cameraMoved: skipped = "Camera moved"
            default: skipped = "Check unclear"
            }
            return
        }
        skipped = nil
        reps.append(Rep(id: id, level: result.level))
    }
}

protocol RangeSpeaking {
    func speak(_ line: String)
    func stop()
}

struct RangeSpeech: RangeSpeaking {
    private let synth = AVSpeechSynthesizer()

    func speak(_ line: String) {
        guard !synth.isSpeaking else { return }
        // Use SwingCoach's existing playback + mixWithOthers policy. Never
        // switch category, take the microphone or force a particular route.
        synth.usesApplicationAudioSession = true
        let utterance = AVSpeechUtterance(string: line)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-GB")
        synth.speak(utterance)
    }

    func stop() { synth.stopSpeaking(at: .immediate) }
}

final class RangeCoach: ObservableObject {
    nonisolated static let voiceKey = "coaching.rangeVoice"
    nonisolated static let practicing = OSAllocatedUnfairLock(initialState: false)
    /// Speech and practice need a swing measured while Auto records, even
    /// with that setting off. A hot phone still skips it: recording comes
    /// first.
    nonisolated static var needsLiveReadings: Bool {
        let thermalState = ProcessInfo.processInfo.thermalState
        return (thermalState == .nominal || thermalState == .fair)
            && (UserDefaults.standard.bool(forKey: voiceKey) || practicing.withLock { $0 })
    }
    @Published private(set) var practice: RangePractice? {
        didSet {
            let active = practice?.complete == false
            Self.practicing.withLock { $0 = active }
        }
    }
    private let speech: any RangeSpeaking
    /// Saved swings whose reading hasn't come, each with its own deadline:
    /// another ball can be saved before the last one is read.
    private var pending: [UUID: Task<Void, Never>] = [:]
    private var lastFault: CoachingFault?

    init(speech: any RangeSpeaking = RangeSpeech()) {
        self.speech = speech
    }

    func start(_ theme: CoachingTheme, swings: [SavedSwing]) {
        guard !CoachingMetricDefinition.definition(theme.metric).needsClip else { return }
        reset()
        practice = RangePractice(theme: theme, baseline: Set(swings.map(\.id)))
    }

    func reset() {
        silence()
        lastFault = nil
        practice = nil
    }

    func hush() { speech.stop() }

    func silence() {
        hush()
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }

    func stop() {
        silence()
        if practice?.complete == false { practice?.stopped = true }
    }

    func speakRecap(_ reports: [SwingCoachingReport]) {
        guard practice == nil, !reports.isEmpty else { return }
        let recap = CoachingFeedback.recap(of: reports)
        guard recap.judged > 0 else { return }
        speech.speak(recap.theme?.text ?? "Set recorded. No repeated pattern.")
    }

    /// `new` are the swings just added: more than one when two saves land
    /// together.
    func saved(_ swings: [SavedSwing], new: [SavedSwing]) {
        if swings.count == new.count || practice?.baseline.isDisjoint(with: swings.map(\.id)) == true {
            reset()
        }
        for swing in new where Date().timeIntervalSince(swing.createdAt) < 12 && pending[swing.id] == nil {
            hush()
            pending[swing.id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self, self.pending.removeValue(forKey: swing.id) != nil else { return }
                self.practice?.record(swing.id, report: nil)
            }
        }
    }

    /// Takes in the readings that have come. Every one counts for a set;
    /// only the newest swing is talked about, unless it ends the set.
    func read(_ swings: [SavedSwing], report: (SavedSwing) -> SwingCoachingReport?,
              cadence: CoachingCadence, voice: Bool, recapIDs: [UUID]?) {
        for swing in swings where pending[swing.id] != nil {
            guard let reading = report(swing) else { continue }
            pending.removeValue(forKey: swing.id)?.cancel()
            take(reading, of: swing, isNewest: swing.id == swings.last?.id, in: swings,
                 cadence: cadence, voice: voice, recapIDs: recapIDs)
        }
    }

    private func take(_ report: SwingCoachingReport, of swing: SavedSwing, isNewest: Bool, in swings: [SavedSwing],
                      cadence: CoachingCadence, voice: Bool, recapIDs: [UUID]?) {
        if let set = practice {
            guard !set.complete else { return }
            practice?.record(swing.id, report: report)
            guard voice, let updated = practice, isNewest || updated.complete else { return }
            if updated.complete {
                speech.speak("Set complete. \(updated.inZone) of three in zone.")
            } else if updated.skipped != nil {
                speech.speak("Swing not counted.")
            } else if cadence == .everySwing, let rep = updated.reps.last {
                speech.speak("Swing \(updated.reps.count). \(rep.label(direction: set.theme.direction)).")
            }
            return
        }
        guard voice, isNewest, cadence != .onRequest else { return }
        let store = SwingCoachingStore.shared
        if let size = cadence.recapSize {
            guard let recapIDs, recapIDs.last == swing.id else { return }
            let reports = swings.filter { recapIDs.contains($0.id) }.compactMap { $0.id == swing.id ? report : store.report(for: $0) }
            // One swing it can't judge doesn't silence the rest.
            speakRecap(Array(reports.suffix(size)))
        } else if report.exclusion == nil {
            let verdict = store.verdict(for: swing, report: report)
            if case .focus(let finding) = verdict {
                guard lastFault != finding.fault else { return }
                lastFault = finding.fault
                speech.speak(finding.text)
            } else {
                lastFault = nil
                if case .better = verdict { speech.speak("Back in zone.") }
            }
        }
    }
}
