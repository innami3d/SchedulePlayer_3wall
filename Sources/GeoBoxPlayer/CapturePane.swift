import SwiftUI
import AVFoundation

struct InputPreview: NSViewRepresentable {
    let sample: CMSampleBuffer?
    func makeNSView(context: Context) -> VideoSurface { VideoSurface(frame:.zero) }
    func updateNSView(_ view: VideoSurface, context: Context) { view.showCamera(sample) }
}

struct CapturePane: View {
    @ObservedObject var engine: PlaybackEngine
    @ObservedObject var store: PlayerStore
    @State private var cameras: [AVCaptureDevice] = []
    @State private var microphones: [AVCaptureDevice] = []
    @State private var videoID = ""
    @State private var audioID = ""
    @State private var audioAllowed = false
    @State private var busy = false
    @State private var message = ""
    @State private var request: UUID?
    @State private var confirm = false

    private var video: AVCaptureDevice? { cameras.first { $0.uniqueID == videoID } }
    private var audio: AVCaptureDevice? {
        guard audioAllowed, !audioID.isEmpty else { return nil }
        if let video, video.uniqueID == audioID { return video }
        return microphones.first { $0.uniqueID == audioID }
    }
    private var staged: CameraSource? { engine.candidate }
    private var live: Bool { staged != nil && engine.camera === staged && !engine.blackout }

