//
//  ShotTracerStore.swift
//  SwingCoach
//
//  Makes shot tracers for library swings and keeps them, one file a swing
//  (`<id>.tracer.json` under Application Support/ShotTracers).
//
//  A tracer is the least urgent thing the app does. Clips are never read
//  while Auto records, so it can't cost the next shot, and never beside
//  coaching, which it would slow down: the two take turns. New swings wait
//  until coaching has nothing left to read and the phone isn't hot. Only
//  the swing on screen goes between two coaching reads, once its own is
//  done. Older swings get theirs when they are opened.
//

import AVFoundation
import Combine
import Foundation

@MainActor
final class ShotTracerStore: ObservableObject {
    static let shared = ShotTracerStore()

    /// Counts tracers made or removed, so views reading `tracer(for:)`
    /// redraw when one arrives.
    @Published private(set) var revision = 0

    private var tracers: [UUID: ShotTracer] = [:]
    private var checkedDisk: Set<UUID> = []
    private var failed: Set<UUID> = []
    private var queue: [UUID] = []
    private var watched: UUID?
    private var running: (id: UUID, task: Task<Void, Never>)?
    private var reader: ShotTracerReader?
    private var changes: Set<AnyCancellable> = []
    private let directory: URL

    private init() {
        directory = AppDataRoot.support.appendingPathComponent("ShotTracers", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Its turn comes when coaching has read what it had to. The value
        // arrives before it is set, so look on the next turn.
        SwingCoachingStore.shared.$pending.receive(on: RunLoop.main).sink { [weak self] _ in self?.runNext() }.store(in: &changes)
        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.heatChanged() }.store(in: &changes)
    }

