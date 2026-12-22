import AVFoundation
import AppKit
import QuartzCore

struct CameraSignal {
    var video: CMSampleBuffer?
    var videoTime = -Double.infinity
    var audioTime = -Double.infinity
    var level: Float = -160
    var failure: String?
    func ready(at time: Double) -> Bool {
        failure == nil && video?.imageBuffer != nil && time - videoTime < 1 && time - audioTime < 1
    }
    var ready: Bool { ready(at: CACurrentMediaTime()) }
    var description: String {
        if let failure { return failure }
        guard let pixel = video?.imageBuffer, CACurrentMediaTime() - videoTime < 1 else { return "映像信号待ち" }
        guard ready else { return "カメラ音声信号待ち" }
        return "\(CVPixelBufferGetWidth(pixel)) × \(CVPixelBufferGetHeight(pixel))"
    }
}

protocol CameraSource: AnyObject {
    var name: String { get }
    var audioName: String { get }
    var signal: CameraSignal { get }
    func routeAudio(enabled: Bool, uid: String?)
    func stop()
}

// Session work never runs on the UI thread. Keep just the newest video sample.
final class CaptureFeed: NSObject, CameraSource, AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let name: String
    let audioName: String
    private let control = DispatchQueue(label:"player.capture.control",qos:.userInitiated)
    private let samples = DispatchQueue(label:"player.capture.samples",qos:.userInteractive)
    private let session = AVCaptureSession()
    private let speaker = AVCaptureAudioPreviewOutput()
    private let lock = NSLock()
    private var latest = CameraSignal()
    private var stopped = false
    private var requested = false
    private var destination: String?
    var signal: CameraSignal { lock.withLock { latest } }

    init(camera: AVCaptureDevice, audio: AVCaptureDevice) {
        name = camera.localizedName
        audioName = audio.localizedName
        super.init()
        control.async { [self] in
            do { try configure(camera, audio) }
            catch { lock.withLock { latest.failure = error.localizedDescription } }
        }
    }

    private func configure(_ camera: AVCaptureDevice, _ audio: AVCaptureDevice) throws {
        let video = AVCaptureVideoDataOutput()
        let meter = AVCaptureAudioDataOutput()
        speaker.volume = 0
        session.beginConfiguration()
        do {
            let input = try AVCaptureDeviceInput(device:camera)
            guard session.canAddInput(input) else { throw Failure.input }
            session.addInput(input)
            if !input.ports.contains(where: { $0.mediaType == .audio }) {
                let microphone = try AVCaptureDeviceInput(device:audio)
                guard session.canAddInput(microphone) else { throw Failure.input }
                session.addInput(microphone)
            }
            if session.canSetSessionPreset(.hd4K3840x2160) { session.sessionPreset = .hd4K3840x2160 }
            else if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
            video.alwaysDiscardsLateVideoFrames = true
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
                                   kCVPixelBufferMetalCompatibilityKey as String:true]
            for output: AVCaptureOutput in [video, meter, speaker] {
                guard session.canAddOutput(output) else { throw Failure.output }
                session.addOutput(output)
            }
            guard video.connection(with:.video) != nil, meter.connection(with:.audio) != nil,
                  speaker.connection(with:.audio) != nil else { throw Failure.output }
            video.setSampleBufferDelegate(self,queue:samples)
            meter.setSampleBufferDelegate(self,queue:samples)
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
        case input, output, start
        var errorDescription: String? {
            switch self {
            case .input: return "カメラと音声入力を開けません。ほかのアプリで使用中か確認してください。"
            case .output: return "映像と音声を同時に取得できません。入力機器を確認してください。"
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

    func routeAudio(enabled: Bool, uid: String?) {
        let changed = lock.withLock {
            guard !stopped, requested != enabled || destination != uid else { return false }
            requested = enabled; destination = uid
            return true
        }
        guard changed else { return }
        control.async { [self] in
            let state = lock.withLock { (requested && !stopped,destination) }
            speaker.volume = 0
            if state.0 {
                speaker.outputDeviceUniqueID = state.1
                speaker.volume = 1
            }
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
