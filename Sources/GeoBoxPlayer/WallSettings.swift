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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("MULTI OUTPUT").font(.headline)
                Spacer()
                Toggle("移動グリッド", isOn: $renderer.pattern)
                Text("Frame \(renderer.frame)").monospacedDigit()
            }
            HStack(spacing: 2) {
                ForEach(Wall.allCases, id: \.self) { wall in
                    VStack {
                        WallPreview(renderer: renderer, index: wall.rawValue).aspectRatio(16/9, contentMode: .fit)
                        Text(wall.title)
                    }
                }
            }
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
            Spacer()
        }
        .padding(20).frame(minWidth: 850, minHeight: 500)
        .disabled(store.locked)
        .onAppear {
            if !renderer.active { test.refresh(store.engine.controlWindow) }
            if renderer.gpu == nil { renderer.message = "Metalを初期化できません" }
        }
        .onDisappear { renderer.pattern = false }
    }
}
