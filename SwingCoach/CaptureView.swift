//
//  CaptureView.swift
//  SwingCoach
//
//  Created by Ruari Craig on 01/11/2025.
//

import SwiftUI
import UIKit
import Combine
import AVFoundation
import Photos
import ImageIO
import OSLog

enum SloMoMode {
    case normal      // 30 fps @ 1080p
    case smooth      // 60 fps @ 1080p
    case standard    // 120 fps @ 1080p
    case ultra       // 240 fps @ 1080p

    var targetFPS: Double {
        switch self {
        case .normal: return 30.0
        case .smooth: return 60.0
        case .standard: return 120.0
        case .ultra: return 240.0
        }
    }

    var targetResolution: (width: Int32, height: Int32) {
        switch self {
        case .normal, .smooth, .standard, .ultra:
            return (1920, 1080)
        }
    }

    var displayName: String {
        switch self {
        case .normal: return "30fps HD"
        case .smooth: return "60fps HD"
        case .standard: return "120fps HD"
        case .ultra: return "240fps HD"
        }
    }

    var shortName: String {
        switch self {
        case .normal: return "30"
        case .smooth: return "60"
        case .standard: return "120"
        case .ultra: return "240"
        }
    }

    /// Playback rate to achieve slow-motion (recorded FPS / playback FPS)
    var slowMotionRate: Float {
        Float(30.0 / targetFPS)
    }

    var sourceTimeScale: Double {
        targetFPS / 30.0
    }

    var exportSlowMotionFactor: Double? {
        sourceTimeScale > 1.0 ? sourceTimeScale : nil
    }
}

enum CaptureWorkflowMode: String, CaseIterable, Identifiable {
    case auto
    case manual

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .manual: return "Manual"
        case .auto: return "Auto"
        }
    }
}

struct AutoCaptureStatus: Equatable {
    var isActive: Bool
    var savedSwingCount: Int
    var pendingSwingCount: Int
    var message: String
    var lastErrorMessage: String?

    static let idle = AutoCaptureStatus(
        isActive: false,
        savedSwingCount: 0,
        pendingSwingCount: 0,
        message: "Auto capture off",
        lastErrorMessage: nil
    )
}

