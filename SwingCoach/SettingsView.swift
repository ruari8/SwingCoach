//
//  SettingsView.swift
//  SwingCoach
//
//  Created by Codex on 22/05/2026.
//

import Foundation
import SwiftUI

enum ExperimentalSettingKey {
    static let liveAutoSwingDetectionEnabled = "experimental.liveAutoSwingDetectionEnabled"
    static let liveModelDetectorSampleFPS = "experimental.liveModelDetectorSampleFPS"
    static let capturePracticeSwings = "capture.capturePracticeSwings"
    static let manualCaptureEnabled = "capture.manualCaptureEnabled"
    static let showCaptureModelStats = "experimental.showCaptureModelStats"
    static let showDebugReplayTab = "experimental.showDebugReplayTab"
    static let debugReplaySpeedMultiplier = "experimental.debugReplaySpeedMultiplier"
    static let debugReplaySourceTiming = "experimental.debugReplaySourceTiming"
    static let debugReplayPracticeSwings = "experimental.debugReplayPracticeSwings"
    static let detectorDefaultsRevision = "experimental.detectorDefaultsRevision"
    static let keepAutoRecordings = "experimental.keepAutoRecordings"
    static let coachDuringAuto = "coaching.coachDuringAuto"
    static let shotTracer = "labs.shotTracer"
}

enum ExperimentalDetectorDefaults {
    private static let currentRevision = 2
    private static let defaultLiveModelDetectorSampleFPS = 8.0

    static func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: ExperimentalSettingKey.detectorDefaultsRevision) < currentRevision else {
            return
        }

        let storedSampleFPS = defaults.object(forKey: ExperimentalSettingKey.liveModelDetectorSampleFPS) as? NSNumber
        if storedSampleFPS == nil || storedSampleFPS?.doubleValue == 16.0 {
            defaults.set(defaultLiveModelDetectorSampleFPS, forKey: ExperimentalSettingKey.liveModelDetectorSampleFPS)
        }

        defaults.set(currentRevision, forKey: ExperimentalSettingKey.detectorDefaultsRevision)
    }
}

struct SettingsView: View {
    @AppStorage(SwingClipContext.beforeKey) private var extraSecondsBefore = 0.0
    @AppStorage(SwingClipContext.afterKey) private var extraSecondsAfter = 0.0
    @AppStorage(ClipStoragePreference.saveToPhotosKey) private var saveToPhotos = true
    @AppStorage(ExperimentalSettingKey.liveAutoSwingDetectionEnabled) private var liveAutoSwingDetectionEnabled = true
    @AppStorage(ExperimentalSettingKey.liveModelDetectorSampleFPS) private var liveModelDetectorSampleFPS = 8.0
    @AppStorage(ExperimentalSettingKey.capturePracticeSwings) private var capturePracticeSwings = false
    @AppStorage(ExperimentalSettingKey.manualCaptureEnabled) private var manualCaptureEnabled = false
    @AppStorage(CaptureSoundPreference.recordsSoundKey) private var recordsSound = false
    @AppStorage(ExperimentalSettingKey.showCaptureModelStats) private var showCaptureModelStats = false
    @AppStorage(ExperimentalSettingKey.showDebugReplayTab) private var showDebugReplayTab = true
    @AppStorage(ExperimentalSettingKey.coachDuringAuto) private var coachDuringAuto = true
    @AppStorage(ExperimentalSettingKey.shotTracer) private var shotTracer = true
    @AppStorage(CoachingCadence.key) private var coachingCadence = CoachingCadence.standard.rawValue
    #if DEBUG
    @AppStorage(ExperimentalSettingKey.keepAutoRecordings) private var keepAutoRecordings = false
    #endif

    private let detectorSampleOptions = [2.0, 4.0, 8.0, 16.0]