    private func discover(enableAudio: Bool = false) {
        let token = UUID()
        request = token
        busy = true
        message = "アクセス許可を確認中…"
        Task { @MainActor in
            defer { if request == token { busy = false } }
            guard await AVCaptureDevice.requestAccess(for:.video), request == token else {
                message = "システム設定 → プライバシーとセキュリティでカメラを許可してください。"
                return
            }
            let allowed: Bool
            if enableAudio {
                allowed = await AVCaptureDevice.requestAccess(for:.audio)
            } else {
                allowed = AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
            }
            guard request == token else { return }
            let devices = await Task.detached {
                let video = AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.external,.continuityCamera],
                                                             mediaType:.video,position:.unspecified).devices
                let audio = allowed ? AVCaptureDevice.DiscoverySession(deviceTypes:[.microphone,.external],
                                                             mediaType:.audio,position:.unspecified).devices : []
                return (video,audio)
            }.value
            guard request == token, !store.locked, !engine.controlWindowClosed else { return }
            cameras = devices.0
            microphones = devices.1
            audioAllowed = allowed
            let current = cameras.first { $0.uniqueID == videoID }
            selectCamera(current?.uniqueID ?? cameras.first?.uniqueID ?? "")
            message = cameras.isEmpty ? "カメラが見つかりません。接続後に再検出してください。" : ""
            if enableAudio && !allowed { message = "マイクの許可がありません。映像のみで使用できます。" }
        }
    }

    private func selectCamera(_ id: String) {
        engine.cue(nil)
        videoID = id
        audioID = ""
        guard audioAllowed, let camera = cameras.first(where: { $0.uniqueID == id }) else { return }
        if camera.hasMediaType(.audio) { audioID = id; return }
        let linked = Set(camera.linkedDevices.map(\.uniqueID))
        let matches = microphones.filter { linked.contains($0.uniqueID) || $0.uniqueID == id }
        if matches.count == 1 { audioID = matches[0].uniqueID }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text("カメラ入力").font(.title2.bold())
                Spacer()
                if live { Text(engine.videoVisible ? "現在の入力" : "信号待ち").foregroundStyle(engine.videoVisible ? Color.green : .orange) }
                else {
                    Button("この入力に切り替える") { confirm = true }
                        .buttonStyle(.borderedProminent).disabled(!engine.canTake || store.locked || busy)
                }
            }
            Text("切り替えると予定の映像とBGMが止まります。音声なしでも映像を送出できます。")
                .foregroundStyle(.secondary)
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:10) {
                    let signal = staged?.signal
                    InputPreview(sample:signal?.ready == true ? signal?.video : nil)
                        .aspectRatio(16/9,contentMode:.fit)
                        .clipShape(RoundedRectangle(cornerRadius:10))
                        .overlay {
                            if signal?.ready != true {
                                Text(signal?.description ?? "入力プレビュー").foregroundStyle(.white).padding()
                            }
                        }
                    Text(staged?.name ?? "カメラ未選択").font(.headline)
                    Text(signal?.description ?? "機器を検出してプレビューを開始してください。")
                        .foregroundStyle(.secondary)
                    if let staged {
                        CaptureFader(source:staged,signal:staged.signal,mix:staged.mix,
                                     label:staged === engine.camera ? "送出" : "プレビュー",locked:store.locked)
                    }
                    if let liveCamera = engine.camera, liveCamera !== staged {
                        CaptureFader(source:liveCamera,signal:liveCamera.signal,mix:liveCamera.mix,
                                     label:"送出",locked:store.locked)
                    }
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:12) {
                    Button(cameras.isEmpty ? "カメラを検出" : "入力機器を再検出",systemImage:"arrow.clockwise") { discover() }
                        .disabled(busy)
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    if !cameras.isEmpty {
                        Picker("映像",selection:Binding(get:{videoID},set:selectCamera)) {
                            ForEach(cameras,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                        }
                        if audioAllowed {
                            Picker("音声",selection:Binding(get:{audioID},set:{ audioID = $0; engine.cue(nil) })) {
                                Text("音声なし").tag("")
                                if let video, video.hasMediaType(.audio) {
                                    Text("カメラ内蔵音声").tag(video.uniqueID)
                                } else {
                                    ForEach(microphones,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                                }
                            }
                        } else {
                            Text("音声なし").foregroundStyle(.secondary)
                            Button("音声入力を有効にする") { discover(enableAudio:true) }.disabled(busy)
                        }
                        Text("映像だけなら「音声なし」のまま開始できます。音声を使う場合はカメラに対応する入力を選択します。")
                            .font(.caption).foregroundStyle(.secondary)
                        if staged == nil {
                            Button("プレビュー開始") {
                                if let video { engine.cue(CaptureFeed(camera:video,audio:audio)) }
                            }.disabled(video == nil || busy)
                        } else if staged !== engine.camera {
                            Button("プレビュー停止") { engine.cue(nil) }
                        }
                    }
                }.frame(width:242,alignment:.leading).padding().background(.quaternary,in:RoundedRectangle(cornerRadius:10))
                    .disabled(store.locked)
            }
            if engine.camera != nil {
                Text("現在の入力を終了するには、スケジューラで「現在の予定に戻す」を押してください。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(24)
        .onAppear { if engine.candidate == nil { engine.cue(engine.camera) } }
        .onDisappear { request = nil; engine.cue(engine.camera) }
        .alert("カメラ入力に切り替えますか？",isPresented:$confirm) {
            Button("キャンセル",role:.cancel) {}
            Button("切り替える") {
                if engine.canTake { engine.takeCamera() }
                else { store.error = "映像信号とロック状態を確認してください。" }
            }
        } message: {
            if let staged, let audioName = staged.audioName {
                Text("映像　\(staged.name)\n音声　\(audioName)　\(staged.mix.display)\n音声信号が届くと設定音量で出力します。")
            } else {
                Text("映像　\(staged?.name ?? "")\n音声なしで送出します。")
            }
        }
    }
}

private struct CaptureFader: View {
    let source: CameraSource
    let signal: CameraSignal
    @ObservedObject var mix: CaptureMix
    let label: String
    let locked: Bool

    var body: some View {
        if let name = source.audioName {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Label(label + " · " + name,systemImage:"waveform").lineLimit(1)
                    Spacer()
                    Text(signal.audioReady ? "入力レベル" : "音声信号待ち").font(.caption).foregroundStyle(.secondary)
                }
                ProgressView(value:signal.audioReady ? max(0,min(60,Double(signal.level)+60)) : 0,total:60)
                    .tint(.green).accessibilityLabel("入力レベル")
                HStack(spacing:8) {
                    Button { mix.muted.toggle() } label: {
                        Image(systemName:mix.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }.help(mix.muted ? "ミュート解除" : "ミュート")
                    Slider(value:$mix.decibels,in:-60...0,step:0.5)
                        .accessibilityLabel(label + "音量")
                    Text(mix.muted ? "ミュート" : mix.display)
                        .monospacedDigit().frame(width:72,alignment:.trailing)
                }.disabled(locked)
            }.padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
        } else {
            Label(label + " · 音声なし",systemImage:"speaker.slash").foregroundStyle(.secondary)
        }
    }
}