final class CameraSession: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private static let logger = Logger(subsystem: "Pear.ai.SwingCoach", category: "Capture")
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "camera.session.queue")
    /// The AVCapture delegate must return immediately or the camera drops source
    /// frames. Encoding and model inference therefore live on separate queues.
    private let qualityQueue = DispatchQueue(label: "camera.capture-output.queue")
    private let analysisQueue = DispatchQueue(label: "camera.swing-analysis.queue")
    private let bufferQueue = DispatchQueue(label: "camera.auto-buffer.queue")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var recordingAudioInput: AVCaptureDeviceInput?
    private let recordingAudioSession = CaptureRecordingAudioSession()
    // Remains true until the file delegate finishes, even after stopRecording().
    private var manualRecordingIsPending = false
    private var isConfigured = false
    private var captureOutputIsPaused = false
    // These counters are owned by qualityQueue, independent of detector UI stats.
    private var captureCadence = CaptureCadenceWindow()
    private var nextCadenceReport = 0.0
    private var droppedFrameReasons: [String: Int] = [:]
    private var coalescedAnalysisFrames = 0
    private var diagnosticDevice: AVCaptureDevice?
    private let lensLock = NSLock()
    private var latestIntrinsicMatrix: CameraLensData.IntrinsicMatrix?
    private var intrinsicMatrixDeliverySupported = false
    private var lastLoggedLensData: CameraLensData?
    private var nextIntrinsicSampleTime = 0.0

    private struct PendingAnalysisFrame {
        let sampleBuffer: CMSampleBuffer
        let relativeTime: Double
        let rotationAngle: CGFloat
    }

    private var analysisIsInFlight = false
    /// Poses on live Auto frames for P1-P10; reset whenever the recording
    /// timeline restarts or Auto stops.
    private let livePoses = LiveSwingPoses.fromSettings()
    /// Host-clock seconds of the recording's start, as seen by the analysis
    /// queue; owned by analysisQueue.
    private var analysisRecordingStart: Double?
    private var pendingAnalysisFrame: PendingAnalysisFrame?
    // Owned by analysisQueue. Detector timing next to the camera drop summary
    // tells whether an unexplained drop burst coincides with slow inference.
    private var detectorTiming = DetectorTimingWindow()
    private var nextDetectorReport = 0.0
    // Auto publishes the detector snapshot at most every half second, so
    // Capture is not redrawn at the detector's frame rate.
    private var nextAutoSnapshotPublish = 0.0
    private var lastReportedDetectorState: SwingMachineStateV3?
    /// Detector traces already taken into `unloggedCandidates`.
    private var reportedCandidateCount = 0
    /// Verdicts the diagnostics log has not accepted yet, with the capture time
    /// they were first seen. Survives detector resets; capped at the newest 64.
    private var unloggedCandidates: [(trace: SwingCandidateTrace, relativeTime: Double?)] = []
    /// One timed retry is pending, so a refused verdict is logged even when
    /// no frame follows (after stop).
    private var candidateRetryScheduled = false
    private var lastReportedSwingWindow: Bool?

    private var liveSwingDetector = SwingDetectorV3()
    private var recordingStartSampleTime: CMTime?
    private var recordingStartWallTime: Date?
    private var lastLiveSwingSampleTime = -Double.greatestFiniteMagnitude
    private var autoCaptureIsActive = false
    private var autoCaptureIsPausedForReview = false
    // Review identity and counters are owned by the main actor.
    private var autoReviewSessionID = UUID()
    // Captured with detector work on analysisQueue; never read by UI callbacks.
    private var autoDetectionReviewSessionID = UUID()
    private var autoSavedSwingCount = 0
    /// The session's last start, accepted swing or saved swing. Auto
    /// restarting within `AutoSessionContinuity.idleLimit` of it continues the
    /// same session, so a trip to Library doesn't empty the saved count.
    private var autoSessionActivity = AutoSessionActivity()
    private var autoPendingSwingCount = 0
    private var autoExportedDetectionIDs: Set<UUID> = []
    private lazy var autoRollingBuffer = AutoRollingVideoBuffer(writerQueue: bufferQueue)
    private let autoTrimmer = VideoTrimmer()

    @Published var lastRecordingURL: URL?
    @Published var lastRecordingSwingDetections: [DetectedSwing] = []
    @Published var lastRecordingSwingDetectionSummary: LiveSwingDetectionSnapshot?
    @Published var recordingError: Error?
    @Published var captureMode: SloMoMode = .ultra
    @Published var liveSwingDetection = LiveSwingDetectionSnapshot.idle
    @Published var autoCaptureStatus = AutoCaptureStatus.idle
    @Published private(set) var autoSessionSwings: [SavedSwing] = []
    #if DEBUG
    @Published var fixtureAudioReadout = "pending"
    private var fixtureCameraStarts = 0
    #endif
    var isLiveSwingDetectionEnabled = true
    var liveModelDetectorSampleFPS = 8.0
    var capturesPracticeSwings = false

    /// The mode that was active when recording started (for correct playback rate)
    private(set) var recordedMode: SloMoMode = .ultra
    /// Lens data captured during the most recent Manual recording (published on main with `lastRecordingURL`).
    private(set) var lastRecordingLensData: CameraLensData?
    /// Pending manual recording lens data owned by `queue` until handed to `finishRecording`.
    private var pendingManualRecordingLensData: CameraLensData?
    /// Cardinal capture rotation active when Manual recording started.
    private var manualRecordingRotationAngle: CGFloat = 0

    #if DEBUG
    /// Set by the `-footage-camera` launch option: recorded footage replaces
    /// the camera. See FootageCamera.swift.
    private var footageCamera: FootageCamera?
    /// Next labelled footage impact to declare; owned by qualityQueue.
    private var nextLabelledImpact = 0
    /// Last rotation sent to the preview; owned by the footage feed thread.
    private var lastFootageRotation: CGFloat = 0
    /// The footage ended during analysis; flush waiting clips once the
    /// in-flight and pending frames are done. Owned by qualityQueue.
    private var flushClipsWhenAnalysisDrains = false
    @Published private(set) var footageStatus: FootageCamera.Status?
    /// Shows the footage in place of the camera preview.
    let footageDisplayLayer = AVSampleBufferDisplayLayer()
    @Published private(set) var footageRotation: CGFloat = 0
    #endif

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(captureSessionRuntimeError(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: session
        )
        #if DEBUG
        configureFootageCamera()
        #endif
    }

    #if DEBUG
    private func configureFootageCamera() {
        guard let configuration = FootageCamera.Configuration.fromLaunchArguments() else { return }
        guard let footage = FootageCamera(configuration: configuration, deliveryQueue: qualityQueue) else {
            footageStatus = FootageCamera.Status(error: "no readable video in the -footage-camera path")
            return
        }
        footage.onFrame = { [weak self] sampleBuffer in
            // Footage frames are not stabilized: report it as off.
            self?.handleVideoFrame(sampleBuffer, stabilizationMode: AVCaptureVideoStabilizationMode.off.rawValue)
        }
        footage.onDrop = { [weak self] reason in
            self?.recordDroppedFrame(reason: reason, stabilizationMode: AVCaptureVideoStabilizationMode.off.rawValue)
        }
        footage.onStatus = { [weak self] status in self?.footageStatus = status }
        footage.onPreviewFrame = { [weak self] sampleBuffer, rotation in
            guard let self else { return }
            let renderer = self.footageDisplayLayer.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush() }
            CMSetAttachment(sampleBuffer, key: kCMSampleAttachmentKey_DisplayImmediately, value: kCFBooleanTrue,
                            attachmentMode: kCMAttachmentMode_ShouldPropagate)
            renderer.enqueue(sampleBuffer)
            if rotation != self.lastFootageRotation {
                self.lastFootageRotation = rotation
                DispatchQueue.main.async { self.footageRotation = rotation }
            }
        }
        footageRotation = footage.rotationAngle
        lastFootageRotation = footage.rotationAngle
        footage.onFinish = { [weak self] in self?.finishFootage() }
        // Every-frame mode: hold each frame until the detector has finished the
        // last one, so none is coalesced away.
        footage.isReadyForFrame = { [weak self] in
            guard let self else { return true }
            return self.qualityQueue.sync { !self.analysisIsInFlight }
        }
        footageCamera = footage
        footageStatus = FootageCamera.Status()
        // Record and export at the footage's real frame rate.
        let mode: SloMoMode = [.normal, .smooth, .standard, .ultra]
            .min { abs($0.targetFPS - footage.sourceFPS) < abs($1.targetFPS - footage.sourceFPS) } ?? .ultra
        captureMode = mode
        recordedMode = mode
    }
    #endif

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func captureSessionRuntimeError(_ notification: Notification) {
        guard let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError else { return }
        Self.logger.error("Capture session failed: \(error.domain, privacy: .public) (\(error.code)): \(error.localizedDescription, privacy: .public)")
    }

    private func configure() {
        guard !isConfigured else { return }

        // Preview and Auto's video-only rolling writer never need the microphone.
        // Keep AVFoundation from changing the shared audio policy on tab entry.
        session.automaticallyConfiguresApplicationAudioSession = false

        session.beginConfiguration()
        // Note: We do NOT set sessionPreset — it would override our manual format selection

        guard
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            session.commitConfiguration()
            return
        }

        // Add input and output FIRST
        session.addInput(input)
        diagnosticDevice = device
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }
        configureQualityOutput()

        // Configure high FPS AFTER input/output are added to the session
        // Otherwise the session may override format settings when input is added
        configureHighFPS(device: device, mode: captureMode)

        session.commitConfiguration()
        isConfigured = true
    }

    private func beginRecordingAudio() {
        guard let audioDevice = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
              session.canAddInput(audioInput)
        else { return }

        do {
            try recordingAudioSession.begin()
        } catch {
            Self.logger.error("Recording audio activation failed: \(String(describing: error), privacy: .public)")
            endRecordingAudio()
            return
        }

        session.beginConfiguration()
        session.addInput(audioInput)
        recordingAudioInput = audioInput
        // Input changes can reset the manually selected camera format/cadence.
        if let device = rotationCoordinator?.device {
            configureHighFPS(device: device, mode: recordedMode)
        }
        session.commitConfiguration()
    }

    private func endRecordingAudio() {
        if let input = recordingAudioInput {
            session.beginConfiguration()
            session.removeInput(input)
            recordingAudioInput = nil
            if let device = rotationCoordinator?.device {
                configureHighFPS(device: device, mode: captureMode)
            }
            session.commitConfiguration()
        }
        do {
            try recordingAudioSession.end()
        } catch {
            Self.logger.error("Recording audio release failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func configureQualityOutput() {
        // The delegate only fans frames out to dedicated queues. Keeping this
        // false preserves the high-FPS source cadence used by the rolling writer.
        videoDataOutput.alwaysDiscardsLateVideoFrames = false
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoDataOutput.setSampleBufferDelegate(self, queue: qualityQueue)

        if session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
        }
        enableCameraIntrinsicMatrixDeliveryIfSupported()
    }

    private func enableCameraIntrinsicMatrixDeliveryIfSupported() {
        guard let connection = videoDataOutput.connection(with: .video) else { return }
        let supported = connection.isCameraIntrinsicMatrixDeliverySupported
        if supported {
            connection.isCameraIntrinsicMatrixDeliveryEnabled = true
        }
        lensLock.lock()
        intrinsicMatrixDeliverySupported = supported
        latestIntrinsicMatrix = nil
        lastLoggedLensData = nil
        lensLock.unlock()
        qualityQueue.async {
            self.nextIntrinsicSampleTime = 0
        }
    }

    private func emitLensDiagnosticIfChanged(_ lens: CameraLensData) {
        lensLock.lock()
        let changed = lastLoggedLensData != lens
        if changed { lastLoggedLensData = lens }
        lensLock.unlock()
        guard changed else { return }
        CaptureCadenceDiagnostics.shared.emit(
            "camera-lens",
            values: lens.diagnosticValues,
            state: lens.diagnosticState
        )
    }

    private func snapshotLensData(rotationAngle: CGFloat) -> CameraLensData? {
        #if DEBUG
        if footageCamera != nil { return nil }
        #endif
        guard let device = diagnosticDevice else { return nil }
        lensLock.lock()
        let supported = intrinsicMatrixDeliverySupported
        let intrinsic = latestIntrinsicMatrix
        lensLock.unlock()
        return CameraLensData.capture(
            device: device,
            videoRotationAngle: rotationAngle,
            intrinsicMatrixDeliverySupported: supported,
            intrinsicMatrix: intrinsic
        )
    }

    private func configureHighFPS(device: AVCaptureDevice, mode: SloMoMode) {
        let targetFPS = mode.targetFPS
        let targetRes = mode.targetResolution

        // Find format matching our exact resolution and FPS requirements
        let matchingFormat = device.formats.first { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let resolutionMatches = dims.width == targetRes.width && dims.height == targetRes.height
            let fpsSupported = format.videoSupportedFrameRateRanges.contains { range in
                range.maxFrameRate >= targetFPS
            }
            return resolutionMatches && fpsSupported
        }

        guard let bestFormat = matchingFormat else {
            print("❌ No format found for \(mode.displayName) (\(targetRes.width)×\(targetRes.height) @ \(targetFPS) fps)")
            return
        }

        let dims = CMVideoFormatDescriptionGetDimensions(bestFormat.formatDescription)
        // Apply the format and lock frame rate
        do {
            try device.lockForConfiguration()
            device.activeFormat = bestFormat
            // Set min and max to same value = lock to exact FPS
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
            device.unlockForConfiguration()
            enableCameraIntrinsicMatrixDeliveryIfSupported()
            Self.logger.info("Configured camera: \(dims.width)×\(dims.height) @ \(targetFPS) fps (\(mode.displayName, privacy: .public))")
        } catch {
            Self.logger.error("Camera format configuration failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Switch capture mode without stopping the session (prevents errors)
    func switchMode(to mode: SloMoMode) {
        #if DEBUG
        // Footage has one frame rate; the mode follows it.
        if footageCamera != nil { return }
        #endif
        queue.async {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return }

            self.captureOutputIsPaused = true
            if self.autoCaptureIsActive {
                self.bufferQueue.sync {
                    self.autoRollingBuffer.reset(preservingPendingExports: true)
                }
            }

            self.session.beginConfiguration()
            DispatchQueue.main.async {
                self.captureMode = mode
            }
            self.recordedMode = mode
            self.configureHighFPS(device: device, mode: mode)
            self.session.commitConfiguration()
            self.resetLiveSwingDetection()
            self.captureOutputIsPaused = false
        }
    }

    /// Focus and expose at the given point (normalized 0-1 coordinates)
    func focus(at point: CGPoint) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return }

        do {
            try device.lockForConfiguration()

            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }

            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                device.exposureMode = .autoExpose
            }

            device.unlockForConfiguration()
        } catch {
            print("❌ Failed to focus: \(error)")
        }
    }

    func start() {
        #if DEBUG
        if UITestFixture.camera != nil {
            startFixtureCamera()
            return
        }
        if let footageCamera {
            footageCamera.start()
            return
        }
        #endif
        queue.async {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                self.configureAndStartSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    guard let self else { return }
                    guard granted else {
                        self.reportCameraAccessUnavailable()
                        return
                    }
                    self.queue.async {
                        self.configureAndStartSession()
                    }
                }
            case .denied, .restricted:
                self.reportCameraAccessUnavailable()
                return
            @unknown default:
                return
            }
        }
    }

    private func configureAndStartSession() {
        configure()
        guard isConfigured, !session.isRunning else { return }
        session.startRunning()
    }

    private func reportCameraAccessUnavailable() {
        DispatchQueue.main.async {
            self.liveSwingDetection = LiveSwingDetectionSnapshot(
                status: .unavailable,
                primaryMessage: "Camera access needed",
                detailMessage: "Enable Camera access in Settings, then reopen Capture."
            )
            self.autoCaptureStatus = AutoCaptureStatus(
                isActive: false,
                savedSwingCount: self.autoSavedSwingCount,
                pendingSwingCount: self.autoPendingSwingCount,
                message: "Auto capture unavailable",
                lastErrorMessage: "Camera access is disabled."
            )
        }
    }

    func reportPhotosAccessUnavailable() {
        DispatchQueue.main.async {
            self.autoCaptureStatus = AutoCaptureStatus(
                isActive: self.autoCaptureIsActive,
                savedSwingCount: self.autoSavedSwingCount,
                pendingSwingCount: self.autoPendingSwingCount,
                message: "Photos access needed",
                lastErrorMessage: "Enable Photos add access in Settings before the range session."
            )
        }
    }

    @MainActor
    func deleteAutoCapturedSwing(_ swing: SavedSwing) async throws {
        try await SwingLibrary.shared.deleteSwingAndPhoto(swing)
        autoSessionSwings.removeAll { $0.id == swing.id }
        autoSavedSwingCount = autoSessionSwings.count
        autoCaptureStatus = AutoCaptureStatus(
            isActive: autoCaptureIsActive,
            savedSwingCount: autoSavedSwingCount,
            pendingSwingCount: autoPendingSwingCount,
            message: autoCaptureIsActive ? "Auto watching" : "Auto capture off",
            lastErrorMessage: nil
        )
    }

    func stop() {
        #if DEBUG
        footageCamera?.stop()
        #endif
        queue.async {
            if self.session.isRunning {
                self.session.stopRunning()
            }
            // An in-flight movie owns audio until its delegate has finalized it.
            if !self.manualRecordingIsPending {
                self.endRecordingAudio()
            }
        }
    }

    func startRecording() {
        #if DEBUG
        if UITestFixture.camera != nil {
            startFixtureRecording()
            return
        }
        #endif
        queue.async {
            guard !self.manualRecordingIsPending, !self.movieOutput.isRecording else { return }
            guard self.session.isRunning else {
                DispatchQueue.main.async {
                    self.recordingError = NSError(
                        domain: AVFoundationErrorDomain, code: AVError.deviceNotConnected.rawValue,
                        userInfo: [NSLocalizedDescriptionKey: "Camera is not ready to record."]
                    )
                }
                return
            }
            self.manualRecordingIsPending = true
            self.recordedMode = self.captureMode
            if CaptureSoundPreference.recordsSound {
                self.beginRecordingAudio()
            }
            self.resetLiveSwingDetection()
            let rotationAngle = self.currentCardinalCaptureRotationAngle()
            self.manualRecordingRotationAngle = rotationAngle
            self.pendingManualRecordingLensData = self.snapshotLensData(rotationAngle: rotationAngle)
            if let connection = self.movieOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(rotationAngle) {
                connection.videoRotationAngle = rotationAngle
            }

            let url = Self.tempURL()
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        #if DEBUG
        if UITestFixture.camera != nil {
            stopFixtureRecording()
            return
        }
        #endif
        queue.async {
            guard self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
        }
    }

    func startAutoCapture() {
        #if DEBUG
        if UITestFixture.camera == .synthetic {
            startFixtureAutoCapture()
            // Read on the queue, after any stop still waiting there: a
            // start refused because that stop hadn't landed yet must not
            // report recording.
            queue.async {
                guard self.autoCaptureIsActive, !self.autoCaptureIsPausedForReview else { return }
                self.tellCoachingAutoIsRecording(true)
            }
            return
        }
        #endif
        // Decided on the main actor, which owns the review identity.
        let session = nextAutoSession()
        queue.async {
            guard !self.autoCaptureIsActive else { return }
            guard !self.manualRecordingIsPending, !self.movieOutput.isRecording else {
                DispatchQueue.main.async {
                    self.autoCaptureStatus = AutoCaptureStatus(
                        isActive: false,
                        savedSwingCount: self.autoSavedSwingCount,
                        pendingSwingCount: self.autoPendingSwingCount,
                        message: "Stop manual recording before Auto",
                        lastErrorMessage: nil
                    )
                }
                return
            }

            self.autoCaptureIsActive = true
            self.autoCaptureIsPausedForReview = false
            self.recordedMode = self.captureMode
            let reviewSessionID = session.id
            // Only once Auto has really started.
            self.tellCoachingAutoIsRecording(true)
            DispatchQueue.main.async {
                self.enterAutoSession(session)
                self.autoCaptureStatus = AutoCaptureStatus(
                    isActive: true,
                    savedSwingCount: self.autoSavedSwingCount,
                    pendingSwingCount: self.autoPendingSwingCount,
                    message: "Auto watching",
                    lastErrorMessage: nil
                )
            }
            self.resetLiveSwingDetection(reviewSessionID: reviewSessionID)
            #if DEBUG
            self.footageCamera?.emitStart()
            let keepsRecordings = UserDefaults.standard.bool(forKey: ExperimentalSettingKey.keepAutoRecordings)
            #endif
            self.bufferQueue.async {
                #if DEBUG
                self.autoRollingBuffer.keepsRecordings = keepsRecordings
                #endif
                self.autoRollingBuffer.reset(preservingPendingExports: true)
            }
        }
    }

    /// Coaching reads saved clips, so it waits while the camera records
    /// for Auto. Call on `queue`, for starts and stops alike: sent any
    /// other way, a stop could overtake the start before it and leave
    /// coaching waiting for a camera that has stopped.
    private func tellCoachingAutoIsRecording(_ recording: Bool) {
        DispatchQueue.main.async { SwingCoachingStore.shared.autoCaptureIsRecording = recording }
    }

    func stopAutoCapture() {
        queue.async {
            self.tellCoachingAutoIsRecording(false)
            self.autoCaptureIsActive = false
            // After any frame already on analysisQueue. finish adds the
            // "why nothing" verdict when no swing reached impact.
            self.analysisQueue.async {
                _ = self.liveSwingDetector.finish(recordingTime: nil)
                self.reportNewCandidates(relativeTime: nil)
            }
            self.autoCaptureIsPausedForReview = false
            self.livePoses?.reset()
            self.bufferQueue.async {
                self.autoRollingBuffer.reset(preservingPendingExports: true)
            }
            DispatchQueue.main.async {
                self.autoCaptureStatus = AutoCaptureStatus(
                    isActive: false,
                    savedSwingCount: self.autoSavedSwingCount,
                    pendingSwingCount: self.autoPendingSwingCount,
                    message: "Auto capture off",
                    lastErrorMessage: nil
                )
            }
        }
    }

    private static func tempURL() -> URL {
        let directory = FileManager.default.temporaryDirectory
        let filename = UUID().uuidString + ".mov"
        return directory.appendingPathComponent(filename)
    }

    private func resetLiveSwingDetection(reviewSessionID: UUID? = nil) {
        let detectorEnabled = isLiveSwingDetectionEnabled || autoCaptureIsActive
        qualityQueue.async {
            CaptureCadenceDiagnostics.shared.emit("camera-reset", cadence: self.captureCadence.takeSummary())
            self.captureCadence = CaptureCadenceWindow()
            self.droppedFrameReasons = [:]
            self.coalescedAnalysisFrames = 0
            self.nextCadenceReport = 0
            self.recordingStartSampleTime = nil
            self.recordingStartWallTime = nil
            self.lastLiveSwingSampleTime = -Double.greatestFiniteMagnitude
            self.analysisIsInFlight = false
            self.pendingAnalysisFrame = nil
        }
        // Recording times restart at 0: open live requests can't be filled.
        livePoses?.reset()
        analysisQueue.async {
            if let reviewSessionID { self.autoDetectionReviewSessionID = reviewSessionID }
            self.analysisRecordingStart = nil
            self.autoExportedDetectionIDs = []
            _ = self.liveSwingDetector.finish(recordingTime: nil)
            self.reportNewCandidates(relativeTime: nil)
            self.liveSwingDetector = SwingDetectorV3(configuration: self.liveV3Configuration())
            self.liveSwingDetector.reset(enabled: detectorEnabled)
            self.detectorTiming = DetectorTimingWindow()
            self.nextDetectorReport = 0
            self.nextAutoSnapshotPublish = 0
            self.reportedCandidateCount = 0
            self.lastReportedDetectorState = nil
            self.lastReportedSwingWindow = nil
        }

        DispatchQueue.main.async {
            let configuration = self.liveV3Configuration()
            self.lastRecordingSwingDetections = []
            self.lastRecordingSwingDetectionSummary = nil
            self.liveSwingDetection = detectorEnabled ? LiveSwingDetectionSnapshot(
                status: .idle,
                primaryMessage: "V3 detect starting",
                detailMessage: "Scanning sampled frames while recording.",
                targetSampleFPS: configuration.lowSampleFPS,
                detectorConfigurationName: configuration.name
            ) : LiveSwingDetectionSnapshot(
                status: .disabled,
                primaryMessage: "Auto detect off",
                detailMessage: "Recording normally; trim manually after stop.",
                detectorConfigurationName: configuration.name
            )
        }
    }

    private func liveV3Configuration() -> SwingDetectorV3Configuration {
        // Live sample-buffer timestamps advance at wall-clock rate regardless of
        // capture FPS; the slow-motion timeline only exists after export retiming.
        // recordedMode.sourceTimeScale applies to playback rate and export only.
        SwingDetectorV3Configuration.live(
            sourceTimeScale: 1.0,
            lowSampleFPS: liveModelDetectorSampleFPS,
            burstSampleFPS: max(16.0, liveModelDetectorSampleFPS * 2.0),
            allowsPracticeSwings: capturesPracticeSwings
        )
    }

    func restartAutoDetection() {
        guard autoCaptureIsActive else { return }
        resetLiveSwingDetection()
    }

    func pauseAutoCaptureForReview() {
        queue.async {
            self.tellCoachingAutoIsRecording(false)
            guard self.autoCaptureIsActive else { return }
            self.autoCaptureIsPausedForReview = true
            self.bufferQueue.async {
                self.autoRollingBuffer.reset(preservingPendingExports: true)
            }
        }
    }

    func resumeAutoCaptureAfterReview() {
        #if DEBUG
        if UITestFixture.camera == .synthetic {
            liveSwingDetection = fixtureSnapshot(manual: false)
            queue.async {
                guard self.autoCaptureIsActive, self.autoCaptureIsPausedForReview else { return }
                self.autoCaptureIsPausedForReview = false
                self.tellCoachingAutoIsRecording(true)
            }
            return
        }
        #endif
        queue.async {
            guard self.autoCaptureIsActive, self.autoCaptureIsPausedForReview else { return }
            self.tellCoachingAutoIsRecording(true)
            self.autoCaptureIsPausedForReview = false
            self.recordedMode = self.captureMode
            self.resetLiveSwingDetection()
            self.bufferQueue.async {
                self.autoRollingBuffer.reset(preservingPendingExports: true)
            }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        queue.async {
            let finalLensData = self.snapshotLensData(rotationAngle: self.manualRecordingRotationAngle)
                ?? self.pendingManualRecordingLensData
            self.pendingManualRecordingLensData = nil
            if let finalLensData {
                CaptureCadenceDiagnostics.shared.emit("manual-recording-lens",
                                                      values: finalLensData.diagnosticValues,
                                                      state: finalLensData.diagnosticState)
            }
            self.endRecordingAudio()
            self.manualRecordingIsPending = false
            self.finishRecording(outputFileURL: outputFileURL, lensData: finalLensData, error: error)
        }
    }

    private func finishRecording(outputFileURL: URL, lensData: CameraLensData?, error: Error?) {
        analysisQueue.async {
            let detectionResult: (items: [DetectedSwing], summary: LiveSwingDetectionSnapshot?)
            if self.isLiveSwingDetectionEnabled {
                let finished = self.finishLiveSwingDetection()
                detectionResult = (finished.items, finished.summary)
            } else {
                detectionResult = ([], nil)
            }

            DispatchQueue.main.async {
                guard error == nil else {
                    self.recordingError = error
                    self.lastRecordingURL = nil
                    self.lastRecordingLensData = nil
                    self.lastRecordingSwingDetections = []
                    self.lastRecordingSwingDetectionSummary = nil
                    return
                }

                self.recordingError = nil
                self.lastRecordingLensData = lensData
                self.lastRecordingSwingDetections = detectionResult.items
                self.lastRecordingSwingDetectionSummary = detectionResult.summary
                self.lastRecordingURL = outputFileURL
            }
        }
    }

    private func finishLiveSwingDetection() -> (items: [DetectedSwing], summary: LiveSwingDetectionSnapshot) {
        #if DEBUG
        if UITestFixture.camera != nil, !UITestFixture.detectionStarts.isEmpty {
            return fixtureDetections()
        }
        #endif
        let recordingTime = lastLiveSwingSampleTime.isFinite ? lastLiveSwingSampleTime : nil
        let finalTime = recordingTime ?? 0

        func finalizedSummary(
            base snapshot: LiveSwingDetectionSnapshot,
            detections: [DetectedSwing],
            recordingTime: Double
        ) -> LiveSwingDetectionSnapshot {
            var snapshot = liveTelemetrySnapshot(base: snapshot, recordingTime: recordingTime)
            snapshot.detectedSwingCount = detections.count
            if detections.isEmpty {
                snapshot.primaryMessage = "No swings detected"
            } else {
                snapshot.status = .swingDetected
                snapshot.primaryMessage = "\(detections.count) swing\(detections.count == 1 ? "" : "s") detected"
            }
            return snapshot
        }

        let detections = liveSwingDetector.finish(recordingTime: recordingTime)
        reportNewCandidates(relativeTime: recordingTime)
        return (
            detections,
            finalizedSummary(
                base: liveSwingDetector.currentSnapshot(),
                detections: detections,
                recordingTime: finalTime
            )
        )
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        handleVideoFrame(sampleBuffer, stabilizationMode: connection.activeVideoStabilizationMode.rawValue)
    }

    /// Every video frame enters here on qualityQueue, from the camera or, in
    /// DEBUG, from FootageCamera.
    private func handleVideoFrame(_ sampleBuffer: CMSampleBuffer, stabilizationMode: Int) {
        #if DEBUG
        let isFootage = footageCamera != nil
        #else
        let isFootage = false
        #endif
        if !isFootage {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextIntrinsicSampleTime {
                nextIntrinsicSampleTime = now + 1.0
                lensLock.lock()
                let supported = intrinsicMatrixDeliverySupported
                lensLock.unlock()
                if supported {
                    let lensPosition = diagnosticDevice.map { Double($0.lensPosition) }
                    if let intrinsic = CameraLensData.extractIntrinsicMatrix(from: sampleBuffer, lensPosition: lensPosition) {
                        lensLock.lock()
                        latestIntrinsicMatrix = intrinsic
                        lensLock.unlock()
                    }
                }
            }
        }
        let shouldProcessAuto = autoCaptureIsActive && !autoCaptureIsPausedForReview
        guard !captureOutputIsPaused,
              shouldProcessAuto || (movieOutput.isRecording && isLiveSwingDetectionEnabled)
        else { return }

        let sampleTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if shouldProcessAuto {
            captureCadence.record(pts: sampleTime.seconds, expectedFPS: captureMode.targetFPS)
            reportCaptureCadence(stabilizationMode: stabilizationMode)
        }
        if recordingStartSampleTime == nil {
            recordingStartSampleTime = sampleTime
            recordingStartWallTime = Date()
        }

        guard let recordingStartSampleTime else { return }
        let relativeTime = CMTimeGetSeconds(CMTimeSubtract(sampleTime, recordingStartSampleTime))
        guard relativeTime.isFinite else { return }
        lastLiveSwingSampleTime = relativeTime
        #if DEBUG
        if shouldProcessAuto { declareLabelledImpacts(in: sampleBuffer, relativeTime: relativeTime) }
        #endif

        var rotationAngle = currentCardinalCaptureRotationAngle()
        #if DEBUG
        if let rotation = CMGetAttachment(sampleBuffer, key: FootageCamera.rotationKey, attachmentModeOut: nil) as? NSNumber {
            rotationAngle = CGFloat(rotation.doubleValue)
        }
        #endif
        if shouldProcessAuto {
            let sourceFPS = captureMode.targetFPS
            let enqueuedAt = ProcessInfo.processInfo.systemUptime
            bufferQueue.async {
                self.autoRollingBuffer.append(
                    sampleBuffer: sampleBuffer,
                    relativeTime: relativeTime,
                    videoRotationAngle: rotationAngle,
                    sourceFPS: sourceFPS,
                    queueDelay: ProcessInfo.processInfo.systemUptime - enqueuedAt
                )
            }
        }
        enqueueAnalysis(
            sampleBuffer: sampleBuffer,
            relativeTime: relativeTime,
            rotationAngle: rotationAngle
        )
        // After the recorder and detector handoffs, which come first.
        if shouldProcessAuto, let livePoses {
            livePoses.offer(sampleBuffer, relativeTime: relativeTime,
                            orientation: Self.imageOrientation(forRotationAngle: rotationAngle))
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        let name: String
        let rawReason = reason as? String
        if rawReason == (kCMSampleBufferDroppedFrameReason_FrameWasLate as String) {
            name = "late"
        } else if rawReason == (kCMSampleBufferDroppedFrameReason_OutOfBuffers as String) {
            name = "outOfBuffers"
        } else if rawReason == (kCMSampleBufferDroppedFrameReason_Discontinuity as String) {
            name = "discontinuity"
        } else {
            name = "unknown"
        }
        recordDroppedFrame(reason: name, stabilizationMode: connection.activeVideoStabilizationMode.rawValue)
    }

    private func recordDroppedFrame(reason: String, stabilizationMode: Int) {
        guard autoCaptureIsActive, !autoCaptureIsPausedForReview, !captureOutputIsPaused else { return }
        droppedFrameReasons[reason, default: 0] += 1
        reportCaptureCadence(stabilizationMode: stabilizationMode)
    }

    private func reportCaptureCadence(stabilizationMode: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextCadenceReport else { return }
        nextCadenceReport = now + 1
        var values: [String: Double] = [
            "requestedFPS": captureMode.targetFPS,
            "coalescedAnalysisFrames": Double(coalescedAnalysisFrames),
            "thermalState": Double(ProcessInfo.processInfo.thermalState.rawValue),
            "stabilizationMode": Double(stabilizationMode)
        ]
        for (reason, count) in droppedFrameReasons { values["dropped_" + reason] = Double(count) }
        var state: [String: String] = [:]
        if let device = diagnosticDevice {
            let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            values["width"] = Double(dimensions.width)
            values["height"] = Double(dimensions.height)
            values["minFrameSeconds"] = device.activeVideoMinFrameDuration.seconds
            values["maxFrameSeconds"] = device.activeVideoMaxFrameDuration.seconds
            values["exposureSeconds"] = device.exposureDuration.seconds
            values["iso"] = Double(device.iso)
            values["lensPosition"] = Double(device.lensPosition)
            values["adjustingFocus"] = device.isAdjustingFocus ? 1 : 0
            values["adjustingExposure"] = device.isAdjustingExposure ? 1 : 0
            state["pressure"] = device.systemPressureState.level.rawValue
            state["camera"] = device.deviceType.rawValue
            if let lens = snapshotLensData(rotationAngle: currentCardinalCaptureRotationAngle()) {
                emitLensDiagnosticIfChanged(lens)
            }
        }
        #if DEBUG
        if let footageCamera {
            state["camera"] = "footage"
            values["footageTimeScale"] = footageCamera.configuration.timeScale
            values["footageBuffers"] = Double(footageCamera.configuration.bufferCount)
        }
        #endif
        CaptureCadenceDiagnostics.shared.emit("camera", cadence: captureCadence.takeSummary(), values: values, state: state)
        droppedFrameReasons = [:]
        coalescedAnalysisFrames = 0
    }

    private func currentCardinalCaptureRotationAngle() -> CGFloat {
        #if DEBUG
        if let footageCamera { return footageCamera.rotationAngle }
        #endif
        let rawAngle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 0
        let normalized = rawAngle.truncatingRemainder(dividingBy: 360)
        let positive = normalized < 0 ? normalized + 360 : normalized
        let cardinal = (positive / 90).rounded() * 90
        return cardinal >= 360 ? 0 : cardinal
    }

    private func exportAutoDetectedSwing(
        detection: DetectedSwing,
        preparedClip: AutoRollingVideoBuffer.PreparedClip,
        recordedMode: SloMoMode,
        lensData: CameraLensData?,
        reviewSessionID: UUID,
        livePositions: Bool,
        liveCoaching: Bool = false
    ) async {
        let diagnosticID = preparedClip.chunkID.uuidString
        CaptureCadenceDiagnostics.shared.emit("export-start", id: diagnosticID, values: [
            "chunkStart": preparedClip.sourceStartTime,
            "start": preparedClip.startTime.seconds, "end": preparedClip.endTime.seconds,
            "slowMotionFactor": recordedMode.sourceTimeScale
        ], state: ["detection": detection.id.uuidString])
        var savedSwingForReview: SavedSwing?
        var lastErrorMessage: String?

        // The detector's swing, without the Extra swing footage, on the
        // recording's real-time timeline.
        let swingStart = max(0, detection.startTime.seconds - preparedClip.sourceStartTime)
        let swingEnd = min(preparedClip.duration.seconds, detection.endTime.seconds - preparedClip.sourceStartTime)

        do {
            let asset = try await preparedClip.makeAsset()
            let recorded = try await asset.load(.duration)
            if recorded < preparedClip.endTime {
                CaptureCadenceDiagnostics.shared.emit("clip-short", id: diagnosticID, values: [
                    "shortSeconds": (preparedClip.endTime - recorded).seconds,
                    "segments": Double(preparedClip.segments.count)
                ])
            }
            let clip = SwingClip(
                startTime: preparedClip.startTime,
                endTime: preparedClip.endTime,
                vantage: .dtl,
                detectionImpactTime: detection.impactTime.map { $0 - preparedClip.sourceStartTime },
                detectionDeclaredAt: detection.declaredAt.map { $0 - preparedClip.sourceStartTime }
            )

            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("auto_swing_\(clip.id.uuidString.prefix(8)).mp4")
            defer { try? FileManager.default.removeItem(at: outputURL) }
            try await autoTrimmer.exportClip(
                from: asset,
                startTime: clip.startCMTime,
                endTime: clip.endCMTime,
                to: outputURL,
                slowMotionFactor: recordedMode.exportSlowMotionFactor
            )

            CaptureCadenceDiagnostics.shared.emit("export-written", id: diagnosticID,
                state: ["file": outputURL.lastPathComponent])
            let thumbnailStart = ProcessInfo.processInfo.systemUptime
            let thumbnail = try? await autoTrimmer.generateThumbnail(for: asset, at: clip.startCMTime)
            // The same swing on the saved clip's slow-motion timeline.
            let swingWindow = swingStart < swingEnd
                ? (swingStart * recordedMode.sourceTimeScale)...(swingEnd * recordedMode.sourceTimeScale) : nil
            let libraryStart = ProcessInfo.processInfo.systemUptime
            let savesToPhotos = ClipStoragePreference.savesToPhotos
            let savedSwing = try await SwingLibrary.shared.saveExportedSwing(
                from: outputURL,
                vantage: clip.vantage,
                duration: clip.duration * recordedMode.sourceTimeScale,
                sourceTimeScale: recordedMode.sourceTimeScale,
                swingWindow: swingWindow,
                lensData: lensData,
                initialThumbnail: thumbnail
            )
            let libraryEnd = ProcessInfo.processInfo.systemUptime
            if livePositions {
                // Live poses have a request open for this swing; their times
                // are on the recording since Auto started.
                await SwingPositionProcessor.shared.attach(detection.id, to: savedSwing,
                    offset: preparedClip.sourceStartTime, scale: recordedMode.sourceTimeScale)
                if liveCoaching {
                    await SwingCoachingStore.shared.attachLive(detection.id, to: savedSwing,
                        offset: preparedClip.sourceStartTime, scale: recordedMode.sourceTimeScale)
                }
            } else {
                await SwingPositionProcessor.shared.findPositionsIfNeeded(for: savedSwing)
            }
            // Library batch export renames files but preserves SavedSwing.id in
            // metadata.json. Keep that stable join plus the exact source range.
            var savedValues: [String: Double] = [
                "chunkStart": preparedClip.sourceStartTime,
                "start": preparedClip.startTime.seconds, "end": preparedClip.endTime.seconds,
                "slowMotionFactor": recordedMode.sourceTimeScale,
                "thumbnailSeconds": libraryStart - thumbnailStart,
                "librarySaveSeconds": libraryEnd - libraryStart
            ]
            var savedState: [String: String] = [
                "swingID": savedSwing.id.uuidString, "file": outputURL.lastPathComponent,
                "photos": savesToPhotos ? "on" : "off"
            ]
            if let lensData {
                for (key, value) in lensData.diagnosticValues { savedValues[key] = value }
                for (key, value) in lensData.diagnosticState { savedState[key] = value }
            }
            CaptureCadenceDiagnostics.shared.emit("swing-saved", id: diagnosticID, values: savedValues, state: savedState)
            savedSwingForReview = savedSwing
        } catch {
            lastErrorMessage = error.localizedDescription
            if livePositions { await SwingPositionProcessor.shared.discardLive(detection.id) }
            if liveCoaching { await SwingCoachingStore.shared.dropLive(detection.id) }
        }

        await MainActor.run {
            self.finishAutoReviewRequest(sessionID: reviewSessionID, savedSwing: savedSwingForReview,
                                         errorMessage: lastErrorMessage)
        }

        CaptureCadenceDiagnostics.shared.emit("export-end", id: diagnosticID,
            values: ["saved": savedSwingForReview == nil ? 0 : 1], state: ["error": lastErrorMessage ?? "none"])
        bufferQueue.async {
            self.autoRollingBuffer.release(preparedClip)
        }
    }

    private func enqueueAnalysis(
        sampleBuffer: CMSampleBuffer,
        relativeTime: Double,
        rotationAngle: CGFloat
    ) {
        let frame = PendingAnalysisFrame(
            sampleBuffer: sampleBuffer,
            relativeTime: relativeTime,
            rotationAngle: rotationAngle
        )
        guard !analysisIsInFlight else {
            // Coalesce backlog to the newest frame. The detector samples by
            // timestamp, so stale queued frames only create lag and heat.
            coalescedAnalysisFrames += 1
            pendingAnalysisFrame = frame
            return
        }

        analysisIsInFlight = true
        processAnalysis(frame)
    }

    private func processAnalysis(_ frame: PendingAnalysisFrame) {
        analysisQueue.async {
            self.processLiveModelSwingFrame(
                frame.sampleBuffer,
                relativeTime: frame.relativeTime,
                rotationAngle: frame.rotationAngle
            )
            self.qualityQueue.async {
                if let pending = self.pendingAnalysisFrame {
                    self.pendingAnalysisFrame = nil
                    self.processAnalysis(pending)
                } else {
                    self.analysisIsInFlight = false
                    #if DEBUG
                    if self.flushClipsWhenAnalysisDrains {
                        self.flushClipsWhenAnalysisDrains = false
                        self.flushWaitingClips()
                    }
                    #endif
                }
            }
        }
    }

    static func imageOrientation(forRotationAngle rotationAngle: CGFloat) -> CGImagePropertyOrientation {
        switch Int(rotationAngle.rounded()) % 360 {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
    }

    private func processLiveModelSwingFrame(
        _ sampleBuffer: CMSampleBuffer,
        relativeTime: Double,
        rotationAngle: CGFloat
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        analysisRecordingStart = LiveSwingPoses.epoch(of: sampleBuffer, relativeTime: relativeTime)

        // Match the device orientation so YOLO and the pose gate see upright
        // golfers in landscape too, not just portrait.
        let orientation: CGImagePropertyOrientation
        switch Int(rotationAngle.rounded()) % 360 {
        case 90: orientation = .right
        case 180: orientation = .down
        case 270: orientation = .left
        default: orientation = .up
        }
        let bufferSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let orientedImageSize = (orientation == .right || orientation == .left)
            ? CGSize(width: bufferSize.height, height: bufferSize.width)
            : bufferSize
        let processedBefore = liveSwingDetector.processedFrames
        let startedAt = ProcessInfo.processInfo.systemUptime
        var snapshot = liveSwingDetector.process(
            sampleBuffer: sampleBuffer,
            recordingTime: relativeTime,
            orientation: orientation,
            orientedImageSize: orientedImageSize
        )
        snapshot = liveTelemetrySnapshot(base: snapshot, recordingTime: relativeTime)
        // Outside the Auto check: a stop that lands mid-frame must not lose this frame's verdict.
        reportNewCandidates(relativeTime: relativeTime)
        if autoCaptureIsActive {
            detectorTiming.record(seconds: ProcessInfo.processInfo.systemUptime - startedAt,
                                  inferred: liveSwingDetector.processedFrames > processedBefore)
            reportDetectorState(relativeTime: relativeTime, hasBallLock: snapshot.hasBallLock)
        }

        // Auto records through the rolling buffer, never movieOutput, so it
        // needs its own throttled publish or the model stats stay on
        // "Waiting for model…" while the detector runs.
        if !autoCaptureIsActive || movieOutput.isRecording || relativeTime >= nextAutoSnapshotPublish {
            if autoCaptureIsActive { nextAutoSnapshotPublish = relativeTime + 0.5 }
            DispatchQueue.main.async {
                self.liveSwingDetection = snapshot
            }
        }

        if autoCaptureIsActive, !autoCaptureIsPausedForReview {
            enqueueNewAutoDetections()
        }
    }

    private func reportDetectorState(relativeTime: Double, hasBallLock: Bool) {
        let state = liveSwingDetector.decisionState
        let isOpen = liveSwingDetector.isSwingWindowOpen
        bufferQueue.async {
            self.autoRollingBuffer.setSwingWindowOpen(isOpen)
        }
        if state != lastReportedDetectorState || isOpen != lastReportedSwingWindow {
            lastReportedDetectorState = state
            lastReportedSwingWindow = isOpen
            CaptureCadenceDiagnostics.shared.emit("detector-state", values: ["relativeTime": relativeTime],
                                                  state: ["state": state.rawValue,
                                                          "swingWindow": isOpen ? "open" : "closed"])
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextDetectorReport else { return }
        nextDetectorReport = now + 1
        var values = detectorTiming.takeValues()
        values["relativeTime"] = relativeTime
        CaptureCadenceDiagnostics.shared.emit("detector", values: values,
                                              state: ["state": state.rawValue, "ballLock": hasBallLock ? "yes" : "no"])
    }

    /// Every swing the detector weighed, kept or not, with the reason it was
    /// rejected, so a missed swing can be explained from the log alone. Runs on
    /// analysisQueue. Verdicts the log drops stay queued and are retried on the
    /// next frame, stop or reset, or after a second, including after the
    /// detector is replaced.
    private func reportNewCandidates(relativeTime: Double?) {
        let traces = liveSwingDetector.currentTraces()
        // A detector reset clears its traces.
        if traces.count < reportedCandidateCount { reportedCandidateCount = 0 }
        if reportedCandidateCount < traces.count {
            unloggedCandidates += traces[reportedCandidateCount...].map { ($0, relativeTime) }
            reportedCandidateCount = traces.count
            if unloggedCandidates.count > 64 { unloggedCandidates.removeFirst(unloggedCandidates.count - 64) }
        }
        while let (trace, seenAt) = unloggedCandidates.first {
            let evidence = trace.evidence
            var values: [String: Double] = [
                "score": trace.score, "anchorStability": evidence.anchorStability,
                "disappearancePersistence": evidence.disappearancePersistence,
                "clubSweptThrough": evidence.clubSweptThrough, "swingArc": evidence.swingArc,
            ]
            values["relativeTime"] = seenAt
            values["impactTime"] = trace.impactRealTime
            values["swingSequence"] = evidence.swingSequence
            values["ballInventoryDrop"] = evidence.ballInventoryDrop
            values["poseConsistency"] = evidence.poseConsistency
            values["poseStrokeMotion"] = trace.poseStrokeMotion
            let logged = CaptureCadenceDiagnostics.shared.emit(
                "detector-candidate", id: String(trace.candidateId), values: values,
                state: ["accepted": trace.accepted ? "yes" : "no", "failure": trace.primaryFailure.rawValue,
                        "stateReached": trace.stateReached,
                        "rescueHeld": trace.sequenceRescueHeld ? "yes" : "no"])
            guard logged else {
                if !candidateRetryScheduled {
                    candidateRetryScheduled = true
                    // Weak: a log that stays full must not keep a released session alive.
                    analysisQueue.asyncAfter(deadline: .now() + 1) { [weak self] in
                        self?.candidateRetryScheduled = false
                        self?.reportNewCandidates(relativeTime: nil)
                    }
                }
                return
            }
            unloggedCandidates.removeFirst()
        }
    }

    private func enqueueNewAutoDetections() {
        let detections = liveSwingDetector.currentDetections()
        let newDetections = detections.filter { !autoExportedDetectionIDs.contains($0.id) }
        guard !newDetections.isEmpty else { return }

        for detection in newDetections {
            autoExportedDetectionIDs.insert(detection.id)
            #if DEBUG
            if let footageCamera, !footageCamera.configuration.impacts.isEmpty {
                // Labelled impacts drive saving; log what the detector found.
                CaptureCadenceDiagnostics.shared.emit("detector-swing", id: detection.id.uuidString,
                                                      values: ["impactTime": detection.impactTime ?? -1])
                continue
            }
            #endif
            prepareAutoClip(detection)
        }
    }

    #if DEBUG
    /// No frames follow the end of the footage, so clips still waiting for
    /// footage after their swing would wait forever. Save them with what was
    /// recorded, as stopping Auto does. Runs on qualityQueue after the last
    /// frame; waits for the detector to finish the last frames first.
    private func finishFootage() {
        if analysisIsInFlight {
            flushClipsWhenAnalysisDrains = true
        } else {
            flushWaitingClips()
        }
    }

    /// Behind analysisQueue, so clip requests from the last analysis and
    /// labelled impacts reach the buffer before the flush.
    private func flushWaitingClips() {
        analysisQueue.async {
            self.bufferQueue.async {
                self.autoRollingBuffer.finishPendingClips()
            }
        }
    }

    /// Plays the footage again from the start, labels included.
    func replayFootage() {
        qualityQueue.async {
            self.nextLabelledImpact = 0
            self.footageCamera?.replay()
            self.footageCamera?.emitStart()
        }
    }

    /// Declares each labelled footage impact once the frame after it arrives,
    /// as the detector would, converted onto this Auto session's timeline.
    private func declareLabelledImpacts(in sampleBuffer: CMSampleBuffer, relativeTime: Double) {
        guard let impacts = footageCamera?.configuration.impacts, nextLabelledImpact < impacts.count,
              let footageTime = (CMGetAttachment(sampleBuffer, key: FootageCamera.footageTimeKey,
                                                 attachmentModeOut: nil) as? NSNumber)?.doubleValue
        else { return }
        let configuration = liveV3Configuration()
        while nextLabelledImpact < impacts.count, impacts[nextLabelledImpact] <= footageTime {
            let label = impacts[nextLabelledImpact]
            nextLabelledImpact += 1
            let impact = relativeTime - (footageTime - label)
            // Labels before this Auto session started have no recorded footage.
            guard impact - configuration.impactPreRoll >= 0 else { continue }
            let detection = DetectedSwing(
                startTime: CMTime(seconds: impact - configuration.impactPreRoll, preferredTimescale: 600),
                endTime: CMTime(seconds: impact + configuration.impactPostRoll, preferredTimescale: 600),
                confidence: 1,
                impactTime: impact,
                declaredAt: relativeTime
            )
            CaptureCadenceDiagnostics.shared.emit("footage-impact", id: detection.id.uuidString,
                                                  values: ["footageTime": label, "impactTime": impact])
            analysisQueue.async {
                self.autoExportedDetectionIDs.insert(detection.id)
                self.prepareAutoClip(detection)
            }
        }
    }
    #endif

    /// Snapshot the clip context once per accepted detection. The buffer completes
    /// this request when its last frame arrives, or with available footage on stop.
    private func prepareAutoClip(_ detection: DetectedSwing) {
        // Anchors "seconds since impact" for every later step of this swing.
        // Meaningless in every-frame footage mode, which runs behind the clock.
        if let start = analysisRecordingStart {
            let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds - start
            CaptureCadenceDiagnostics.shared.emit("swing-declared", id: detection.id.uuidString, values: [
                "impactTime": detection.impactTime ?? -1,
                "declaredAt": detection.declaredAt ?? -1,
                "now": now,
                "sinceImpact": detection.impactTime.map { now - $0 } ?? -1,
            ])
        }
        // The recording this swing was declared on; live copies from any
        // other recording can't fill its request.
        let recording = analysisRecordingStart
        let livePositions = livePoses != nil && recording != nil
        // A first coaching reading from the same copies, if the setting
        // allows it while Auto records.
        let liveCoaching = livePositions && (SwingCoachingStore.coachesWhileAutoRecords || RangeCoach.needsLiveReadings)
        if let livePoses, let recording {
            let token = detection.id
            var end = detection.endTime.seconds
            #if DEBUG
            // `-positions-live-after <s>` ends the window that long after impact.
            if let after = UserDefaults.standard.string(forKey: "positions-live-after").flatMap(Double.init),
               let impact = detection.impactTime {
                end = impact + after
            }
            #endif
            livePoses.positions(token: token, epoch: recording, window: detection.startTime.seconds...end,
                                diagnosticID: token.uuidString,
                                copies: liveCoaching ? { copies, positions in
                                    SwingCoachingStore.coachLive(token: token, copies: copies, positions: positions)
                                } : nil) { positions in
                Task { @MainActor in
                    SwingPositionProcessor.shared.deliverLive(token, positions)
                    // No positions, so no copies will be handed over.
                    if liveCoaching, positions == nil { SwingCoachingStore.shared.noLiveReading(token) }
                }
            }
        }
        let range = SwingClipContext.load().range(for: detection)
        let mode = recordedMode
        let lensData = snapshotLensData(rotationAngle: currentCardinalCaptureRotationAngle())
        let reviewSessionID = autoDetectionReviewSessionID
        DispatchQueue.main.async {
            self.beginAutoReviewRequest(sessionID: reviewSessionID)
        }
        bufferQueue.async {
            self.autoRollingBuffer.prepareClip(in: range) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let preparedClip):
                    Task {
                        await self.exportAutoDetectedSwing(
                            detection: detection, preparedClip: preparedClip, recordedMode: mode,
                            lensData: lensData,
                            reviewSessionID: reviewSessionID, livePositions: livePositions,
                            liveCoaching: liveCoaching
                        )
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        if livePositions { SwingPositionProcessor.shared.discardLive(detection.id) }
                        if liveCoaching { SwingCoachingStore.shared.dropLive(detection.id) }
                        self.finishAutoReviewRequest(sessionID: reviewSessionID, savedSwing: nil,
                                                     errorMessage: error.localizedDescription)
                    }
                }
            }
        }
    }

    /// Continue the current review session if it saw a swing (or started)
    /// within the idle limit; otherwise start a new one.
    @MainActor
    private func nextAutoSession(now: Date = Date()) -> (id: UUID, continues: Bool) {
        autoSessionActivity.continuesSession(at: now)
            ? (autoReviewSessionID, true) : (UUID(), false)
    }

    @MainActor
    private func enterAutoSession(_ session: (id: UUID, continues: Bool)) {
        guard session.continues else {
            beginAutoReviewSession(id: session.id)
            return
        }
        // Library may have deleted or starred session swings in the meantime.
        let library = SwingLibrary.shared.swings
        autoSessionSwings = autoSessionSwings.compactMap { swing in library.first { $0.id == swing.id } }
        autoSavedSwingCount = autoSessionSwings.count
    }

    @MainActor
    func beginAutoReviewSession(id: UUID) {
        autoSessionActivity.sessionStarted(at: Date())
        autoReviewSessionID = id
        autoSavedSwingCount = 0
        autoPendingSwingCount = 0
        autoSessionSwings = []
    }

    @MainActor
    func beginAutoReviewRequest(sessionID: UUID) {
        guard sessionID == autoReviewSessionID else { return }
        // Auto can watch (or sit in review) past the idle limit without
        // restarting; the first swing after that opens a fresh review.
        if autoSessionActivity.swingAccepted(at: Date()) {
            autoSessionSwings = []
            autoSavedSwingCount = 0
        }
        autoPendingSwingCount += 1
        autoCaptureStatus = AutoCaptureStatus(
            isActive: autoCaptureIsActive, savedSwingCount: autoSavedSwingCount,
            pendingSwingCount: autoPendingSwingCount,
            message: "Collecting swing footage", lastErrorMessage: nil
        )
    }

    /// An old session still saves to Library, but cannot change a newer review.
    @MainActor
    func finishAutoReviewRequest(sessionID: UUID, savedSwing: SavedSwing?, errorMessage: String?) {
        guard sessionID == autoReviewSessionID else { return }
        if let savedSwing {
            autoSessionSwings.append(savedSwing)
            autoSavedSwingCount += 1
            autoSessionActivity.swingSaved(at: Date())
        }
        autoPendingSwingCount = max(0, autoPendingSwingCount - 1)
        autoCaptureStatus = AutoCaptureStatus(
            isActive: autoCaptureIsActive, savedSwingCount: autoSavedSwingCount,
            pendingSwingCount: autoPendingSwingCount,
            message: autoCaptureIsActive ? "Auto watching" : "Auto capture off",
            lastErrorMessage: errorMessage
        )
    }

    private func liveTelemetrySnapshot(
        base snapshot: LiveSwingDetectionSnapshot,
        recordingTime: Double
    ) -> LiveSwingDetectionSnapshot {
        var snapshot = snapshot
        if recordingTime > 0, snapshot.processedFrameCount > 0 {
            snapshot.effectiveSampleFPS = Double(snapshot.processedFrameCount) / recordingTime
        }
        if let recordingStartWallTime {
            let wallElapsed = Date().timeIntervalSince(recordingStartWallTime)
            snapshot.analysisLagMS = max(0, wallElapsed - recordingTime) * 1_000
        }
        return snapshot
    }

}

#if DEBUG
/// The UI-test camera (see `UITestFixture`). Settings, capture controls, Trim,
/// export, review and the Library stay production code; only camera hardware,
/// detector input and the Photos prompt are replaced.
extension CameraSession {
    private func startFixtureCamera() {
        guard UITestFixture.camera == .audio else { return }
        // Real session setup with camera access granted. The Simulator has no
        // camera, so this proves only that setup leaves audio alone.
        queue.async {
            self.configureAndStartSession()
            self.fixtureCameraStarts += 1
            let microphones = self.session.inputs.compactMap { $0 as? AVCaptureDeviceInput }
                .filter { $0.device.hasMediaType(.audio) }.count
            let unchanged = UITestFixture.currentAudioPolicy() == UITestFixture.launchAudioPolicy
            let mixes = AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers)
            let readout = "unchanged=\(unchanged) mixes=\(mixes) microphones=\(microphones) starts=\(self.fixtureCameraStarts)"
            DispatchQueue.main.async { self.fixtureAudioReadout = readout }
        }
    }

    private func startFixtureRecording() {
        switch UITestFixture.recordedFrameRate {
        case 30: recordedMode = .normal
        case 240: recordedMode = .ultra
        default: recordedMode = captureMode
        }
        liveSwingDetection = fixtureSnapshot(manual: true)
    }

    /// Delivers a synthetic file through the production recording delegate.
    private func stopFixtureRecording() {
        queue.async {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("ui-fixture-recording-\(UUID().uuidString).mp4")
            do {
                try FileManager.default.copyItem(at: SyntheticVideo.url(for: UITestFixture.recordingVideo), to: url)
            } catch {
                fatalError("Synthetic recording failed: \(error)")
            }
            self.fileOutput(self.movieOutput, didFinishRecordingTo: url, from: [], error: nil)
        }
    }

    /// The detector's result for a recording, from `-ui-testing-detections`.
    private func fixtureDetections() -> (items: [DetectedSwing], summary: LiveSwingDetectionSnapshot) {
        let detections = UITestFixture.detectionStarts.map { start in
            DetectedSwing(startTime: CMTime(seconds: start, preferredTimescale: 600),
                          endTime: CMTime(seconds: start + 1, preferredTimescale: 600),
                          confidence: 1, impactTime: start + 0.5, declaredAt: start + 1)
        }
        return (detections, LiveSwingDetectionSnapshot(status: .swingDetected, detectedSwingCount: detections.count))
    }

    // Replay held-out range clips through the same published session as real saves.
    @MainActor func replayPracticeClips() async {
        guard UITestFixture.camera == .synthetic,
              ProcessInfo.processInfo.arguments.contains("-ui-testing-range-set") else { return }
        for var swing in SwingLibrary.shared.swings.sorted(by: { $0.createdAt < $1.createdAt }).suffix(3) {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !autoSessionSwings.contains(where: { $0.id == swing.id }) else { continue }
            swing.createdAt = Date()
            autoSessionSwings.append(swing)
        }
    }

    private func startFixtureAutoCapture() {
        guard !autoCaptureIsActive else { return }
        autoCaptureIsActive = true
        let session = nextAutoSession()
        enterAutoSession(session)
        guard !UITestFixture.exportsAutoClip else {
            exportFixtureAutoClip()
            return
        }
        if !session.continues {
            // The Library's reference swings stand in for a new Auto
            // session; on the coaching seed, its coached swings do.
            let library = SwingLibrary.shared.swings
            if UITestFixture.seed == .coaching || UITestFixture.autoSessionIsLibrary {
                // After the camera screen is up, as saved swings arrive.
                DispatchQueue.main.async {
                    let ordered = library.sorted { $0.createdAt < $1.createdAt }
                    self.autoSessionSwings = ProcessInfo.processInfo.arguments.contains("-ui-testing-range-set")
                        ? Array(ordered.dropLast(3)) : ordered
                    self.autoSavedSwingCount = self.autoSessionSwings.count
                }
            } else {
                autoSessionSwings = library.filter(\.isReference)
                autoSavedSwingCount = autoSessionSwings.count
            }
        }
        liveSwingDetection = fixtureSnapshot(manual: false)
        autoCaptureStatus = AutoCaptureStatus(
            isActive: true,
            savedSwingCount: autoSavedSwingCount,
            pendingSwingCount: 0,
            message: "Auto watching",
            lastErrorMessage: UITestFixture.showsAutoError
                ? "Enable Photos add access in Settings before the range session." : nil
        )
    }

    /// One detected swing exported through the production Auto exporter.
    private func exportFixtureAutoClip() {
        let second = CMTime(seconds: 1, preferredTimescale: 600)
        let reviewSessionID = autoReviewSessionID
        Task {
            let url = try SyntheticVideo.url(for: UITestFixture.recordingVideo)
            await exportAutoDetectedSwing(
                detection: DetectedSwing(startTime: .zero, endTime: second, confidence: 1),
                preparedClip: AutoRollingVideoBuffer.PreparedClip(
                    segments: [.init(chunkID: UUID(), url: url, range: CMTimeRange(start: .zero, duration: second),
                                     timelineStart: .zero)],
                    sourceStartTime: 0, duration: second),
                recordedMode: .normal,
                lensData: nil,
                reviewSessionID: reviewSessionID,
                livePositions: false
            )
        }
    }

    private func fixtureSnapshot(manual: Bool) -> LiveSwingDetectionSnapshot {
        if manual && !isLiveSwingDetectionEnabled {
            return LiveSwingDetectionSnapshot(status: .disabled)
        }
        switch UITestFixture.detectorState {
        case "unavailable":
            return LiveSwingDetectionSnapshot(status: .unavailable, primaryMessage: "Model could not load")
        case "waiting":
            return .idle
        default:
            return LiveSwingDetectionSnapshot(
                status: .searchingBall,
                detectedSwingCount: manual ? 2 : 3,
                processedFrameCount: 80,
                targetSampleFPS: 8,
                effectiveSampleFPS: manual ? 12.5 : 8,
                averageProcessingTimeMS: manual ? 42 : 56,
                lastProcessingTimeMS: 55
            )
        }
    }
}
#endif