    private func clipContextControl(_ title: String, value: Binding<Double>, identifier: String) -> some View {
        let boundedValue = Binding(
            get: { SwingClipContext.validSeconds(value.wrappedValue) },
            set: { value.wrappedValue = SwingClipContext.validSeconds($0) }
        )
        return HStack {
            Text(title)
            Spacer()
            TextField("Seconds", value: boundedValue, format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 55)
                .accessibilityLabel(title + " seconds")
                .accessibilityIdentifier(identifier)
            Text("s").foregroundStyle(Color.helpText)
            Stepper(title, value: boundedValue, in: 0...SwingClipContext.maximumSeconds, step: 0.5)
                .labelsHidden()
                .accessibilityIdentifier(identifier + "-stepper")
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("Save to Photos", isOn: $saveToPhotos)
                    .accessibilityIdentifier("save-to-photos")
            } header: {
                SectionHeading("Video storage")
            } footer: {
                HelpFooter("Also saves new clips to Photos.")
            }

            Section {
                clipContextControl("Before swing", value: $extraSecondsBefore, identifier: "swing-context-before")
                clipContextControl("After swing", value: $extraSecondsAfter, identifier: "swing-context-after")
            } header: {
                SectionHeading("Extra swing footage")
            } footer: {
                HelpFooter("Counted in real seconds, before slow motion.")
            }

            Section {
                Toggle("Capture practice swings", isOn: $capturePracticeSwings)
            } header: {
                SectionHeading("Capture")
            } footer: {
                HelpFooter("Off: only real shots are detected.")
            }

            Section {
                Toggle("Show Manual mode", isOn: $manualCaptureEnabled)
                    .accessibilityIdentifier("manual-capture")
                if manualCaptureEnabled {
                    Toggle("Record sound", isOn: $recordsSound)
                        .accessibilityIdentifier("record-sound")
                }
            } header: {
                SectionHeading("Manual capture")
            } footer: {
                HelpFooter(manualCaptureEnabled
                    ? "Sound is Manual only: Auto clips never have sound."
                    : "Adds a Manual mode to Capture: record, then trim.")
            }

            Section {
                Picker("Show Auto recap", selection: $coachingCadence) {
                    ForEach(CoachingCadence.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("coach-cadence-setting")
                Toggle("Measure swings while Auto records", isOn: $coachDuringAuto)
                    .accessibilityIdentifier("coach-during-auto-toggle")
            } header: {
                SectionHeading("Coaching")
            } footer: {
                HelpFooter(coachDuringAuto
                    ? "Recaps show between swings. Measuring pauses while the phone is hot."
                    : "Swings are measured once Auto stops, so recaps wait until then.")
            }

            Section {
                Toggle("Shot tracer", isOn: $shotTracer)
                    .onChange(of: shotTracer) { ShotTracerStore.shared.settingChanged() }
                    .accessibilityIdentifier("shot-tracer-toggle")
            } header: {
                SectionHeading("Labs")
            } footer: {
                HelpFooter("Draws the ball's flight on swings filmed down the line. Made after coaching, never while Auto records.")
            }

            Section {
                Toggle("Model swing detection", isOn: $liveAutoSwingDetectionEnabled)

                Picker("Detector sample rate", selection: $liveModelDetectorSampleFPS) {
                    ForEach(detectorSampleOptions, id: \.self) { sampleFPS in
                        Text("\(Int(sampleFPS)) fps").tag(sampleFPS)
                    }
                }

            } footer: {
                HelpFooter("The idle sample rate; V3 speeds up during a swing.")
            }

            Section {
                Toggle("Show model stats", isOn: $showCaptureModelStats)
                    .accessibilityIdentifier("show-capture-model-stats")
            } header: {
                SectionHeading("Capture diagnostics")
            } footer: {
                HelpFooter("Detector FPS and model time under the capture status.")
            }

            #if DEBUG
            Section {
                Toggle("Keep Auto recordings", isOn: $keepAutoRecordings)
                    .accessibilityIdentifier("keep-auto-recordings")
            } footer: {
                HelpFooter("Keeps Auto's footage in Documents/KeptRecordings.")
            }
            #endif

            Section {
                Toggle("Replay Debug tab", isOn: $showDebugReplayTab)
            } footer: {
                HelpFooter("Replays saved footage through the swing detector.")
            }
        }
        .navigationTitle("Settings")
        // Sheets don't reliably inherit the app's tint; toggles need it set.
        .tint(.appAccent)
        .onAppear { ExperimentalDetectorDefaults.migrateIfNeeded() }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
}
