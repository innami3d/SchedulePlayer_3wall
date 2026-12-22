import SwiftUI

@MainActor
extension PlaybackEngine {
    static let threeWallKey = "SchedulePlayerDev.threeWallMode"

    static func prefersThreeWalls(_ defaults: UserDefaults) -> Bool {
        // Build 3 only recorded the existence of an automatic mapping.
        defaults.object(forKey: threeWallKey) as? Bool ?? (defaults.data(forKey: mappingKey) != nil)
    }

    func setThreeWalls(_ enabled: Bool) {
        guard !controlWindowClosed, store?.locked == false, enabled != walls.multi else { return }
        if displayTest.running { displayTest.stop() }
        modeDefaults.set(enabled, forKey: Self.threeWallKey)
        if enabled {
            walls.hold()
            walls.pattern = false
            walls.level = 0
            releaseSingle()
            walls.message = "左・中央・右を割り当ててください"
            if modeDefaults.data(forKey: Self.routeKey) != nil || modeDefaults.data(forKey: Self.mappingKey) != nil {
                restoreMapping()
            } else if displayTest.route.resolve(available:displayTest.available) != nil {
                startAssignedWalls()
            } else {
                displayTest.refresh(controlWindow)
            }
        } else {
            waitingForScreens = false
            walls.single()
            reconnectDevices()
        }
        objectWillChange.send()
    }

    var modeSummary: String {
        if walls.multi { return walls.active ? walls.outputStatus : "3面出力 · 送出保留" }
        guard let store, let display = store.selectedDisplay else {
            return store?.project.displayID == nil && store?.project.displayUUID == nil ?
                "1面出力 · プレビューのみ" : "1面出力 · 未接続"
        }
        if videoDisconnected { return "1面出力 · 再接続待ち" }
        return display.rates.isEmpty ? "1面出力 · macOS設定" : "1面出力 · 4K · \(store.project.refreshRate.formatted()) Hz"
    }
}

struct OutputModeToggle: View {
    let engine: PlaybackEngine
    @ObservedObject var walls: WallRenderer
    @State private var confirm = false
    var body: some View {
        Picker("送出画面",selection:Binding(get:{ walls.multi },set:{ value in
            if value != walls.multi { confirm = true }
        })) {
            Text("1面").tag(false)
            Text("3面").tag(true)
        }.pickerStyle(.segmented).frame(maxWidth:250)
        .alert(walls.multi ? "1面出力に切り替えますか？" : "3面出力に切り替えますか？",isPresented:$confirm) {
            Button("キャンセル",role:.cancel) {}
            Button("切り替える") { engine.setThreeWalls(!walls.multi) }
        } message: {
            Text("現在の出力画面が閉じます。入力と音声は継続します。")
        }
    }
}

struct WallRoutes: View {
    let engine: PlaybackEngine
    @ObservedObject var test: DisplayTest
    @ObservedObject var walls: WallRenderer
    var body: some View {
        HStack {
            ForEach(Wall.allCases, id: \.self) { wall in
                VStack(alignment: .leading, spacing: 4) {
                    Text(wall.title).font(.caption)
                    Picker(wall.title, selection: Binding(get:{ test.route.assignments[wall] },set:{ engine.selectWall(wall,id:$0) })) {
                        Text("未選択").tag(CGDirectDisplayID?.none)
                        ForEach(test.targets) { target in
                            Text(target.label).tag(Optional(target.id))
                                .disabled(!test.route.allows(target.id, for: wall, available: test.available))
                        }
                    }.labelsHidden().frame(maxWidth: .infinity)
                }
            }
        }.disabled(walls.active || test.running)
    }
}

struct OutputModeSection: View {
    @ObservedObject var engine: PlaybackEngine
    @ObservedObject var walls: WallRenderer
    @ObservedObject var test: DisplayTest
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Section("映像出力モード") {
            OutputModeToggle(engine: engine, walls: walls)
            Text("入力モード共通。3面では左・中央・右の順に投影先を指定します。")
                .font(.caption).foregroundStyle(.secondary)
            if walls.multi {
                WallRoutes(engine:engine,test:test,walls:walls)
                    .onAppear {
                        if !walls.active && !test.running && test.route.assignments.isEmpty {
                            test.refresh(engine.controlWindow)
                        }
                    }
                Text("3台を割り当てると自動送出します。接続が切れた場合も同じ3台が揃うと復帰します。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("次回起動時も同じ3台に自動送出",isOn:Binding(get:{ engine.autoStartWalls },set:{ engine.autoStartWalls = $0 }))
                HStack {
                    Button("再検出") { engine.beginWallAssignment(); test.refresh(engine.controlWindow) }.disabled(walls.active || test.running)
                    Button("映像マッピング…") { dismiss(); openWindow(id:"mapping") }
                    if walls.active { Button("送出を閉じる") { engine.pauseWalls() } }
                    if !walls.active && walls.expected != nil {
                        Button(engine.waitingForScreens ? "再照合" : "送出を再開") { engine.recoverWalls() }
                    } else if !walls.active && test.route.resolve(available:test.available) != nil {
                        Button("再試行") { engine.startAssignedWalls() }
                    }
                }
                Text(walls.active ? walls.outputStatus : "送出保留 · 選択可能な画面 \(test.targets.count) 台")
                    .foregroundStyle(walls.outputStatus.contains("映像送出中") ? Color.green : .orange)
                if !walls.message.isEmpty { Text(walls.message).font(.caption) }
            }
        }
    }
}