#if DEBUG
/// Full-resolution footage camera frames, rotated upright and filling the
/// view as the camera preview does.
struct FootagePreview: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    let rotation: CGFloat

    final class View: UIView {
        var displayLayer: AVSampleBufferDisplayLayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let displayLayer { layer.addSublayer(displayLayer) }
            }
        }
        var rotation: CGFloat = 0 { didSet { setNeedsLayout() } }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let displayLayer else { return }
            let quarterTurn = Int(rotation) % 180 == 90
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayLayer.videoGravity = .resizeAspectFill
            displayLayer.setAffineTransform(.identity)
            displayLayer.bounds = CGRect(origin: .zero, size: quarterTurn
                ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
            displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: rotation * .pi / 180))
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> View {
        let view = View()
        view.backgroundColor = .black
        view.displayLayer = layer
        return view
    }

    func updateUIView(_ view: View, context: Context) {
        view.rotation = rotation
    }
}
#endif

final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    /// Convert a tap point to camera coordinates (0-1 normalized)
    func cameraPoint(from viewPoint: CGPoint) -> CGPoint {
        previewLayer.captureDevicePointConverted(fromLayerPoint: viewPoint)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var onTap: ((CGPoint, CGPoint) -> Void)?  // (viewPoint, cameraPoint)

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session

        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tapGesture)

        return view
    }

    func updateUIView(_ uiView: CameraPreviewView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.previewView = uiView
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    class Coordinator: NSObject {
        var onTap: ((CGPoint, CGPoint) -> Void)?
        weak var previewView: CameraPreviewView?

        init(onTap: ((CGPoint, CGPoint) -> Void)?) {
            self.onTap = onTap
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = previewView else { return }
            let viewPoint = gesture.location(in: view)
            let cameraPoint = view.cameraPoint(from: viewPoint)
            onTap?(viewPoint, cameraPoint)
        }
    }
}

