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
    @State private var busy = false
    @State private var message = ""
    @State private var request: UUID?
    @State private var confirm = false

    private var video: AVCaptureDevice? { cameras.first { $0.uniqueID == videoID } }
    private var audio: AVCaptureDevice? {
        if let video, video.hasMediaType(.audio) { return video }
        return microphones.first { $0.uniqueID == audioID }
    }
    private var staged: CameraSource? { engine.candidate }
    private var live: Bool { staged != nil && engine.camera === staged && !engine.blackout }

    private func discover() {
        let token = UUID()
        request = token
        busy = true
        message = "アクセス許可を確認中…"
        Task { @MainActor in
            defer { if request == token { busy = false } }
            guard await AVCaptureDevice.requestAccess(for:.video), request == token,
                  await AVCaptureDevice.requestAccess(for:.audio), request == token else {
                message = "システム設定 → プライバシーとセキュリティでカメラとマイクを許可してください。"
                return
            }
            let devices = await Task.detached {
                let video = AVCaptureDevice.DiscoverySession(deviceTypes:[.builtInWideAngleCamera,.external,.continuityCamera],
                                                             mediaType:.video,position:.unspecified).devices
                let audio = AVCaptureDevice.DiscoverySession(deviceTypes:[.microphone,.external],
                                                             mediaType:.audio,position:.unspecified).devices
                return (video,audio)
            }.value
            guard request == token, !store.locked, !engine.controlWindowClosed else { return }
            cameras = devices.0
            microphones = devices.1
            selectCamera(cameras.first?.uniqueID ?? "")
            message = cameras.isEmpty ? "カメラが見つかりません。接続後に再検出してください。" : ""
        }
    }

    private func selectCamera(_ id: String) {
        engine.cue(nil)
        videoID = id
        audioID = ""
        guard let camera = cameras.first(where: { $0.uniqueID == id }) else { return }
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
            Text("プレビュー中の入力音声は送出されません。切り替えると予定の映像とBGMが止まり、カメラの映像と音声が流れます。")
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
                    if let signal, let staged {
                        Label(staged.audioName,systemImage:"waveform")
                        ProgressView(value:signal.ready ? max(0,min(60,Double(signal.level)+60)) : 0,total:60)
                            .tint(.green)
                    }
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:12) {
                    Button(cameras.isEmpty ? "カメラと音声入力を検出" : "入力機器を再検出",systemImage:"arrow.clockwise") { discover() }
                        .disabled(busy)
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                    if !cameras.isEmpty {
                        Picker("映像",selection:Binding(get:{videoID},set:selectCamera)) {
                            ForEach(cameras,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                        }
                        if video?.hasMediaType(.audio) == true {
                            Text("機器内蔵の音声入力を使用")
                        } else {
                            Picker("音声",selection:Binding(get:{audioID},set:{ audioID = $0; engine.cue(nil) })) {
                                Text("対応する入力を選択").tag("")
                                ForEach(microphones,id:\.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                            }
                        }
                        Text("カメラやHDMI入力に対応する音声を選択してください。別のマイクには自動で切り替わりません。")
                            .font(.caption).foregroundStyle(.secondary)
                        if staged == nil {
                            Button("プレビュー開始") {
                                if let video, let audio { engine.cue(CaptureFeed(camera:video,audio:audio)) }
                            }.disabled(video == nil || audio == nil || busy)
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
                else { store.error = "映像・音声信号とロック状態を確認してください。" }
            }
        } message: {
            Text("映像　\(staged?.name ?? "")\n音声　\(staged?.audioName ?? "")\nスピーカーとマイクのハウリングに注意してください。")
        }
    }
}
