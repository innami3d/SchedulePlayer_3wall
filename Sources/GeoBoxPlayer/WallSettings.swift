import SwiftUI
import MetalKit

struct WallPreview: NSViewRepresentable {
    let renderer: WallRenderer
    let index: Int
    func makeNSView(context: Context) -> MTKView { renderer.view(index, preview: true) }
    func updateNSView(_ view: MTKView, context: Context) {}
}

struct WallSettings: View {
    @ObservedObject var store: PlayerStore
    @ObservedObject var renderer: WallRenderer
    @ObservedObject var test: DisplayTest
    @State private var selection = 0
    @State private var solo = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("MULTI OUTPUT").font(.headline)
                Spacer()
                Toggle("選択面のみ", isOn: $solo)
                Toggle("移動グリッド", isOn: $renderer.pattern)
                Text("Frame \(renderer.frame)").monospacedDigit()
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
            HStack {
                ForEach(Wall.allCases, id: \.self) { wall in
                    Picker(wall.title, selection: $test.route.assignments[wall]) {
                        Text("未選択").tag(CGDirectDisplayID?.none)
                        ForEach(test.targets) { target in
                            Text(target.label).tag(Optional(target.id))
                                .disabled(!test.route.allows(target.id, for: wall, available: test.available))
                        }
                    }.labelsHidden()
                }
            }.disabled(renderer.active)
            HStack {
                Button("再検出") { test.refresh(store.engine.controlWindow) }.disabled(renderer.active)
                Button("3画面へ送出") { store.engine.routeWalls() }
                    .disabled(test.route.resolve(available: test.available) == nil || renderer.active || test.running)
                Button("送出を閉じる") { renderer.close(); renderer.message = "3画面停止中" }.disabled(!renderer.active)
                Button("単画面に戻す") { renderer.single(); store.engine.reconnectDevices() }.disabled(!renderer.multi)
                Text(renderer.message).foregroundStyle(.secondary)
            }
            Divider()
            Picker("調整対象", selection: $selection) {
                ForEach(Wall.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.segmented)
            ScrollView {
                MappingEditor(panel: $renderer.panels[selection], selection: selection)
            }
        }
        .padding(20).frame(minWidth: 850, minHeight: 620)
        .disabled(store.locked)
        .onAppear {
            if !renderer.active { test.refresh(store.engine.controlWindow) }
            if renderer.gpu == nil { renderer.message = "Metalを初期化できません" }
        }
        .onDisappear { renderer.pattern = false }
    }
}

struct Adjust: View {
    let name: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    init(_ name: String, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>) {
        self.name = name; _value = value; self.range = range
    }
    var body: some View {
        let bounded = Binding(get: { Double(value) }, set: { (v: Double) in
            if v.isFinite { value = min(range.upperBound, max(range.lowerBound, CGFloat(v))) }
        })
        HStack {
            Text(name).frame(width: 76, alignment: .leading)
            Slider(value: bounded, in: Double(range.lowerBound)...Double(max(range.lowerBound + 0.00000001, range.upperBound))).disabled(range.lowerBound == range.upperBound)
            TextField(name, value: bounded, format: .number.precision(.fractionLength(0...5)))
                .frame(width: 82).monospacedDigit()
        }
    }
}

struct MappingEditor: View {
    @Binding var panel: Panel
    let selection: Int
    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            GroupBox("入力範囲  •  左上 0,0 〜 右下 1,1") {
                VStack {
                    Adjust("幅", $panel.crop.size.width, 0.001...max(0.001,1-panel.crop.minX))
                    Adjust("高さ", $panel.crop.size.height, 0.001...max(0.001,1-panel.crop.minY))
                    Adjust("X", $panel.crop.origin.x, 0...max(0,1-panel.crop.width))
                    Adjust("Y", $panel.crop.origin.y, 0...max(0,1-panel.crop.height))
                    HStack {
                        Button("横3分割") { panel.crop = Panel.thirds()[selection].crop }
                        Button("素材全体") { panel.crop = CGRect(x: 0,y: 0,width: 1,height: 1) }
                    }
                }.padding(6)
            }
            GroupBox("出力位置とサイズ  •  画面比率") {
                VStack {
                    Adjust("幅", $panel.output.size.width, 0.001...2)
                    Adjust("高さ", $panel.output.size.height, 0.001...2)
                    Adjust("X", $panel.output.origin.x, -1...1)
                    Adjust("Y", $panel.output.origin.y, -1...1)
                    Button("画面全体") { panel.output = CGRect(x: 0,y: 0,width: 1,height: 1) }
                }.padding(6)
            }
        }
    }
}