struct CaptureView: View {
    #if DEBUG
    @State private var fixtureFrame: UIImage?
    #endif
    @StateObject private var rangeCoach = RangeCoach()
    @Environment(\.scenePhase) private var rangePhase
    @StateObject private var camera = CameraSession()
    @AppStorage(ExperimentalSettingKey.liveAutoSwingDetectionEnabled) private var liveAutoSwingDetectionEnabled = true
    @AppStorage(ExperimentalSettingKey.liveModelDetectorSampleFPS) private var liveModelDetectorSampleFPS = 8.0
    @AppStorage(ExperimentalSettingKey.capturePracticeSwings) private var capturePracticeSwings = false
    @AppStorage(ExperimentalSettingKey.showCaptureModelStats) private var showCaptureModelStats = false
    @AppStorage(ExperimentalSettingKey.manualCaptureEnabled) private var manualCaptureEnabled = false
    @State private var workflowMode: CaptureWorkflowMode = .auto
    @State private var isOnScreen = false
    @State private var isRecording = false
    @State private var currentRecordingURL: URL?
    @State private var currentRecordingMode: SloMoMode?
    @State private var currentRecordingLensData: CameraLensData?
    @State private var previousIdleTimerDisabled: Bool?

    // Focus indicator state
    @State private var focusPoint: CGPoint? = nil
    @State private var showFocusIndicator = false

