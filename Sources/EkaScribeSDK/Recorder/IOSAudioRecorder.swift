@preconcurrency import AVFoundation
import Foundation
#if os(iOS)
import CallKit
#endif

final class IOSAudioRecorder: AudioRecorder {
    private let engine = AVAudioEngine()
    private let config: RecorderConfig
    private let logger: Logger
    private var frameIndex: Int = 0
    private var isPaused = false
    /// Resuming runs off the main thread, so a stop can arrive while the mic is still being reactivated.
    private let resumeStopLock = NSLock()
    private var isStopped = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    // Pre-allocated buffers reused in the real-time tap callback
    private var convertedBuffer: AVAudioPCMBuffer?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?

    var onFrame: ((AudioFrame) -> Void)?
    var onAudioFocusChanged: ((Bool) -> Void)?
    var onEvent: ((SessionEventName, EventType, String, [String: String]) -> Void)?

    init(config: RecorderConfig, logger: Logger) {
        self.config = config
        self.logger = logger
    }

    func start() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if Self.isOnCall {
            throw ScribeException(code: .microphoneBusy, message: "You're on a call. End the call, then start recording.")
        }
        guard session.isInputAvailable else {
            throw ScribeException(code: .microphoneUnavailable, message: "No microphone is available. Connect a microphone and try again.")
        }
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio)
            try session.setPreferredSampleRate(Double(config.sampleRate))
            try session.setActive(true)
        } catch {
            throw Self.microphoneError(from: error)
        }
        emitMicInfo(eventName: .micSelected)
        registerObservers()
        #endif

        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)

        // Target format: 16kHz mono Float32
        guard let tgtFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(config.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw ScribeException(code: .recorderSetupFailed, message: "Failed to create target audio format")
        }
        targetFormat = tgtFormat

        let needsConversion = hwFormat.sampleRate != tgtFormat.sampleRate
            || hwFormat.channelCount != tgtFormat.channelCount

        if needsConversion {
            converter = AVAudioConverter(from: hwFormat, to: tgtFormat)
            guard converter != nil else {
                throw ScribeException(code: .recorderSetupFailed, message: "Failed to create AVAudioConverter from \(hwFormat) to \(tgtFormat)")
            }
            // Size output capacity to handle the largest possible input burst at this rate ratio
            let maxOutputFrames: AVAudioFrameCount = 4096
            convertedBuffer = AVAudioPCMBuffer(pcmFormat: tgtFormat, frameCapacity: maxOutputFrames)
        }

        installAudioTap()
        engine.prepare()
        do {
            try engine.start()
        } catch {
            throw Self.microphoneError(from: error)
        }
        logger.info("Recorder", "Started recording: hw=\(hwFormat.sampleRate)Hz → target=\(config.sampleRate)Hz, needsConversion=\(needsConversion)")
    }

    #if os(iOS)
    /// True while a phone or VoIP call is in progress; the system keeps the mic for the call.
    private static var isOnCall: Bool {
        CXCallObserver().calls.contains { !$0.hasEnded }
    }
    #endif

    /// Turns an audio session or engine failure into an error that says why the mic can't be used.
    private static func microphoneError(from error: Error) -> ScribeException {
        let nsError = error as NSError
        #if os(iOS)
        let busyCodes: Set<Int> = [
            AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
            AVAudioSession.ErrorCode.insufficientPriority.rawValue,
            AVAudioSession.ErrorCode.isBusy.rawValue,
            AVAudioSession.ErrorCode.cannotStartRecording.rawValue,
            AVAudioSession.ErrorCode.siriIsRecording.rawValue
        ]
        if busyCodes.contains(nsError.code) || isOnCall {
            return ScribeException(
                code: .microphoneBusy,
                message: "The microphone is being used by a call or another app. Close it, then start recording.",
                cause: error
            )
        }
        if !AVAudioSession.sharedInstance().isInputAvailable {
            return ScribeException(code: .microphoneUnavailable, message: "No microphone is available. Connect a microphone and try again.", cause: error)
        }
        #endif
        return ScribeException(code: .recorderSetupFailed, message: "The microphone couldn't start. Try again.", cause: error)
    }

    private func installAudioTap() {
        let input = engine.inputNode
        input.removeTap(onBus: 0)

        let conv = converter
        let outBuf = convertedBuffer
        let hwFormat = input.outputFormat(forBus: 0)

        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(config.frameSize), format: hwFormat) { [weak self] buffer, _ in
            guard let self, !self.isPaused else { return }

            let pcm: [Int16]

            if let conv, let outBuf {
                // Reset output buffer length for reuse
                outBuf.frameLength = 0

                nonisolated(unsafe) var allConsumed = false
                let inputBuffer = buffer
                var error: NSError?
                conv.convert(to: outBuf, error: &error) { _, outStatus in
                    if allConsumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    allConsumed = true
                    outStatus.pointee = .haveData
                    return inputBuffer
                }

                guard error == nil else { return }
                pcm = Self.floatBufferToInt16(outBuf)
            } else {
                pcm = Self.floatBufferToInt16(buffer)
            }

            guard !pcm.isEmpty else { return }

            let sumOfSquares = pcm.reduce(0.0) { $0 + Double($1) * Double($1) }
            let rms = sqrt(sumOfSquares / Double(pcm.count))
            self.logger.debug("Recorder-Frame", "Frame \(self.frameIndex) RMS=\(String(format: "%.2f", rms))")

            let frame = AudioFrame(
                pcm: pcm,
                timestampMs: Int(Date().timeIntervalSince1970 * 1000),
                sampleRate: self.config.sampleRate,
                frameIndex: self.frameIndex
            )
            self.frameIndex += 1
            self.onFrame?(frame)
        }
    }

    private static func floatBufferToInt16(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let channelData = buffer.floatChannelData?[0] else { return [] }
        let count = Int(buffer.frameLength)
        // Use unsafeUninitializedCapacity to avoid per-element append overhead
        return [Int16](unsafeUninitializedCapacity: count) { ptr, initializedCount in
            for i in 0..<count {
                let scaled = Int32(channelData[i] * 32767.0)
                ptr[i] = Int16(clamping: max(Int32(Int16.min), min(Int32(Int16.max), scaled)))
            }
            initializedCount = count
        }
    }

    func stop() {
        resumeStopLock.lock()
        defer { resumeStopLock.unlock() }
        isStopped = true
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        convertedBuffer = nil

        #if os(iOS)
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            routeChangeObserver = nil
        }
        do {
            try AVAudioSession.sharedInstance().setActive(false)
        } catch {
            logger.warn("Recorder", "Failed to deactivate AVAudioSession", error)
        }
        #endif
    }

    func pause() {
        isPaused = true
    }

    /// Throws when the mic still can't be used (a call is on, or another app holds it),
    /// leaving the recorder paused.
    func resume() throws {
        resumeStopLock.lock()
        defer { resumeStopLock.unlock() }
        // Already ended or cancelled: turning the mic back on would leave it running with no session.
        guard !isStopped else { return }
        #if os(iOS)
        if Self.isOnCall {
            throw ScribeException(code: .microphoneBusy, message: "You're on a call. End the call, then resume recording.")
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            logger.error("Recorder", "Failed to reactivate AVAudioSession on resume", error)
            throw Self.microphoneError(from: error)
        }
        #endif

        let input = engine.inputNode
        let newHwFormat = input.outputFormat(forBus: 0)

        guard newHwFormat.sampleRate > 0, newHwFormat.channelCount > 0 else {
            logger.warn("Recorder", "Invalid hardware format on resume: \(newHwFormat)")
            throw ScribeException(code: .microphoneUnavailable, message: "No microphone is available. Connect a microphone and try again.")
        }

        if let tgtFormat = targetFormat {
            let needsConversion = newHwFormat.sampleRate != tgtFormat.sampleRate
                || newHwFormat.channelCount != tgtFormat.channelCount

            if needsConversion {
                converter = AVAudioConverter(from: newHwFormat, to: tgtFormat)
                if convertedBuffer == nil {
                    convertedBuffer = AVAudioPCMBuffer(pcmFormat: tgtFormat, frameCapacity: 4096)
                }
            } else {
                converter = nil
                convertedBuffer = nil
            }
        }

        installAudioTap()

        if !engine.isRunning {
            do {
                engine.prepare()
                try engine.start()
                logger.info("Recorder", "Audio engine restarted on resume")
            } catch {
                logger.error("Recorder", "Failed to restart audio engine on resume", error)
                throw Self.microphoneError(from: error)
            }
        }
        isPaused = false
    }

    #if os(iOS)
    private func registerObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard
                let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: typeValue)
            else {
                return
            }

            switch type {
            case .began:
                self?.onAudioFocusChanged?(false)
            case .ended:
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                self?.onAudioFocusChanged?(options.contains(.shouldResume))
            @unknown default:
                break
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            guard let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
            else { return }

            switch reason {
            case .oldDeviceUnavailable, .newDeviceAvailable:
                handleRouteChange()
            default:
                break
            }
        }
    }

    private func handleRouteChange() {
        guard engine.isRunning else {
            logger.warn("Recorder", "Audio engine stopped during route change, attempting restart")
            do {
                try engine.start()
            } catch {
                logger.error("Recorder", "Failed to restart audio engine after route change", error)
                return
            }
            return
        }

        let input = engine.inputNode
        // The hardware format can momentarily be 0 channels during switch; fallback if invalid
        let newHwFormat = input.outputFormat(forBus: 0)
        guard newHwFormat.sampleRate > 0 && newHwFormat.channelCount > 0 else {
            logger.warn("Recorder", "Invalid hardware format during route change: \(newHwFormat)")
            return
        }

        guard let tgtFormat = targetFormat else { return }

        let needsConversion = newHwFormat.sampleRate != tgtFormat.sampleRate
            || newHwFormat.channelCount != tgtFormat.channelCount

        // Recreate converter if hardware format changed
        if needsConversion {
            converter = AVAudioConverter(from: newHwFormat, to: tgtFormat)
            if converter == nil {
                logger.error("Recorder", "Failed to create AVAudioConverter after route change")
            }
            if convertedBuffer == nil {
                convertedBuffer = AVAudioPCMBuffer(pcmFormat: tgtFormat, frameCapacity: 4096)
            }
        } else {
            converter = nil
            convertedBuffer = nil
        }

        // Reinstall tap with updated converter
        // In rare route changes (e.g., Bluetooth disconnects), installing a tap or restarting the engine throws.
        // Swift does not always gracefully catch underlying CoreAudio C++ exceptions, 
        // but try-catching engine operations where possible minimizes crashes.
        do {
            input.removeTap(onBus: 0)
            installAudioTap()
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            logger.info("Recorder", "Audio route changed: new hw=\(newHwFormat.sampleRate)Hz, needsConversion=\(needsConversion)")
            emitMicInfo(eventName: .micRouteChanged)
        } catch {
            logger.error("Recorder", "Failed to reinstall tap/restart engine after route change", error)
        }
    }

    private func emitMicInfo(eventName: SessionEventName) {
        let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
        guard let port = inputs.first else {
            onEvent?(eventName, .info, "No active input route", [:])
            return
        }
        let metadata: [String: String] = [
            "portName": port.portName,
            "portType": port.portType.rawValue,
            "portUid": port.uid,
            "channels": "\(port.channels?.count ?? 0)"
        ]
        let message = "Mic: \(port.portName) (\(port.portType.rawValue))"
        onEvent?(eventName, .info, message, metadata)
        logger.info("Recorder", "\(eventName.rawValue): \(message)")
    }
    #endif
}
