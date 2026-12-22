import AVFoundation
import AppKit
import QuartzCore
import Combine

// Keep the cue level independent of the source currently on air.
@MainActor
final class CaptureMix: ObservableObject {
    @Published var decibels = 0.0
    @Published var muted = false
    var gain: Float {
        guard !muted, decibels.isFinite, decibels > -60 else { return 0 }
        return Float(pow(10, min(0,decibels) / 20))
    }
    var display: String {
        gain == 0 ? "−∞ dB" : String(format:"%.1f dB",decibels)
    }
}

struct CameraSignal {
    var video: CMSampleBuffer?
    var videoTime = -Double.infinity
    var audioTime = -Double.infinity
    var level: Float = -160
    var failure: String?
    func ready(at time: Double) -> Bool {
        failure == nil && video?.imageBuffer != nil && time - videoTime < 1
    }
    var ready: Bool { ready(at: CACurrentMediaTime()) }
    var audioReady: Bool { failure == nil && CACurrentMediaTime() - audioTime < 1 }
    var description: String {
        if let failure { return failure }
        guard let pixel = video?.imageBuffer, CACurrentMediaTime() - videoTime < 1 else { return "映像信号待ち" }
        return "\(CVPixelBufferGetWidth(pixel)) × \(CVPixelBufferGetHeight(pixel))"
    }
}

protocol CameraSource: AnyObject {
    var name: String { get }
    var audioName: String? { get }
    @MainActor var mix: CaptureMix { get }
    var signal: CameraSignal { get }
    func routeAudio(gain: Float, uid: String?)
    func stop()
}

// Session work never runs on the UI thread. Keep just the newest video sample.
final class CaptureFeed: NSObject, CameraSource, AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let name: String
    let audioName: String?
    @MainActor let mix = CaptureMix()
    private let control = DispatchQueue(label:"player.capture.control",qos:.userInitiated)
    private let samples = DispatchQueue(label:"player.capture.samples",qos:.userInteractive)
    private let session = AVCaptureSession()
    private let speaker = AVCaptureAudioPreviewOutput()
    private let lock = NSLock()
    private var latest = CameraSignal()
    private var stopped = false
    private var requested: Float = 0
    private var destination: String?
    private var appliedDestination: String? // control queue only
    var signal: CameraSignal { lock.withLock { latest } }

    @MainActor init(camera: AVCaptureDevice, audio: AVCaptureDevice?) {
        name = camera.localizedName
        audioName = audio?.localizedName
        let cameraID = camera.uniqueID, audioID = audio?.uniqueID
        super.init()
        control.async { [self] in
            do {
                guard let input = AVCaptureDevice(uniqueID:cameraID) else { throw Failure.input }
                let sound = audioID.flatMap { AVCaptureDevice(uniqueID:$0) }
                guard audioID == nil || sound != nil else { throw Failure.audio }
                try configure(input, sound)
            }
            catch { lock.withLock { latest.failure = error.localizedDescription } }
        }
    }

    private func configure(_ camera: AVCaptureDevice, _ audio: AVCaptureDevice?) throws {
        let video = AVCaptureVideoDataOutput()
        let meter = AVCaptureAudioDataOutput()
        speaker.volume = 0
        session.beginConfiguration()
        do {
            let input = try AVCaptureDeviceInput(device:camera)
            guard session.canAddInput(input) else { throw Failure.input }
            session.addInput(input)
            let embedded = input.ports.filter { $0.mediaType == .audio }
            if audio?.uniqueID != camera.uniqueID {
                for port in embedded { port.isEnabled = false }
            }
            if let audio, audio.uniqueID != camera.uniqueID {
                let microphone = try AVCaptureDeviceInput(device:audio)
                guard session.canAddInput(microphone) else { throw Failure.input }
                session.addInput(microphone)
            }
            if session.canSetSessionPreset(.hd4K3840x2160) { session.sessionPreset = .hd4K3840x2160 }
            else if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
            video.alwaysDiscardsLateVideoFrames = true
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
                                   kCVPixelBufferMetalCompatibilityKey as String:true]
            guard session.canAddOutput(video) else { throw Failure.output }
            session.addOutput(video)
            guard video.connection(with:.video) != nil else { throw Failure.output }
            video.setSampleBufferDelegate(self,queue:samples)
            if audio != nil {
                for output: AVCaptureOutput in [meter, speaker] {
                    guard session.canAddOutput(output) else { throw Failure.audio }
                    session.addOutput(output)
                }
                guard meter.connection(with:.audio) != nil, speaker.connection(with:.audio) != nil else {
                    throw Failure.audio
                }
                meter.setSampleBufferDelegate(self,queue:samples)
            }
        } catch {
            session.commitConfiguration()
            throw error
        }
        session.commitConfiguration()
        guard !lock.withLock({ stopped }) else { return }
        session.startRunning()
        if !session.isRunning { throw Failure.start }
    }

    private enum Failure: LocalizedError {
        case input, output, audio, start
        var errorDescription: String? {
            switch self {
            case .input: return "カメラと音声入力を開けません。ほかのアプリで使用中か確認してください。"
            case .output: return "映像入力を取得できません。入力機器を確認してください。"
            case .audio: return "音声を取得できません。「音声なし」で映像だけ使用できます。"
            case .start: return "カメラを開始できません。接続とアクセス許可を確認してください。"
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer), sampleBuffer.numSamples > 0 else { return }
        let now = CACurrentMediaTime()
        if output is AVCaptureVideoDataOutput {
            guard sampleBuffer.imageBuffer != nil else { return }
            if let list = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary:true), CFArrayGetCount(list) > 0 {
                let dict = unsafeBitCast(CFArrayGetValueAtIndex(list,0),to:CFMutableDictionary.self)
                CFDictionarySetValue(dict,Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            lock.withLock {
                guard !stopped else { return }
                latest.video = sampleBuffer
                latest.videoTime = now
            }
        } else {
            let level = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
            lock.withLock {
                guard !stopped else { return }
                latest.audioTime = now
                latest.level = level.isFinite ? level : -160
            }
        }
    }

    func routeAudio(gain: Float, uid: String?) {
        guard audioName != nil else { return }
        let changed = lock.withLock {
            guard !stopped, requested != gain || destination != uid else { return false }
            requested = gain; destination = uid
            return true
        }
        guard changed else { return }
        control.async { [self] in
            let state = lock.withLock { (stopped ? Float.zero : requested, destination) }
            // Do not disconnect or momentarily mute the device on every slider step.
            if state.0 > 0 && appliedDestination != state.1 {
                speaker.volume = 0
                speaker.outputDeviceUniqueID = state.1
                appliedDestination = state.1
            }
            speaker.volume = state.0
        }
    }

    func stop() {
        lock.withLock { stopped = true; latest = CameraSignal() }
        control.async { [self] in
            speaker.volume = 0
            if session.isRunning { session.stopRunning() }
        }
    }
}