    // Recording timer
    @State private var recordingStartTime: Date? = nil
    @State private var recordingDuration: TimeInterval = 0
    @State private var timerCancellable: AnyCancellable? = nil

    // Recording finalization state
    @State private var isProcessing = false

    // Trim view presentation
    @State private var showTrimView = false
    @State private var autoReviewPresentation: AutoSwingReviewPresentation?
    // Held here, not in the coaching panel: the panel goes away in Manual.
    @State private var recapSchedule = CoachingRecapSchedule()
    @State private var recapSwingIDs: [UUID]?

    var body: some View {
        ZStack {
            CameraPreview(session: camera.session) { viewPoint, cameraPoint in
                handleFocusTap(viewPoint: viewPoint, cameraPoint: cameraPoint)
            }
            .overlay {
                if showFocusIndicator, let point = focusPoint {
                    FocusIndicatorView()
                        .position(point)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            .background(.black)

            #if DEBUG
            if let fixtureFrame {
                GeometryReader { proxy in
                    Image(uiImage: fixtureFrame).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                }.ignoresSafeArea().allowsHitTesting(false)
            }
            if camera.footageStatus != nil {
                FootagePreview(layer: camera.footageDisplayLayer, rotation: camera.footageRotation)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            #endif

            LinearGradient(stops: [
                .init(color: .black.opacity(0.52), location: 0),
                .init(color: .clear, location: 0.27),
                .init(color: .clear, location: 0.64),
                .init(color: .black.opacity(0.70), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)

            if isProcessing {
                Color.black.opacity(0.7)
                VStack(spacing: 16) {
                    ProgressView().scaleEffect(1.5).tint(.white)
                    Text("Finalizing recording...")
                        .font(.appLabel)
                        .foregroundStyle(.white)
                }
            } else if currentRecordingURL == nil {
                captureControls
            }
        }
        #if DEBUG
        .overlay {
            if UITestFixture.camera == .audio {
                Text(camera.fixtureAudioReadout)
                    .accessibilityIdentifier("capture-audio-verification")
            }
        }
        #endif
        .preferredColorScheme(.dark)
        #if DEBUG
        .overlay(alignment: .top) {
            if let status = camera.footageStatus {
                HStack(spacing: 8) {
                    Text(status.summary)
                        .font(.appCaption.monospacedDigit())
                        .foregroundStyle(.yellow)
                        .accessibilityIdentifier("footage-camera-status")
                    if status.isFinished, status.error == nil {
                        Button("Replay", systemImage: "arrow.counterclockwise") {
                            camera.replayFootage()
                        }
                        .font(.appCaptionLabel)
                        .foregroundStyle(.yellow)
                        .accessibilityIdentifier("footage-camera-replay")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 6))
                .padding(.top, 56)
            }
        }
        #endif
        .onAppear {
            ExperimentalDetectorDefaults.migrateIfNeeded()
            camera.isLiveSwingDetectionEnabled = liveAutoSwingDetectionEnabled
            camera.liveModelDetectorSampleFPS = liveModelDetectorSampleFPS
            camera.capturesPracticeSwings = capturePracticeSwings
            camera.start()
            isOnScreen = true
            if leaveHiddenManual() {
                // The mode change starts Auto; ask for Photos as Auto does.
                requestAutoCapturePhotosAccess()
            } else if workflowMode == .auto {
                preventIdleTimer()
                requestAutoCapturePhotosAccess()
                camera.startAutoCapture()
            }
        }
        .onChange(of: liveAutoSwingDetectionEnabled) { _, isEnabled in
            camera.isLiveSwingDetectionEnabled = isEnabled
        }
        .onChange(of: liveModelDetectorSampleFPS) { _, sampleFPS in
            camera.liveModelDetectorSampleFPS = sampleFPS
        }
        .onChange(of: capturePracticeSwings) { _, isEnabled in
            camera.capturesPracticeSwings = isEnabled
            camera.restartAutoDetection()
        }
        .onChange(of: manualCaptureEnabled) { _, _ in
            if leaveHiddenManual() { requestAutoCapturePhotosAccess() }
        }
        .onChange(of: workflowMode) { _, mode in
            switch mode {
            case .manual:
                rangeCoach.stop()
                camera.stopAutoCapture()
                restoreIdleTimer()
            case .auto:
                clearCurrentRecording()
                isProcessing = false
                preventIdleTimer()
                camera.startAutoCapture()
            }
        }
        #if DEBUG
        .task(id: camera.autoSessionSwings.last?.id) {
            if UITestFixture.camera == .synthetic, ProcessInfo.processInfo.arguments.contains("-ui-testing-range-set"),
               let last = camera.autoSessionSwings.last {
                fixtureFrame = await CoachingFrameView.frame(of: last, at: 0)
            }
        }
        .task(id: rangeCoach.practice?.id) {
            if rangeCoach.practice != nil { await camera.replayPracticeClips() }
        }
        #endif
        .onChange(of: rangePhase) {
            if rangePhase != .active { rangeCoach.silence() }
            if rangePhase == .background { rangeCoach.stop() }
        }
        .onDisappear {
            if autoReviewPresentation == nil { rangeCoach.stop() }
            isOnScreen = false
            camera.stopAutoCapture()
            camera.stop()
            timerCancellable?.cancel()
            restoreIdleTimer()
        }
        .onReceive(camera.$lastRecordingURL) { url in
            guard let url else { return }

            isRecording = false
            stopRecordingTimer()
            restoreIdleTimer()

            let recordedMode = camera.recordedMode
            currentRecordingURL = url
            currentRecordingMode = recordedMode
            currentRecordingLensData = camera.lastRecordingLensData
            isProcessing = false
            showTrimView = true
        }
        .onReceive(camera.$recordingError) { error in
            guard error != nil else { return }
            isRecording = false
            stopRecordingTimer()
            restoreIdleTimer()
            isProcessing = false
            leaveHiddenManual()
        }
        .fullScreenCover(isPresented: $showTrimView, onDismiss: {
            clearCurrentRecording()
            leaveHiddenManual()
        }) {
            if let url = currentRecordingURL {
                TrimView(
                    source: .capturedFile(url: url),
                    sourceCaptureMode: currentRecordingMode,
                    sourceLensData: currentRecordingLensData,
                    initialDetectedSwings: liveAutoSwingDetectionEnabled ? camera.lastRecordingSwingDetections : [],
                    detectorSummary: liveAutoSwingDetectionEnabled ? camera.lastRecordingSwingDetectionSummary : nil,
                    runsPostRecordDetection: false,
                    onComplete: { clips, exportedURLs in
                        // Handle exported clips
                        print("✅ Exported \(clips.count) clips:")
                        for (clip, url) in zip(clips, exportedURLs) {
                            print("   - \(clip.vantage.shortName) \(clip.durationFormatted): \(url.lastPathComponent)")
                        }
                        showTrimView = false
                    },
                    onCancel: {
                        showTrimView = false
                    }
                )
            }
        }
        .fullScreenCover(item: $autoReviewPresentation) { presentation in
            AutoReviewCover(presentation: presentation, swings: camera.autoSessionSwings,
                            onDelete: camera.deleteAutoCapturedSwing)
                .environment(\.rangeSession, rangeCoach.practice == nil ? RangeSession(swings: camera.autoSessionSwings) { theme in
                    rangeCoach.start(theme, swings: camera.autoSessionSwings)
                    autoReviewPresentation = nil
                } : nil)
                .onDisappear {
                    camera.resumeAutoCaptureAfterReview()
                    camera.start()
                }
        }
    }

    private var captureControls: some View {
        VStack(spacing: 0) {
            Group {
                if isRecording {
                    HStack(spacing: 7) {
                        Circle().fill(.red).frame(width: 7, height: 7)
                        Text(formatDuration(recordingDuration))
                            .font(.appLabel)
                            .monospacedDigit()
                            .accessibilityIdentifier("capture-recording-timer")
                    }
                    // Level with the chips it replaces: centred in the
                    // switch's height, the row now being top-aligned.
                    .frame(maxWidth: .infinity, minHeight: CaptureControl.height)
                } else {
                    // The chips beside the switch: the frame rate, and in
                    // Auto the coach's recap ("Recap: 5"), so nothing sits
                    // over the viewfinder's centre. When large text leaves
                    // no room, the recap chip drops under the frame rate,
                    // still at the edge.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            frameRateMenu
                            if workflowMode == .auto {
                                recapChip.padding(.leading, CaptureControl.chipGap)
                            }
                            Spacer(minLength: CaptureControl.chipGap)
                            if manualCaptureEnabled { modeSwitch }
                        }
                        // The chips stay put when the switch is hidden.
                        .frame(minHeight: CaptureControl.height)
                        HStack(alignment: .top, spacing: CaptureControl.chipGap) {
                            VStack(alignment: .leading, spacing: CaptureControl.chipGap) {
                                frameRateMenu
                                if workflowMode == .auto { recapChip }
                            }
                            Spacer(minLength: 0)
                            if manualCaptureEnabled { modeSwitch }
                        }
                    }
                }
            }
            .frame(minHeight: CaptureControl.height, alignment: .top)
            .padding(.top, 8)
            .animation(.easeInOut(duration: 0.2), value: isRecording)

            if workflowMode == .auto, !isRecording {
                AutoCoachingPanel(swings: camera.autoSessionSwings, open: openAutoReview,
                                  coach: rangeCoach,
                                  listening: isOnScreen && rangePhase == .active && autoReviewPresentation == nil
                                      && camera.autoCaptureStatus.isActive,
                                  collecting: camera.autoCaptureStatus.pendingSwingCount > 0,
                                  schedule: $recapSchedule, recapIDs: $recapSwingIDs)
            } else {
                Spacer(minLength: 16)
            }

            if workflowMode == .auto {
                // The camera's picture comes first: the switch stays a plain
                // Auto / Manual toggle, and Auto's state is one small line in
                // the bottom corner beside the saved count, a red dot while
                // it listens, as a recording light would be.
                HStack(alignment: .center, spacing: 12) {
                    CaptureStatusLabel(
                        title: autoStatusTitle,
                        detail: autoStatusDetail,
                        indicator: autoStatusIndicator,
                        modelSnapshot: showCaptureModelStats && camera.autoCaptureStatus.isActive
                            ? camera.liveSwingDetection : nil
                    )
                    Spacer(minLength: 0)
                    savedSwingsButton
                        .fixedSize()
                }
                .padding(.bottom, 12)
            } else {
                HStack(spacing: 8) {
                    Group {
                        if isRecording {
                            CaptureStatusLabel(
                                title: manualStatusTitle,
                                detail: manualStatusDetail,
                                modelSnapshot: showCaptureModelStats ? camera.liveSwingDetection : nil
                            )
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RecordButton(isRecording: isRecording, action: toggleRecording)
                    Color.clear.frame(maxWidth: .infinity).frame(height: 1)
                }
                .padding(.bottom, 20)
            }
        }
        .padding(.horizontal, CaptureControl.edgeMargin)
        .foregroundStyle(.white)
    }

    /// Tapped from a step away to stop Auto: the shared Capture control
    /// height, 44 points. A plain two-way switch; Auto's state is the
    /// status line in the bottom corner.
    private var modeSwitch: some View {
        CaptureModeSwitch(
            titles: CaptureWorkflowMode.allCases.map(\.displayName),
            selectedIndex: Binding(
                get: { CaptureWorkflowMode.allCases.firstIndex(of: workflowMode) ?? 0 },
                set: { workflowMode = CaptureWorkflowMode.allCases[$0] }
            ),
            identifier: "capture-mode",
            font: CaptureControl.modeFont
        )
        .frame(width: CaptureControl.modeWidth, height: CaptureControl.height)
    }

    /// How often the coach recaps, beside the frame rate in Auto.
    private var recapChip: some View {
        CoachingCadenceChip(swings: camera.autoSessionSwings, recapIDs: $recapSwingIDs, coach: rangeCoach)
    }

    private var frameRateMenu: some View {
        Menu {
            Button("30fps HD") { camera.switchMode(to: .normal) }
            Button("60fps HD") { camera.switchMode(to: .smooth) }
            Button("120fps HD") { camera.switchMode(to: .standard) }
            Button("240fps HD") { camera.switchMode(to: .ultra) }
        } label: {
            Text("\(camera.captureMode.shortName) fps")
                .font(.appLabel)
                .lineLimit(1)
                .fixedSize()
                .captureChip()
        }
        .accessibilityIdentifier("capture-frame-rate")
        .accessibilityLabel("Frame rate, \(camera.captureMode.shortName) frames per second")
    }

    private var savedSwingsButton: some View {
        let count = camera.autoSessionSwings.count
        return Button {
            openAutoReview(AutoSwingReviewPresentation())
        } label: {
            // One compact capsule, low in the corner: the newest swing's
            // picture and the count.
            HStack(spacing: 8) {
                Group {
                    if let thumbnail = camera.autoSessionSwings.last?.thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill()
                    } else {
                        // No picture yet: a neutral glyph, so the box reads
                        // as the session's swings, not an image that failed.
                        Rectangle()
                            .fill(.white.opacity(0.12))
                            .overlay {
                                Image(systemName: "figure.golf")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                    }
                }
                .frame(width: 26, height: 34)
                .clipShape(.rect(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.white.opacity(0.5), lineWidth: 0.5))

                Text("\(count) saved").font(.appLabel.monospacedDigit())
                Image(systemName: "chevron.right").font(.appCaptionLabel)
            }
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .frame(minHeight: CaptureControl.height)
            .captureCapsuleBackground()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .opacity(count == 0 ? 0.55 : 1)
        .accessibilityLabel("Review \(count) saved swings")
        .accessibilityIdentifier("capture-saved-swings")
    }

    /// One line while Auto is armed and quiet: what it does, not that it
    /// is on (the switch says that).
    private var autoStatusTitle: String {
        if camera.autoCaptureStatus.lastErrorMessage != nil { return "Auto needs attention" }
        if camera.liveSwingDetection.status == .unavailable { return "Detection unavailable" }
        return camera.autoCaptureStatus.isActive ? "Swings save automatically" : "Auto is paused"
    }

    /// A second line only when there is news: an error, or swings saving.
    private var autoStatusDetail: String? {
        if let error = camera.autoCaptureStatus.lastErrorMessage { return error }
        if camera.liveSwingDetection.status == .unavailable {
            return camera.liveSwingDetection.primaryMessage
        }
        let pending = camera.autoCaptureStatus.pendingSwingCount
        return pending > 0 ? "Saving \(pending) swing\(pending == 1 ? "" : "s")…" : nil
    }

    /// Red while Auto listens, the usual recording light; orange when it
    /// needs attention, grey while it is off.
    private var autoStatusIndicator: Color {
        if camera.autoCaptureStatus.lastErrorMessage != nil || camera.liveSwingDetection.status == .unavailable {
            return .orange
        }
        return camera.autoCaptureStatus.isActive ? .red : .gray
    }

    private var manualStatusTitle: String {
        switch camera.liveSwingDetection.status {
        case .disabled: return "Detection off"
        case .unavailable: return "Detection unavailable"
        default: return "Detecting swings"
        }
    }

    private var manualStatusDetail: String {
        switch camera.liveSwingDetection.status {
        case .disabled, .unavailable: return "Recording video"
        default:
            let count = camera.liveSwingDetection.detectedSwingCount
            return count == 0 ? "No swings yet" : "\(count) detected"
        }
    }

    /// Manual is a setting, off by default. When it is off and the screen
    /// is still in Manual, go back to Auto. A recording in progress or
    /// waiting in Trim finishes first.
    @discardableResult
    private func leaveHiddenManual() -> Bool {
        guard isOnScreen, !manualCaptureEnabled, workflowMode == .manual,
              !isRecording, !isProcessing, currentRecordingURL == nil else { return false }
        workflowMode = .auto
        return true
    }

    private func openAutoReview(_ presentation: AutoSwingReviewPresentation) {
        guard !camera.autoSessionSwings.isEmpty else { return }
        camera.pauseAutoCaptureForReview()
        // Reviewing fully stops the camera, encoder and inference work.
        camera.stop()
        autoReviewPresentation = presentation
    }

    // MARK: - Actions

    private func handleFocusTap(viewPoint: CGPoint, cameraPoint: CGPoint) {
        guard !isRecording else { return }

        // Trigger focus
        camera.focus(at: cameraPoint)

        // Show focus indicator
        focusPoint = viewPoint
        showFocusIndicator = true

        // Hide after delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(.easeOut(duration: 0.2)) {
                showFocusIndicator = false
            }
        }
    }

    private func toggleRecording() {
        if isRecording {
            isProcessing = true
            camera.stopRecording()
            stopRecordingTimer()
            restoreIdleTimer()
        } else {
            clearCurrentRecording()
            isProcessing = false
            preventIdleTimer()
            camera.startRecording()
            startRecordingTimer()
        }
        currentRecordingURL = nil
        isRecording.toggle()
    }

    private func preventIdleTimer() {
        if previousIdleTimerDisabled == nil {
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func requestAutoCapturePhotosAccess() {
        #if DEBUG
        if UITestFixture.camera != nil { return }
        #endif
        guard ClipStoragePreference.savesToPhotos else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized else {
                camera.reportPhotosAccessUnavailable()
                return
            }
        }
    }

    private func restoreIdleTimer() {
        guard let previousIdleTimerDisabled else { return }
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        self.previousIdleTimerDisabled = nil
    }

    private func clearCurrentRecording() {
        if let url = currentRecordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentRecordingURL = nil
        currentRecordingMode = nil
        currentRecordingLensData = nil
        camera.lastRecordingURL = nil
        camera.lastRecordingSwingDetections = []
        camera.lastRecordingSwingDetectionSummary = nil
    }

    // MARK: - Timer

    private func startRecordingTimer() {
        recordingStartTime = Date()
        recordingDuration = 0
        timerCancellable = Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { _ in
                if let start = recordingStartTime {
                    recordingDuration = Date().timeIntervalSince(start)
                }
            }
    }

    private func stopRecordingTimer() {
        timerCancellable?.cancel()
        timerCancellable = nil
        recordingStartTime = nil
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        let tenths = Int((duration * 10).truncatingRemainder(dividingBy: 10))
        return String(format: "%02d:%02d.%d", minutes, seconds, tenths)
    }

}

// MARK: - Supporting Views

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                // Outer ring
                Circle()
                    .strokeBorder(Color.white, lineWidth: 3)
                    .frame(width: 76, height: 76)

                // Inner shape (circle when idle, rounded square when recording)
                if isRecording {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.red)
                        .frame(width: 29, height: 29)
                } else {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 62, height: 62)
                }
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isRecording)
        .accessibilityLabel(isRecording ? "Stop recording" : "Start recording")
    }
}