    /// Settings > Labs. On unless turned off.
    nonisolated static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: ExperimentalSettingKey.shotTracer) == nil || defaults.bool(forKey: ExperimentalSettingKey.shotTracer)
    }

    static func canTrace(_ swing: SavedSwing) -> Bool {
        SwingCoachingStore.canCoach(swing)
    }

    /// The swing's tracer, from memory or disk; nil until one is made, and
    /// while the setting is off.
    func tracer(for swing: SavedSwing) -> ShotTracer? {
        guard Self.isOn() else { return nil }
        if let tracer = tracers[swing.id] { return tracer }
        guard checkedDisk.insert(swing.id).inserted,
              let data = try? Data(contentsOf: url(swing.id)),
              let tracer = try? JSONDecoder().decode(ShotTracer.self, from: data),
              tracer.version == ShotTracer.currentVersion
        else { return nil }
        tracers[swing.id] = tracer
        return tracer
    }

    /// Queues the swing unless it already has a tracer.
    func traceIfNeeded(_ swing: SavedSwing) {
        guard Self.isOn(), Self.canTrace(swing), tracer(for: swing) == nil,
              !failed.contains(swing.id), !queue.contains(swing.id), running?.id != swing.id
        else { return }
        queue.append(swing.id)
        runNext()
    }

    /// The swing on screen goes first.
    func watch(_ swing: SavedSwing) {
        watched = swing.id
        traceIfNeeded(swing)
        runNext()
    }

    /// The swing left the screen.
    func stopWatching(_ swing: SavedSwing) {
        if watched == swing.id { watched = nil }
    }

    /// Settings > Labs was switched. Off stops at once.
    func settingChanged() {
        if !Self.isOn() { running?.task.cancel() }
        revision += 1
        runNext()
    }

    /// Coaching is about to read a clip. True when it may; false while a
    /// tracer has the turn, and `SwingCoachingStore.tracerFinished` follows.
    func makeWay() -> Bool {
        if let running {
            if running.id != watched { running.task.cancel() }
            return false
        }
        runNext()
        return running == nil
    }

    /// Coaching is done with a reading.
    func coachingFinished() { runNext() }

    private func heatChanged() {
        if let running, !Self.mayRun(watched: running.id == watched, thermalState: ProcessInfo.processInfo.thermalState) {
            running.task.cancel()
        } else {
            runNext()
        }
    }

    /// Auto started or stopped recording. One being made is dropped and
    /// starts again later.
    func autoRecordingChanged() {
        if SwingCoachingStore.shared.autoCaptureIsRecording {
            running?.task.cancel()
        } else {
            runNext()
        }
    }

    func remove(for ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        queue.removeAll { ids.contains($0) }
        if let running, ids.contains(running.id) { running.task.cancel() }
        for id in ids {
            tracers[id] = nil
            checkedDisk.remove(id)
            try? FileManager.default.removeItem(at: url(id))
        }
        revision += 1
    }

    private func url(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).tracer.json")
    }

    /// One swing somebody is looking at is worth two seconds of a hot
    /// phone; the rest wait for it to cool.
    nonisolated static func mayRun(watched: Bool, thermalState: ProcessInfo.ThermalState) -> Bool {
        switch thermalState {
        case .nominal, .fair: true
        case .serious: watched
        default: false
        }
    }

    /// Which queued swing may be read now, if any. `coaching` holds the
    /// swings waiting for or in coaching, `coachingIsReading` whether it is
    /// reading one now.
    nonisolated static func next(in queue: [UUID], watched: UUID?, autoIsRecording: Bool, coaching: Set<UUID>,
                                 coachingIsReading: Bool, thermalState: ProcessInfo.ThermalState) -> UUID? {
        guard !autoIsRecording, !coachingIsReading else { return nil }
        if let watched, queue.contains(watched), !coaching.contains(watched) {
            return mayRun(watched: true, thermalState: thermalState) ? watched : nil
        }
        return coaching.isEmpty && mayRun(watched: false, thermalState: thermalState) ? queue.first : nil
    }

    private func runNext() {
        let coaching = SwingCoachingStore.shared
        guard Self.isOn() else { queue.removeAll(); return }
        guard running == nil,
              let id = Self.next(in: queue, watched: watched, autoIsRecording: coaching.autoCaptureIsRecording,
                                 coaching: coaching.pending, coachingIsReading: coaching.isReading, thermalState: ProcessInfo.processInfo.thermalState)
        else { return }
        queue.removeAll { $0 == id }
        guard let swing = SwingLibrary.shared.swings.first(where: { $0.id == id }), let stored = swing.swingPositions,
              let timeScale = swing.sourceTimeScale, let videoURL = SwingLibrary.shared.localVideoURL(for: swing)
        else {
            failed.insert(id)
            runNext()
            return
        }
        let positions = SwingCoachingStore.modelPositions(stored)
        let focalLength = swing.lensData?.focalLengthPixels(forWidth: Int(FlightCamera.width), height: Int(FlightCamera.height))
        let reader = self.reader
        let task = Task.detached(priority: .utility) {
            var worker = reader
            var result: ShotTracer?
            var cancelled = false
            do {
                let made = try worker ?? ShotTracerReader(detector: GolfObjectDetector())
                worker = made
                let (tracer, timing) = try await made.read(asset: AVURLAsset(url: videoURL), positions: positions,
                                                           timeScale: timeScale, focalLength: focalLength)
                result = tracer
                CaptureCadenceDiagnostics.shared.emit("shot-tracer", id: id.uuidString, values: [
                    "seconds": timing.total, "ballSeconds": timing.ball, "strikeSeconds": timing.strike,
                    "firstFramesSeconds": timing.firstFrames, "searchSeconds": timing.search, "followSeconds": timing.follow,
                    "decodedFrames": Double(timing.decodedFrames), "sightings": Double(tracer.sightings), "seenUntil": tracer.seenUntil,
                ], state: ["result": tracer.missing?.rawValue ?? "line"])
            } catch {
                cancelled = error is CancellationError || Task.isCancelled
                if !cancelled {
                    CaptureCadenceDiagnostics.shared.emit("shot-tracer-failed", id: id.uuidString,
                                                          state: ["error": error.localizedDescription])
                }
            }
            await self.finish(id, result: result, cancelled: cancelled, reader: worker)
        }
        running = (id, task)
    }

    private func finish(_ id: UUID, result: ShotTracer?, cancelled: Bool, reader: ShotTracerReader?) {
        self.reader = reader
        running = nil
        // Nothing is kept for a swing deleted meanwhile.
        if SwingLibrary.shared.swings.contains(where: { $0.id == id }) {
            if let result {
                try? JSONEncoder().encode(result).write(to: url(id), options: .atomic)
                tracers[id] = result
                revision += 1
            } else if cancelled {
                queue.insert(id, at: 0)
            } else {
                failed.insert(id)
            }
        }
        SwingCoachingStore.shared.tracerFinished()
        runNext()
        // The networks are only held from one swing straight to the next.
        if running == nil { self.reader = nil }
    }
}
