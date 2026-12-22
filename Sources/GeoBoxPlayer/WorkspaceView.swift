import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PlayerCore

struct WorkspaceView: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var engine: PlaybackEngine
    @ObservedObject var library: MediaLibrary
    @ObservedObject var remote: RemoteLink
    @State var capture = false
    @State private var settings: SettingsPage?
    @State private var confirmReturn = false
    @State private var confirmBlack = false
    @State private var expandLists = true
    @State private var showTest = false
    private enum SettingsPage: String, Identifiable {
        case output, project
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing:0) {
            header
            Divider()
            HSplitView {
                sidebar.frame(minWidth:200,idealWidth:222,maxWidth:275)
                VStack(spacing:0) {
                    if !capture && engine.camera != nil {
                        HStack {
                            Text(engine.blackout ? "黒画面・無音 · 予定の再生は停止中" : "カメラを選択中 · 予定の再生は停止中").foregroundStyle(.orange)
                            Spacer()
                            Button("現在の予定に戻す") { confirmReturn = true }
                                .buttonStyle(.borderedProminent).disabled(store.locked)
                        }.padding()
                    }
                    ScrollView {
                        if capture {
                            CapturePane(engine:engine,store:store)
                        } else if store.showingScheduler {
                            SchedulerSettingsView(store:store)
                        } else if store.showingProject || store.selectedPlaylist == nil {
                            TodayPanel(store:store,engine:engine)
                        } else {
                            PlaylistEditor(store:store,engine:engine,library:library)
                        }
                    }
                    .id(capture ? "capture" : store.showingScheduler ? "scheduler" : store.showingProject ? "today" : store.selectedPlaylistID?.uuidString ?? "today")
                }.frame(minWidth:670,maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            if !capture { FormatWarnings(library:library,project:store.project) }
            outputPreview
        }
        .background(Color(red:0.075,green:0.085,blue:0.098))
        .preferredColorScheme(.dark)
        .environment(\.colorScheme,.dark)
        .background { if !capture { KeyEventBridge(store:store) } }
        .sheet(item:$settings) { page in
            VStack(spacing:0) {
                ProjectSettingsView(store:store,devices:store.devices,walls:engine.walls,outputOnly:page == .output)
                Divider()
                HStack {
                    if page == .output {
                        Button("画面番号を確認") { showTest = true }
                            .disabled(store.locked || engine.walls.active || engine.camera != nil)
                    } else {
                        Button("開く…") { settings = nil; store.openProject() }.disabled(store.locked)
                        Button("名前を付けて保存…") { store.save(as:true) }.disabled(store.locked)
                    }
                    Spacer()
                    Button("閉じる") { settings = nil }.keyboardShortcut(.defaultAction)
                }.padding()
            }.frame(width:700,height:565)
            .sheet(isPresented:$showTest) { DisplayTestSheet(test:engine.displayTest,engine:engine) }
        }
        .alert("現在時刻の予定に戻しますか？",isPresented:$confirmReturn) {
            Button("キャンセル",role:.cancel) {}
            Button("予定に戻す") { engine.takeScheduler() }
        } message: { Text("カメラ映像と入力音声を終了します。現在の予定がない場合は黒画面・無音になります。") }
        .alert(engine.blackout ? "送出を再開しますか？" : "黒画面・無音にしますか？",isPresented:$confirmBlack) {
            Button("キャンセル",role:.cancel) {}
            Button(engine.blackout ? "再開" : "黒画面にする") { engine.setBlackout(!engine.blackout) }
        } message: {
            Text(engine.blackout ? (engine.camera == nil ? "現在時刻の予定から再開します。" : "カメラ映像と音声を再開します。") : "画面を開いたまま映像と音声を停止し、再開まで予定を保留します。")
        }
        .alert("確認", isPresented:Binding(get:{store.error != nil},set:{if !$0 { store.error = nil }})) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .onAppear { engine.startClock(); store.prepareMedia() }
        .onChange(of: store.project.calendarEntries) { _, _ in engine.resetSchedule(reconcile:true) }
    }

    private var header: some View {
        HStack(spacing:14) {
            VStack(alignment:.leading,spacing:3) {
                Text("Schedule Player").font(.headline)
                Text(store.project.name + (store.isDirty ? " · 未保存" : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:220,alignment:.leading)
            Spacer()
            Picker("入力",selection:$capture) {
                Text("スケジューラ").tag(false)
                Text("キャプチャー").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width:285).controlSize(.large)
            Spacer()
            Menu {
                WebMenuItems(store:store,remote:remote)
            } label: {
                Label("Web " + remote.status,systemImage:"network").lineLimit(1).truncationMode(.tail)
            }.frame(maxWidth:160).help(remote.status).disabled(store.locked)
            Button { store.save() } label: { Image(systemName:"square.and.arrow.down") }.help("保存").disabled(store.locked)
            Button { store.locked.toggle() } label: {
                Label(store.locked ? "解除" : "ロック",systemImage:store.locked ? "lock.fill" : "lock.open")
            }.tint(store.locked ? .orange : nil)
        }.padding(.horizontal,20).padding(.vertical,12).background(.bar)
    }

    private var outputPreview: some View {
        HStack(spacing:16) {
            PreviewSurface(engine:engine)
                .aspectRatio(16/9,contentMode:.fit).frame(width:160,height:90)
                .clipShape(RoundedRectangle(cornerRadius:6))
            VStack(alignment:.leading,spacing:5) {
                let mode = engine.camera == nil ? "スケジューラ" : "キャプチャー"
                Text(engine.blackout ? "黒画面・無音" : mode + "  ·  " + (engine.videoVisible ? (engine.hasVideoOutput ? "映像送出中" : "プレビュー") : "映像待機"))
                    .font(.headline).foregroundStyle(engine.videoVisible ? Color.green : .secondary)
                if let camera = engine.camera {
                    Text(camera.name).lineLimit(1)
                } else {
                    Text(store.project.playlist(engine.videoState.playlistID)?.name ?? "映像なし").lineLimit(1)
                }
                Text(engine.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if engine.walls.active && (engine.walls.pattern || engine.walls.level > 0) {
                    Text("投影先は確認パターンを表示中").font(.caption).foregroundStyle(.orange)
                }
                if engine.camera == nil && engine.videoState.active && !engine.suppressionReasons.isEmpty {
                    Text(engine.suppressionReasons.joined(separator:" ／ ")).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button { settings = .output } label: {
                Label(engine.modeSummary,systemImage:"display.2").lineLimit(2)
            }.frame(maxWidth:270)
            Button(engine.blackout ? "送出を再開" : "黒画面にする") { confirmBlack = true }
                .foregroundStyle(engine.blackout ? Color.green : .red).disabled(store.locked)
        }.padding(.horizontal,20).padding(.vertical,12).background(.bar)
    }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(capture ? "キャプチャー" : "スケジューラ").font(.caption).foregroundStyle(.secondary)
            if capture {
                Label("入力確認",systemImage:"video").padding(8)
            } else {
                Button { store.selectProject() } label: { Label("今日の予定",systemImage:"clock") }
                Button { store.selectScheduler() } label: { Label("カレンダー",systemImage:"calendar") }
            }
            Divider()
            Text("共通設定").font(.caption).foregroundStyle(.secondary)
            Button { settings = .output } label: { Label("出力・投影",systemImage:"display.2") }
            Button { settings = .project } label: { Label("プロジェクト",systemImage:"slider.horizontal.3") }
            Divider()
            if !capture {
                DisclosureGroup("プレイリスト",isExpanded:$expandLists) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:8) {
                            ForEach(MediaLane.allCases) { lane in
                                Text(lane.title).font(.caption).foregroundStyle(.secondary).padding(.top,10)
                                ForEach(store.project.playlists.filter { $0.lane == lane }) { playlist in
                                    playlistRow(playlist)
                                }
                                Button { store.createPlaylist(lane) } label: { Label("プレイリスト作成",systemImage:"plus") }
                                    .foregroundStyle(.tint).disabled(store.locked)
                            }
                        }.padding(6)
                    }
                }
            }
            Spacer(minLength:0)
            if store.locked { Label("操作ロック中",systemImage:"lock.fill").foregroundStyle(.orange) }
            Text(library.summary).lineLimit(2).font(.caption).foregroundStyle(.secondary)
        }.buttonStyle(.plain).padding(16).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(Color(red:0.105,green:0.117,blue:0.134))
    }
    private func playlistRow(_ playlist: Playlist) -> some View {
        Button { store.selectPlaylist(playlist.id) } label: {
            HStack {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .help("カレンダーへドラッグして再生予定を追加")
                VStack(alignment: .leading, spacing: 3) {
                    Text(playlist.name).fontWeight(.medium).lineLimit(1)
                    if playback(playlist.lane).playlistID == playlist.id {
                        Text(playback(playlist.lane).phase.title).font(.caption).foregroundStyle(.tint)
                    } else if playback(playlist.lane).pendingID == playlist.id {
                        Text("次の再生待ち").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(store.selectedPlaylistID == playlist.id && !store.showingProject ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .rowHover()
        .background(ContextSelectionObserver { store.selectPlaylist(playlist.id) }.allowsHitTesting(false))
        .contextMenu { ItemEditMenu(store: store) }
        .draggable(store.locked ? "" : "playlist:" + playlist.id.uuidString)
    }
    private func playback(_ lane: MediaLane) -> LanePlayback { lane == .video ? engine.videoState : engine.audioState }
}

struct PlaylistEditor: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var engine: PlaybackEngine
    @ObservedObject var library: MediaLibrary
    @State private var targeted: UUID?
    @State private var dropAtEnd = false
    @State private var hoveredTrackID: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let playlist = store.selectedPlaylist {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(playlist.lane.title)プレイリスト").font(.caption).foregroundStyle(.secondary)
                        Text(playlist.name).font(.title2).fontWeight(.semibold)
                    }
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 14) {
                    LabeledContent("プレイリスト名") { TextField("名前", text: store.playlistBinding(\.name, fallback: "")).frame(maxWidth: 380).fieldHover() }
                    Text("プレイリストの開始・終了フェードは、スケジューラの再生予定で設定します。")
                        .font(.caption).foregroundStyle(.secondary)
                    if playlist.lane == .video {
                        Toggle("プレイリスト全体をミュート", isOn: store.playlistBinding(\.muted, fallback: false)).toggleStyle(.switch).controlHover()
                    }
                    GroupBox("トラック間の再生設定") {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                NumberField(title: "映像トラック間 IN（秒）", value: store.playlistBinding(\.playbackSettings.videoTrackFades.fadeIn, fallback: 0), range: 0...max(0, store.project.defaults.fadeMax))
                                NumberField(title: "映像トラック間 OUT（秒）", value: store.playlistBinding(\.playbackSettings.videoTrackFades.fadeOut, fallback: 0), range: 0...max(0, store.project.defaults.fadeMax))
                            }
                            HStack {
                                NumberField(title: "音声トラック間 IN（秒）", value: store.playlistBinding(\.playbackSettings.audioTrackFades.fadeIn, fallback: 0), range: 0...max(0, store.project.defaults.fadeMax))
                                NumberField(title: "音声トラック間 OUT（秒）", value: store.playlistBinding(\.playbackSettings.audioTrackFades.fadeOut, fallback: 0), range: 0...max(0, store.project.defaults.fadeMax))
                            }
                            ColorPicker("映像フェード先", selection: Binding(get: { Color(nsColor: NSColor(hex: playlist.playbackSettings.fadeColorHex)) }, set: { color in
                                guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                                store.playlistBinding(\.playbackSettings.fadeColorHex, fallback: "#000000").wrappedValue = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
                            }), supportsOpacity: false).controlHover()
                            Text("このプレイリスト内のトラックに適用します。0秒でフェードなしになります。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.disabled(store.locked)
                HStack {
                    Text("トラック").font(.headline)
                    Spacer()
                    Text("登録順に再生・末尾からループ").font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    HStack {
                        Text("順序").frame(width: 38)
                        Text("ファイル").frame(maxWidth: .infinity, alignment: .leading)
                        Text("種類").frame(width: 45)
                        Text("表示時間 / 尺").frame(width: 110, alignment: .trailing)
                        Color.clear.frame(width: 28, height: 1)
                    }.font(.caption).foregroundStyle(.secondary).padding(10)
                    Divider()
                    ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, index: index)
                            .overlay(alignment: .top) { if targeted == track.id { Rectangle().fill(Color.accentColor).frame(height: 2) } }
                            .onDrop(of: [.fileURL, .utf8PlainText], delegate: TrackDropDelegate(store: store, before: track.id, targeted: $targeted))
                        Divider()
                    }
                    Text(store.locked ? "ロック中：ファイル追加・並べ替えは無効" : "ファイルをドロップして追加 · トラックをドラッグして並べ替え")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 25)
                        .background(dropAtEnd ? Color.accentColor.opacity(0.12) : .clear)
                        .rowHover(enabled: !store.locked)
                        .onDrop(of: [.fileURL, .utf8PlainText], isTargeted: $dropAtEnd) { providers in
                            guard !store.locked else { return false }; receiveDrop(providers, store: store, before: nil); return true
                        }
                        .onTapGesture { store.selectedTrackID = nil; store.selection = .track }
                        .background(ContextSelectionObserver { store.selectedTrackID = nil; store.selection = .track })
                        .contextMenu { ItemEditMenu(store: store) }
                }
                if let track = store.selectedTrack { TrackInspector(store: store, library: library, track: track) }
                Text(store.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding(24)
    }
    private func trackRow(_ track: MediaTrack, index: Int) -> some View {
        HStack(spacing: 0) {
            Button { store.selectTrack(track.id) } label: {
                HStack {
                    HStack(spacing: 4) { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary); Text("\(index + 1)").monospacedDigit() }.frame(width: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.filename).lineLimit(1).truncationMode(.middle)
                        if let issue = library.prepared(track.resolvedURL(relativeTo: store.directory))?.format?.warning(for: store.project) {
                            Label(issue, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        }
                        if engine.currentTrack(store.selectedPlaylist?.lane ?? .video)?.id == track.id { Text("再生中").font(.caption).foregroundStyle(.tint) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(track.kind.title).foregroundStyle(.secondary).frame(width: 45)
                    Text(duration(track)).monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                }.padding(10).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                guard let playlist = store.selectedPlaylist else { return }
                engine.playTrack(track.id, in: playlist.id)
            } label: {
                Image(systemName: "play.fill").frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless).controlHover()
            .help("このトラックに割り込んで再生")
            .accessibilityLabel("\(track.filename)を再生")
            .disabled(store.locked || !engine.schedulerSelected)
            .opacity(hoveredTrackID == track.id ? 1 : 0)
            .allowsHitTesting(hoveredTrackID == track.id)
            .accessibilityHidden(hoveredTrackID != track.id)
        }
            .onHover { hovering in
                if hovering { hoveredTrackID = track.id }
                else if hoveredTrackID == track.id { hoveredTrackID = nil }
            }
            .background(store.selectedTrackID == track.id ? Color.accentColor.opacity(0.12) : .clear)
            .rowHover(radius: 4)
            .background(ContextSelectionObserver { store.selectTrack(track.id) })
            .contextMenu { ItemEditMenu(store: store) }
            .onDrag { store.locked ? NSItemProvider() : NSItemProvider(object: track.id.uuidString as NSString) }
            .help(track.path)
    }
    private func duration(_ track: MediaTrack) -> String {
        if track.kind == .image { return "\(track.imageDuration.formatted())秒" }
        guard let ready = library.prepared(track.resolvedURL(relativeTo: store.directory)) else { return "準備中" }
        return String(format: "%02d:%02d", Int(ready.duration) / 60, Int(ready.duration) % 60)
    }
}

private struct FormatWarnings: View {
    @ObservedObject var library: MediaLibrary
    let project: PlayerProject
    @State private var expanded = false

    var body: some View {
        let warnings = library.warnings(for: project)
        if let first = warnings.first {
            Button { expanded.toggle() } label: {
                Label("素材の規格を確認（\(warnings.count)件）　\(first)", systemImage: "exclamationmark.triangle.fill")
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).foregroundStyle(.orange).padding(.horizontal, 16).padding(.vertical, 6)
                .popover(isPresented: $expanded) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("素材の規格を確認").font(.headline)
                            ForEach(warnings.indices, id: \.self) { Text(warnings[$0]).textSelection(.enabled) }
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 520, height: 240)
                }
        }
    }
}

struct TrackInspector: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var library: MediaLibrary
    var track: MediaTrack
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            Text("トラック設定").font(.headline)
            LabeledContent("ファイルパス") {
                TextField("パス", text: store.trackBinding(\.path, fallback: "")).textFieldStyle(.roundedBorder).fieldHover()
            }
            if track.kind == .image {
                ImageDurationField(seconds: store.trackBinding(\.imageDuration, fallback: 20), maximum: store.project.defaults.imageMax)
            } else {
                let gain = store.gainDecibels(for: track.id)
                let range = store.gainRange
                let lower = PlayerStore.faderPosition(range.lowerBound)
                let upper = PlayerStore.faderPosition(range.upperBound)
                let fader = Binding<Double>(get: { PlayerStore.faderPosition(gain.wrappedValue) }, set: {
                    let db = PlayerStore.faderDecibels($0)
                    gain.wrappedValue = abs(db) < 0.2 ? 0 : (db * 10).rounded() / 10
                })
                HStack {
                    Text("音声ゲイン")
                    Text(track.volume == 0 ? "無音" : range.lowerBound == PlayerStore.muteDB ? "−∞" : range.lowerBound.formatted())
                        .font(.caption).foregroundStyle(.secondary)
                    Slider(value: fader, in: lower...max(upper, lower + 0.001)).controlHover()
                        .disabled(lower == upper)
                        .accessibilityLabel("音声ゲイン")
                        .accessibilityValue("\(gain.wrappedValue.formatted(.number.precision(.fractionLength(0...2)))) dB")
                    Text(range.upperBound.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0...2))))
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("音声ゲイン", value: gain, format: .number.precision(.fractionLength(0...2)))
                        .multilineTextAlignment(.trailing).monospacedDigit()
                        .textFieldStyle(.roundedBorder).frame(width: 72).fieldHover()
                    Text("dB")
                    Button("0 dB") { gain.wrappedValue = 0 }.disabled(!range.contains(0))
                        .help("原音の音量に戻す")
                }.id(track.id)
            }
            if let format = library.prepared(track.resolvedURL(relativeTo: store.directory))?.format {
                Text(format.description).monospacedDigit()
            }
            Text(library.states[track.resolvedURL(relativeTo: store.directory)]?.title ?? "読み込み待ち")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }.disabled(store.locked)
    }
}