struct FocusIndicatorView: View {
    @State private var scale: CGFloat = 1.5
    @State private var opacity: Double = 1.0

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .stroke(Color.yellow, lineWidth: 2)
            .frame(width: 70, height: 70)
            .scaleEffect(scale)
            .opacity(opacity)
            .onAppear {
                withAnimation(.easeOut(duration: 0.3)) {
                    scale = 1.0
                }
                withAnimation(.easeOut(duration: 0.8).delay(0.7)) {
                    opacity = 0.5
                }
            }
    }
}

private struct CaptureStatusLabel: View {
    let title: String
    let detail: String?
    var indicator: Color? = nil
    var modelSnapshot: LiveSwingDetectionSnapshot? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                if let indicator {
                    Circle().fill(indicator).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.appLabel)
                    .accessibilityIdentifier("capture-status-title")
            }
            if let detail {
                Text(detail)
                    .font(.appCaption)
                    .foregroundStyle(.white.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture-status-detail")
            }

            if let snapshot = modelSnapshot,
               snapshot.status != .disabled, snapshot.status != .unavailable {
                Text(snapshot.processedFrameCount > 0
                     ? String(format: "%.1f fps / %.0f ms", snapshot.effectiveSampleFPS, snapshot.averageProcessingTimeMS)
                     : "Waiting for model…")
                    .font(.appCaption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.65))
                    .accessibilityIdentifier("capture-model-stats")
            }
        }
        // Plain text over the live picture: a soft shadow keeps it legible on sky.
        .shadow(color: .black.opacity(0.6), radius: 2)
    }
}

#Preview {
    CaptureView()
}
