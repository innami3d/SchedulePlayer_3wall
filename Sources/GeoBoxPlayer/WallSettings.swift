import SwiftUI
import MetalKit

struct WallPreview: NSViewRepresentable {
    let renderer: WallRenderer
    let index: Int
    func makeNSView(context: Context) -> MTKView { renderer.view(index, preview: true) }
    func updateNSView(_ view: MTKView, context: Context) {}
}

@Observable
final class MappingNavigation {
    var selection = 0
    var tab = 0
}

struct WallSettings: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var renderer: WallRenderer
    @ObservedObject var test: DisplayTest
    @State var navigation = MappingNavigation()
    private var selection: Int { navigation.selection }
    private var tab: Int { navigation.tab }
    @State private var solo = false
    private func useDetectedSizes() {
        guard var g = renderer.panels[selection].geo else { return }
        let id = test.route.assignments[Wall.allCases[selection]]
        let screen = test.targets.first { $0.id == id }?.screen
        if let input = renderer.source {
            g.inputW = input.width
            g.inputH = input.height
        }
        if let screen {
            let size = screen.convertRectToBacking(screen.frame).size
            g.width = Int(size.width)
            g.height = Int(size.height)
        }
        guard g.valid else { renderer.message = "現在の補正値では解像度を変更できません"; return }
        renderer.panels[selection].geo = g
        renderer.message = "基準解像度  入力\(g.inputW)×\(g.inputH) / 出力\(g.width)×\(g.height)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                OutputModeToggle(engine:store.engine, walls:renderer)
                Spacer()
                Toggle("互換表示", isOn:$renderer.compatibility)
                    .help("外部3面が黒い場合に使用。画像転送の負荷が増えます。")
                Toggle("選択面を拡大プレビュー", isOn: $solo)
                Toggle("移動グリッド", isOn: $renderer.pattern).disabled(renderer.level > 0)
                if renderer.level > 0 { Button("単色解除") { renderer.level = 0 } }

            }
            HStack(spacing: 2) {
                ForEach(solo ? [Wall.allCases[selection]] : Wall.allCases, id: \.self) { wall in
                    VStack {
                        WallPreview(renderer: renderer, index: wall.rawValue).aspectRatio(16/9, contentMode: .fit)
                        Text(wall.title)
                    }
                }
            }
            .frame(height: solo ? 260 : 175)
            WallRoutes(test:test,walls:renderer)
            HStack {
                Button("再検出") { test.refresh(store.engine.controlWindow) }.disabled(renderer.active)
                Button("3画面へ送出") { store.engine.routeWalls() }
                    .disabled(!renderer.multi || test.route.resolve(available: test.available) == nil || renderer.active || test.running)
                Button("送出を閉じる") { renderer.close(); renderer.message = "3画面停止中" }.disabled(!renderer.active)
                if renderer.active { Text(renderer.outputStatus) }
                Text(renderer.message).foregroundStyle(.secondary)
            }
            HStack {
                Text(renderer.metrics).monospacedDigit()
                Spacer()
                Button("計測リセット") { renderer.resetMonitor() }
                Button("復旧") { store.engine.recoverWalls() }.disabled(!renderer.multi || renderer.active || renderer.expected == nil)
            }
            Divider()
            Picker("調整対象", selection: Binding(get: { selection }, set: {
                NSApp.keyWindow?.makeFirstResponder(nil)
                navigation.selection = $0
            })) {
                ForEach(Wall.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.segmented)
            HStack {
                Picker("調整", selection:Binding(get: { tab }, set: {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    navigation.tab = $0
                })) {
                    Text("Video Wall").tag(0)
                    Text("Anyplace").tag(1)
                    Text("Blend").tag(2)
                    Text("Color").tag(3)
                    Text("会場設定").tag(5)
                }.pickerStyle(.segmented)
                Picker("確認", selection:$renderer.level) {
                    Text("通常").tag(Float(0)); Text("白").tag(Float(1))
                    Text("グレー").tag(Float(0.5)); Text("暗部").tag(Float(0.05))
                }.frame(width:145)
            }
            // Keep the five editors mounted so switching tabs only changes visibility.
            ZStack(alignment:.top) {
                ForEach([0,1,2,3,5],id: \.self) { page in
                    editor(page)
                        .opacity(page == tab ? 1 : 0)
                        .allowsHitTesting(page == tab)
                        .accessibilityHidden(page != tab)
                        .disabled(page != tab)
                }
            }
        }
        .padding(20).frame(minWidth: 850, minHeight: 620)
        .disabled(store.locked)
        .onAppear {
            if !renderer.active && !test.running && test.route.assignments.isEmpty { test.refresh(store.engine.controlWindow) }
            if renderer.gpu == nil { renderer.message = "Metalを初期化できません" }
        }
        .onDisappear { renderer.pattern = false; renderer.level = 0 }
    }
    private func editor(_ page: Int) -> some View {
        ScrollView {
            if page != 5 {
                if page == 0 {
                    FramingEditor(panels:$renderer.panels, selection:selection)
                    Divider()
                    Text("選択面の分割と重なり").font(.headline)
                }
                GeoEditor(panel:$renderer.panels[selection], tab:page)
                if page == 0 {
                    Button("選択面の基準解像度を取得") { useDetectedSizes() }
                        .help("現在の素材と割り当て先から取得できた解像度のみ反映します。")
                }
            } else {
                VStack(alignment:.leading,spacing:14) {
                    HStack {
                        Button("設定を保存…") { store.engine.saveProfile() }
                        Button("設定を開く…") { store.engine.loadProfile() }.disabled(renderer.active || test.running)
                    }
                    Text("出力先がすべて未選択の場合は補正のみ保存します。読み込みは3画面送出を閉じてから行ってください。")
                    HStack {
                        Button("現在の3画面設定で自動起動") { store.engine.rememberMapping() }.disabled(!renderer.active)
                        Button("自動起動を解除") {
                            UserDefaults.standard.removeObject(forKey:PlaybackEngine.mappingKey)
                            renderer.message = "次回は3面の自動送出を行いません"
                        }
                    }
                    Text("補正値はプロジェクトの保存（⌘S）で記録します。自動起動時も保存した補正値を優先します。")
                }
            }
        }
    }
}
