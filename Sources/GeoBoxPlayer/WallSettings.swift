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
    @State private var tab = 0
    @State private var overlap: CGFloat = 0.1
    @State private var solo = false
    private var useGeo: Bool { renderer.panels[selection].activeGeo != nil }

    private func enableGeo(_ enabled: Bool) {
        let input = renderer.source.map { CGSize(width:$0.width,height:$0.height) }
        let id = test.route.assignments[Wall.allCases[selection]]
        let screen = test.targets.first { $0.id == id }?.screen
        let output = screen.map { $0.convertRectToBacking($0.frame).size }
        renderer.panels[selection].enableGeo(enabled,index:selection,input:input,outputSize:output)
        tab = 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                OutputModeToggle(engine:store.engine, walls:renderer)
                Spacer()
                Toggle("互換表示", isOn:$renderer.compatibility)
                    .help("外部3面が黒い場合に使用。画像転送の負荷が増えます。")
                Toggle("選択面のみ", isOn: $solo)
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
            HStack {
                Picker("調整対象", selection: $selection) {
                    ForEach(Wall.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Toggle("GeoBox方式", isOn: Binding(get: { useGeo }, set: { enableGeo($0) }))
                    .toggleStyle(.switch)
                    .help("選択面だけを切り替えます。通常方式とGeoBox方式の値はそれぞれ保持します。")
            }
            .onChange(of: selection) { _, _ in tab = 0 }
            if useGeo {
                HStack {
                    Picker("調整", selection:$tab) {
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
            } else {
            Picker("調整", selection: $tab) {
                Text("入出力").tag(0)
                Text("四隅").tag(1)
                Text("ブレンド").tag(2)
                Text("メッシュ").tag(3)
                Text("色・マスク").tag(4)
                Text("会場設定").tag(5)
            }.pickerStyle(.segmented)
            }
            ScrollView {
                if useGeo && tab != 5 {
                    GeoEditor(panel:$renderer.panels[selection], tab:tab).id(selection)
                } else {
                if tab == 0 { MappingEditor(panel: $renderer.panels[selection], selection: selection) }
                if tab == 5 {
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
                        Text("自動起動は登録時の設定を復元します。設定変更後は再登録してください。")
                    }
                }
                if tab == 3 { MeshEditor(panel:$renderer.panels[selection]).id(selection) }
                if tab == 4 { ColorEditor(panel:$renderer.panels[selection]) }
                if tab == 2 {
                    HStack(alignment:.top,spacing:24) {
                        VStack {
                            Adjust("左幅", $renderer.panels[selection].left, 0...0.5)
                            Adjust("右幅", $renderer.panels[selection].right, 0...0.5)
                            Adjust("カーブ", $renderer.panels[selection].curve, 0.25...5)
                            Adjust("ガンマ", $renderer.panels[selection].gamma, 1...4)
                            Picker("確認用", selection:$renderer.level) {
                                Text("通常").tag(Float(0)); Text("白").tag(Float(1))
                                Text("グレー").tag(Float(0.5)); Text("暗部").tag(Float(0.05))
                            }.pickerStyle(.segmented)
                        }
                        VStack {
                            Adjust("重なり率", $overlap, 0...0.5)
                            Button("通常方式の面に入力範囲と左右幅を設定") {
                                let next = Panel.panorama(overlap)
                                for i in 0..<3 where renderer.panels[i].activeGeo == nil {
                                    renderer.panels[i].crop = next[i].crop
                                    renderer.panels[i].left = next[i].left
                                    renderer.panels[i].right = next[i].right
                                }
                            }
                            Text("0.1 で各画面幅の10%を共有。既存の切り出し範囲を置き換えます。").foregroundStyle(.secondary)
                        }
                    }
                }
                if tab == 1 { CornerEditor(panel: $renderer.panels[selection]).id(selection) }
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

struct CornerEditor: View {
    @Binding var panel: Panel
    @State private var point = 0
    @State private var history: [[CGPoint]] = []
    @State private var dragging = false
    @State private var width = 1920
    @State private var height = 1080
    @FocusState private var focused: Bool

    func move(_ p: CGPoint, remember: Bool = true) {
        guard (-1...2).contains(p.x), (-1...2).contains(p.y) else { return }
        var next = panel.corners
        next[point] = p
        guard Panel.convex(next) else { return }
        if remember { history.append(panel.corners) }
        panel.corners = next
    }

    var body: some View {
        HStack(spacing: 18) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment: .topLeading) {
                    Color.black
                    Path { path in
                        for i in [0,1,3,2,0] {
                            let p = panel.corners[i]
                            let v = CGPoint(x: p.x*w, y:p.y*h)
                            if path.isEmpty { path.move(to:v) } else { path.addLine(to:v) }
                        }
                    }.stroke(Color.white)
                    ForEach(0..<4, id: \.self) { i in
                        Circle().fill(point == i ? .orange : .cyan).frame(width:18,height:18)
                            .position(x: panel.corners[i].x*w, y: panel.corners[i].y*h)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("corner"))
                                .onChanged { event in
                                    point = i; focused = true
                                    if !dragging { history.append(panel.corners); dragging = true }
                                    move(CGPoint(x:event.location.x/w,y:event.location.y/h), remember:false)
                                }.onEnded { _ in dragging = false })
                    }
                }.coordinateSpace(name:"corner")
            }.frame(width:320,height:180).padding(14)
            .focusable().focused($focused)
            .onMoveCommand { direction in
                var p = panel.corners[point]
                let dx = 1 / (CGFloat(max(1,width))*panel.output.width)
                let dy = 1 / (CGFloat(max(1,height))*panel.output.height)
                switch direction {
                case .left: p.x -= dx
                case .right: p.x += dx
                case .up: p.y -= dy
                case .down: p.y += dy
                default: return
                }
                move(p)
            }
            VStack {
                Picker("頂点", selection:$point) {
                    Text("左上").tag(0); Text("右上").tag(1); Text("左下").tag(2); Text("右下").tag(3)
                }.pickerStyle(.segmented)
                Adjust("X", Binding(get:{ panel.corners[point].x },set:{ move(CGPoint(x:$0,y:panel.corners[point].y)) }), -1...2)
                Adjust("Y", Binding(get:{ panel.corners[point].y },set:{ move(CGPoint(x:panel.corners[point].x,y:$0)) }), -1...2)
                HStack {
                    Text("矢印キーの基準解像度")
                    TextField("幅",value:$width,format:.number)
                    TextField("高さ",value:$height,format:.number)
                }
                HStack {
                    Button("取り消す") { if let c = history.popLast() { panel.corners = c } }.disabled(history.isEmpty)
                    Button("リセット") { history.append(panel.corners); panel.corners = Panel.square }
                }
            }
        }
    }
}

struct ColorEditor: View {
    @Binding var panel: Panel
    var body: some View {
        HStack(alignment:.top, spacing:24) {
            VStack {
                Adjust("明るさ", $panel.gain, 0...2)
                Adjust("赤", $panel.red, 0...2)
                Adjust("緑", $panel.green, 0...2)
                Adjust("青", $panel.blue, 0...2)
                Adjust("黒補正", $panel.lift, 0...0.3)
                Text("黒補正は重複しない領域の黒を持ち上げます。").foregroundStyle(.secondary)
            }
            VStack {
                Adjust("左マスク", $panel.maskLeft, 0...1)
                Adjust("右マスク", $panel.maskRight, 0...1)
                Adjust("上マスク", $panel.maskTop, 0...1)
                Adjust("下マスク", $panel.maskBottom, 0...1)
                Button("色とマスクを初期化") {
                    panel.gain = 1; panel.red = 1; panel.green = 1; panel.blue = 1; panel.lift = 0
                    panel.maskLeft = 0; panel.maskRight = 0; panel.maskTop = 0; panel.maskBottom = 0
                }
            }
        }
    }
}

struct MeshEditor: View {
    @Binding var panel: Panel
    @State private var point = 4
    func change(_ i: Int, _ p: CGPoint) {
        var points = panel.mesh
        points[i] = CGPoint(x:min(1,max(0,p.x)),y:min(1,max(0,p.y)))
        if Panel.validMesh(points) { panel.mesh = points }
    }
    var body: some View {
        HStack(spacing:24) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment:.topLeading) {
                    Color.black
                    Path { path in
                        for line in [[0,1,2],[3,4,5],[6,7,8],[0,3,6],[1,4,7],[2,5,8]] {
                            path.addLines(line.map { CGPoint(x:panel.mesh[$0].x*w,y:panel.mesh[$0].y*h) })
                        }
                    }.stroke(Color.white)
                    ForEach(0..<9,id:\.self) { i in
                        Circle().fill(point == i ? .orange : .cyan).frame(width:18,height:18)
                            .position(x:panel.mesh[i].x*w, y:panel.mesh[i].y*h)
                            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.named("mesh")).onChanged { e in
                                point = i
                                change(i,CGPoint(x:e.location.x/w,y:e.location.y/h))
                            })
                    }
                }.coordinateSpace(name:"mesh")
            }.frame(width:320,height:180).padding(14)
            VStack {
                Text("格子点をドラッグして局所的な歪みを調整")
                Adjust("X",Binding(get:{panel.mesh[point].x},set:{change(point,CGPoint(x:$0,y:panel.mesh[point].y))}),0...1)
                Adjust("Y",Binding(get:{panel.mesh[point].y},set:{change(point,CGPoint(x:panel.mesh[point].x,y:$0))}),0...1)
                Button("格子をリセット") { panel.mesh = Panel.grid }
            }
        }
    }
}
