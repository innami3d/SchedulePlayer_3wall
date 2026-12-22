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
            if displayTest.route.assignments.isEmpty && modeDefaults.data(forKey: Self.mappingKey) != nil {
                restoreMapping()
            } else if displayTest.route.resolve(available: displayTest.available) != nil {
                routeWalls()
            } else {
                displayTest.refresh(controlWindow)
            }
        } else {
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
    var body: some View {
        Toggle(isOn: Binding(get: { walls.multi }, set: { engine.setThreeWalls($0) })) {
            Text(walls.multi ? "3面出力" : "1面出力").bold()
        }.toggleStyle(.switch).accessibilityLabel("3面出力")
    }
}

struct WallRoutes: View {
    @ObservedObject var test: DisplayTest
    @ObservedObject var walls: WallRenderer
    var body: some View {
        HStack {
            ForEach(Wall.allCases, id: \.self) { wall in
                VStack(alignment: .leading, spacing: 4) {
                    Text(wall.title).font(.caption)
                    Picker(wall.title, selection: $test.route.assignments[wall]) {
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
    var body: some View {
        Section("映像出力モード") {
            OutputModeToggle(engine: engine, walls: walls)
            Text("オフは1面、オンは左・中央・右の3面。切り替えると現在の映像出力先が変わります。")
                .font(.caption).foregroundStyle(.secondary)
            if walls.multi {
                WallRoutes(test: test, walls: walls)
                HStack {
                    Button("再検出") { test.refresh(engine.controlWindow) }.disabled(walls.active || test.running)
                    Button("3面に送出") { engine.routeWalls() }.buttonStyle(.borderedProminent)
                        .disabled(walls.active || test.running || test.route.resolve(available:test.available) == nil)
                    Button("映像マッピング…") { openWindow(id:"mapping") }
                    if !walls.active && walls.expected != nil {
                        Button("復旧") { engine.recoverWalls() }
                    }
                }
                Text(walls.active ? walls.outputStatus : "送出保留 · 選択可能な画面 \(test.targets.count) 台")
                    .foregroundStyle(walls.outputStatus.contains("映像送出中") ? Color.green : .orange)
                if !walls.message.isEmpty { Text(walls.message).font(.caption) }
            }
        }
    }
}