struct ItemEditMenu: View {
    @ObservedObject var store: PlayerStore
    var body: some View {
        Button("Delete（削除）", role: .destructive) { store.deleteSelection() }.disabled(store.locked || !store.hasItemSelection)
        Button("複製") { store.duplicate() }.disabled(store.locked || !store.hasItemSelection)
        Divider()
        Button("コピー") { store.copySelection() }.disabled(store.locked || !store.hasItemSelection)
        Button("ペースト") { store.paste() }.disabled(!store.canPaste)
        Button("Cut（切り取り）") { store.copySelection(cut: true) }.disabled(store.locked || !store.hasItemSelection)
    }
}

private struct TodayPanel: View {
    @ObservedObject var store: PlayerStore
    let engine: PlaybackEngine
    @State private var rows: [CalendarOccurrence] = []
    @State private var now = Date()

    private func refresh() {
        now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for:now)
        guard let tomorrow = calendar.date(byAdding:.day,value:1,to:today) else { return }
        rows = CalendarScheduler.occurrences(project:store.project,from:today.addingTimeInterval(-8*86400),through:tomorrow)
            .filter { $0.interval.end > today && $0.interval.start < tomorrow }
            .sorted { $0.interval.start < $1.interval.start }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text("今日の予定").font(.title2.bold())
                    Text(now.formatted(.dateTime.month().day().weekday().hour().minute()))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("カレンダーで編集",systemImage:"calendar") { store.selectScheduler() }
            }
            if engine.schedulerSelected {
                PreviewSurface(engine:engine).aspectRatio(16/9,contentMode:.fit)
                    .frame(maxWidth:.infinity).frame(height:185)
                    .background(Color.black).clipShape(RoundedRectangle(cornerRadius:10))
                    .overlay(alignment:.topLeading) {
                        Text("素材プレビュー").font(.caption).padding(6).background(.black.opacity(0.7),in:RoundedRectangle(cornerRadius:5)).foregroundStyle(.white).padding(8)
                    }
            }
            if rows.isEmpty {
                ContentUnavailableView("今日の予定はありません",systemImage:"calendar",
                    description:Text("プレイリストを作成してカレンダーに予定を追加してください。"))
            }
            LazyVStack(spacing:3) {
                ForEach(rows) { row in
                    if let playlist = store.project.playlist(row.entry.playlistID) {
                        let current = row.interval.start <= now && now < row.interval.end
                        HStack(spacing:16) {
                            Text(row.interval.start.formatted(date:.omitted,time:.shortened) + " – " + row.interval.end.formatted(date:.omitted,time:.shortened))
                                .monospacedDigit().frame(width:135,alignment:.leading)
                            Text(playlist.lane.title).foregroundStyle(playlist.lane == .video ? Color.blue : .orange)
                            Text(playlist.name).lineLimit(1).fontWeight(.medium)
                            Spacer()
                            Text(current ? "現在の予定" : row.interval.end <= now ? "終了" : "予定")
                                .foregroundStyle(current ? Color.green : .secondary)
                            Button("詳細") { store.selectPlaylist(playlist.id) }
                        }.padding(14).background(current ? Color.green.opacity(0.1) : Color.secondary.opacity(0.06),
                                                 in:RoundedRectangle(cornerRadius:6))
                    }
                }
            }
        }.padding(24)
        .task(id:store.remoteRevision) {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for:.seconds(1))
            }
        }
    }
}

struct WebMenuItems: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var remote: RemoteLink
    var body: some View {
        Group {
            Button("接続設定…") { remote.configure(store) }
            Button("保存した設定で再接続") { remote.resume(store) }.disabled(remote.enabled || !remote.registered)
            Button("切断・自動接続を停止") { remote.pause() }.disabled(!remote.enabled && !remote.automatic)
            Button("接続情報を削除…") { remote.forget() }
            if remote.saveFailed { Text("キー保存失敗・今回のみ接続") }
        }.disabled(store.locked)
    }
}
