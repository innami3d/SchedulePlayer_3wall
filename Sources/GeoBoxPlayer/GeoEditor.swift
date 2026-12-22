import SwiftUI

// Reuse the native controls when a row changes channel or parameter.
// Never ask AppKit to generate tick marks for the full pixel range.
struct GeoValue: NSViewRepresentable {
    let label: String
    @Binding var value: Double
    let integral: Bool
    let range: ClosedRange<Double>
    let edge: Bool
    init(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) {
        self.label = label
        _value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) })
        self.range = Double(range.lowerBound)...Double(range.upperBound)
        integral = true
        edge = false
    }
    init(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, edge: Bool = false) {
        integral = false
        self.label = label; _value = value; self.range = range; self.edge = edge
    }

    func makeNSView(context: Context) -> Row { Row(frame:.zero) }

    func updateNSView(_ row: Row, context: Context) {
        row.configure(self, enabled:context.environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Row, context: Context) -> CGSize? {
        CGSize(width:max(260,proposal.width ?? 330),height:26)
    }

    final class Row: NSView, NSTextFieldDelegate {
        private let title = NSTextField(labelWithString:"")
        private let slider = NSSlider()
        private let field = NSTextField()
        private let stepper = NSStepper()
        private var model: GeoValue?

        override init(frame: NSRect) {
            super.init(frame:frame)
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
            field.delegate = self
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(slide)
            stepper.valueWraps = false
            stepper.target = self
            stepper.action = #selector(step)
            for control in [title,slider,field,stepper] { addSubview(control) }
        }
        required init?(coder:NSCoder) { nil }

        override func layout() {
            super.layout()
            let w = bounds.width
            title.frame = NSRect(x:0,y:4,width:105,height:18)
            slider.frame = NSRect(x:109,y:2,width:max(1,w-221),height:22)
            field.frame = NSRect(x:w-106,y:2,width:80,height:22)
            stepper.frame = NSRect(x:w-21,y:0,width:19,height:26)
        }

        func configure(_ next: GeoValue, enabled: Bool) {
            if model?.label != next.label {
                title.stringValue = next.label
                for control in [slider,field,stepper] { control.setAccessibilityLabel(next.label) }
            }
            if model?.range != next.range {
                stepper.minValue = Double(next.range.lowerBound)
                stepper.maxValue = Double(next.range.upperBound)
                slider.minValue = stepper.minValue
                slider.maxValue = max(stepper.minValue+1,stepper.maxValue)
            }
            stepper.increment = next.integral ? 1 : 0.1
            model = next
            let editable = enabled && next.range.lowerBound < next.range.upperBound
            for control in [slider,field,stepper] where control.isEnabled != editable {
                control.isEnabled = editable
            }
            sync(next.value)
        }

        private func display(_ value: Double) -> String {
            value == value.rounded() ? String(Int(value)) : String(GeoParameters.rounded(value))
        }
        private func sync(_ value: Double) {
            if slider.doubleValue != value { slider.doubleValue = value }
            if stepper.doubleValue != value { stepper.doubleValue = value }
            if field.currentEditor() == nil && field.stringValue != display(value) {
                field.stringValue = display(value)
            }
        }
        private func commit(_ raw: Double) {
            guard let model, field.isEnabled, raw.isFinite else { return }
            let clamped = min(model.range.upperBound,max(model.range.lowerBound,raw))
            var n = model.integral ? clamped.rounded() : GeoParameters.rounded(clamped)
            if model.edge && n > 0 && n < 50 { n = 50 }
            if n != model.value { model.value = n }
            sync(model.$value.wrappedValue)
        }
        @objc private func slide() { commit(slider.doubleValue) }
        @objc private func step() {
            let n = stepper.doubleValue
            commit(model?.edge == true && model?.value == 50 && n < 50 ? 0 : n)
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let model else { return }
            let text = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            if let number = Double(text), !model.integral || number == number.rounded() {
                commit(number)
            }
            field.stringValue = display(model.$value.wrappedValue)
        }
    }
}

private struct GeoSidesEditor: View {
    let title: String
    @Binding var sides: GeoSides
    let range: ClosedRange<Double>
    var edge = false
    var body: some View {
        GroupBox(title) {
            VStack {
                GeoValue("Left", $sides.left,range,edge:edge)
                GeoValue("Right", $sides.right,range,edge:edge)
                GeoValue("Top", $sides.top,edge ? 0...1200 : range,edge:edge)
                GeoValue("Bottom", $sides.bottom,edge ? 0...1200 : range,edge:edge)
            }.padding(5)
        }
    }
}

private struct GeoRGBEditor: View {
    let title: String
    @Binding var rgb: GeoRGB
    let range: ClosedRange<Double>
    var body: some View {
        GroupBox(title) {
            VStack {
                GeoValue("Red", $rgb.r,range)
                GeoValue("Green", $rgb.g,range)
                GeoValue("Blue", $rgb.b,range)
            }.padding(5)
        }
    }
}

struct GeoEditor: View {
    @Binding var panel: Panel
    let tab: Int
    @State private var section = 0
    @State private var region = 4
    @State private var notice = ""
    private var settings: Binding<GeoParameters> {
        Binding(get: { panel.geo ?? GeoParameters() }, set: { next in
            var value = next
            value.panH = min(value.panH,value.zoomH)
            value.panV = min(value.panV,value.zoomV)
            guard value.valid else {
                notice = "切り出し範囲か格子点の位置が不正なため、直前の設定を保持しました。"
                return
            }
            notice = ""
            panel.geo = value
        })
    }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            if !notice.isEmpty { Text(notice).foregroundStyle(.orange) }
            switch tab {
            case 0: GeoVideoWall(g:settings)
            case 1: GeoWarp(g:settings)
            case 2: blend
            default: color
            }
        }.padding(.vertical,4)
    }

    private var blend: some View {
        VStack(alignment:.leading) {
            Picker("Blend",selection:Binding(get:{section},set:{
                NSApp.keyWindow?.makeFirstResponder(nil)
                section = $0
            })) {
                Text("Edge").tag(0); Text("Shift / Mask").tag(1)
                Text("Gamma").tag(2); Text("Offset / Corner").tag(3)
            }.pickerStyle(.segmented)
            ZStack(alignment:.top) {
                ForEach(0..<4,id: \.self) { page in
                    blendControls(page)
                        .opacity(page == section ? 1 : 0)
                        .allowsHitTesting(page == section)
                        .accessibilityHidden(page != section)
                        .disabled(page != section)
                }
            }
        }
    }

    private func blendControls(_ page: Int) -> some View {
        HStack(alignment:.top,spacing:14) {
            switch page {
            case 0:
                GeoSidesEditor(title:"Edge · 減光幅（出力 px）",sides:settings.edge,range:0...1920,edge:true)
                VStack(alignment:.leading) {
                    GeoValue("Grid · px", settings.pitch,4...1024)
                    Text("幅 0 で無効。左右 50〜1920 px、上下 50〜1200 px。")
                    Text("入力の重なりは Video Wall の Overlap で調整します。")
                }.font(.callout)
            case 1:
                GeoSidesEditor(title:"Shift · 補正後の辺から（px）",sides:settings.shift,range:-100...500)
                GeoSidesEditor(title:"Mask · 画面の辺から（px）",sides:settings.mask,range:-100...500)
            case 2:
                GeoRGBEditor(title:"Transition · 220 = γ 2.20",rgb:settings.transition,range:90...300)
                GeoRGBEditor(title:"Gain · 100 = 等倍",rgb:settings.blendGain,range:0...200)
            default:
                VStack {
                    Picker("領域",selection:$region) {
                        ForEach(0..<9,id:\.self) { i in
                            Text(["左上","上","右上","左","中央","右","左下","下","右下"][i]).tag(i)
                        }
                    }
                    GeoRGBEditor(title:"Offset · 黒レベル",rgb:settings.offsets[region],range:0...255)
                }
                GeoSidesEditor(title:"Corner · 中央領域の境界移動（px）",sides:settings.corner,range:-4096...4096)
            }
        }
    }

    private var color: some View {
        HStack(alignment:.top,spacing:14) {
            GroupBox("Picture · 50 = 標準") {
                VStack {
                    GeoValue("Brightness",settings.brightness,0...100)
                    GeoValue("Contrast",settings.contrast,0...100)
                    GeoValue("Hue",settings.hue,0...100)
                    GeoValue("Saturation",settings.saturation,0...100)
                    GeoValue("Sharpness",settings.sharpness,0...100)
                }.padding(5)
            }
            VStack {
                GeoRGBEditor(title:"Color Gain · 100 = 等倍",rgb:settings.colorGain,range:0...200)
                GeoRGBEditor(title:"Color Offset",rgb:settings.colorOffset,range:-255...255)
            }
        }
    }
}

private struct GeoVideoWall: View {
    @Binding var g: GeoParameters
    var body: some View {
        VStack(alignment:.leading) {
            HStack(alignment:.top,spacing:14) {
                GroupBox("Zoom · 分割数 / Pan · 表示位置") {
                    VStack {
                        GeoValue("Zoom H",$g.zoomH,1...15)
                        GeoValue("Zoom V",$g.zoomV,1...15)
                        GeoValue("Pan H",$g.panH,1...g.zoomH)
                        GeoValue("Pan V",$g.panV,1...g.zoomV)
                    }.padding(5)
                }
                GeoSidesEditor(title:"Overlap · 入力 px",sides:$g.overlap,range:-1800...1800)
            }
            Text("基準解像度  入力 \(g.inputW)×\(g.inputH)  /  出力 \(g.width)×\(g.height)").monospacedDigit()
            DisclosureGroup("基準解像度を変更") {
                HStack(spacing:14) {
                    VStack {
                        GeoValue("入力幅",$g.inputW,1...16384)
                        GeoValue("入力高さ",$g.inputH,1...16384)
                    }
                    VStack {
                        GeoValue("出力幅",$g.width,1...16384)
                        GeoValue("出力高さ",$g.height,1...16384)
                    }
                }
            }
        }
    }
}

private struct GeoWarp: View {
    @Binding var g: GeoParameters
    @State private var selected = 0
    private var index: Int { min(selected,g.points.count-1) }
    private func axis(_ key: WritableKeyPath<CGPoint,CGFloat>) -> Binding<Double> {
        Binding(get:{ Double(g.points[index][keyPath:key]) },set:{ g.points[index][keyPath:key] = CGFloat($0) })
    }
    var body: some View {
        HStack(spacing:18) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack(alignment:.topLeading) {
                    Color.black
                    Path { path in
                        for i in g.points.indices {
                            let p = g.point(i)
                            let start = CGPoint(x:p.x*w,y:p.y*h)
                            for j in [i+1,i+g.columns] where j < g.points.count && (j != i+1 || j%g.columns != 0) {
                                let q = g.point(j)
                                path.move(to:start); path.addLine(to:CGPoint(x:q.x*w,y:q.y*h))
                            }
                        }
                    }.stroke(Color.white.opacity(0.6))
                    ForEach(g.points.indices,id:\.self) { i in
                        Circle().fill(index == i ? .orange : .cyan).frame(width:13,height:13)
                            .position(x:g.point(i).x*w,y:g.point(i).y*h)
                            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.named("warp")).onChanged { event in
                                guard w>0,h>0,i<g.points.count else { return }
                                selected = i
                                let x = CGFloat(GeoParameters.rounded(Double(((event.location.x/w-g.origin(i).x)*CGFloat(g.width)))))
                                let y = CGFloat(GeoParameters.rounded(Double(((event.location.y/h-g.origin(i).y)*CGFloat(g.height)))))
                                g.points[i] = CGPoint(x:min(600,max(-600,x)),y:min(400,max(-400,y)))
                            })
                    }
                }.coordinateSpace(name:"warp").clipped(antialiased:false)
            }.frame(width:320,height:180).padding(8)
            VStack(alignment:.leading) {
                Picker("格子",selection:Binding(get:{g.columns},set:{ n in
                    var next = g; next.resize(n); selected = 0; g = next
                })) {
                    Text("2×2").tag(2); Text("3×3").tag(3); Text("5×3").tag(5); Text("9×5").tag(9)
                }.pickerStyle(.segmented)
                Text("格子変更時はこの面の各点を初期化します。").font(.caption)
                Stepper("Point  \(index+1) / \(g.points.count)",value:Binding(get:{index},set:{selected = $0}),in:0...(g.points.count-1))
                GeoValue("X · px",axis(\.x),-600...600)
                GeoValue("Y · px",axis(\.y),-400...400)
                Button("選択点を戻す") { g.points[index] = .zero }
            }
        }
    }
}

struct FramingEditor: View {
    @Binding var panels: [Panel]
    let selection: Int
    @State private var all = true
    @State private var linked = false
    @State private var step = 1.0
    @State private var notice = ""

    private var g: GeoParameters { panels[selection].geo ?? GeoParameters() }
    private var current: GeoFraming { (all ? g.wallFrame : g.panelFrame) ?? GeoFraming() }
    private var w: Double { Double(all ? g.inputW : g.width) }
    private var h: Double { all ? g.contentHeight : Double(g.height) }

    private func apply(_ value: GeoFraming?) {
        guard let value, value.valid else {
            notice = "調整範囲外です。分割・重なりや倍率を確認してください。"
            return
        }
        var next = panels
        if all {
            for i in next.indices { next[i].geo?.wallFrame = value == GeoFraming() ? nil : value }
        } else {
            next[selection].geo?.panelFrame = value == GeoFraming() ? nil : value
        }
        notice = ""
        if next != panels { panels = next }
    }
    private func zoom(_ horizontal: Bool) -> Binding<Double> {
        Binding(get: { horizontal ? current.zoomX : current.zoomY }, set: { n in
            var next = current
            let factor = n / (horizontal ? next.zoomX : next.zoomY)
            if linked {
                next.zoomX *= factor
                next.zoomY *= factor
            }
            if horizontal { next.zoomX = n } else { next.zoomY = n }
            apply(next)
        })
    }
    private func position(_ horizontal: Bool) -> Binding<Double> {
        Binding(get: { horizontal ? current.x * w : current.y * h }, set: { n in
            var next = current
            if horizontal { next.x = n / w } else { next.y = n / h }
            apply(next)
        })
    }
    private func move(_ dx: Double, _ dy: Double) {
        var next = current
        next.x += dx * step / w
        next.y += dy * step / h
        apply(next)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Picker("位置・倍率", selection:Binding(get:{ all },set:{
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    all = $0
                    notice = ""
                })) {
                    Text("3面全体").tag(true)
                    Text("選択面のみ").tag(false)
                }.pickerStyle(.segmented).frame(width:280)
                Toggle("縦横比を固定",isOn:$linked)
                    .help("手動で倍率を変更するとき、現在の横と縦の倍率の比を維持します。")
                Spacer()
                Button("位置をゼロに") {
                    var next = current
                    next.x = 0; next.y = 0
                    apply(next)
                }
                Button("位置・倍率を戻す") { apply(GeoFraming()) }
            }
            HStack {
                ForEach(GeoFit.allCases,id: \.self) { mode in
                    Button(mode.rawValue) {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        apply(g.fitted(mode,wall:all ? panels.compactMap { $0.geo } : nil))
                    }
                }
            }
            HStack(spacing:14) {
                VStack {
                    GeoValue("横倍率 %",zoom(true),1...1600)
                    GeoValue("縦倍率 %",zoom(false),1...1600)
                }
                VStack {
                    GeoValue("位置 X · px",position(true),(-4*w)...(4*w))
                    GeoValue("位置 Y · px",position(false),(-4*h)...(4*h))
                }
            }
            HStack {
                Picker("移動量 · px",selection:$step) {
                    Text("10").tag(10.0)
                    Text("1").tag(1.0)
                    Text("0.1").tag(0.1)
                    Text("0.01").tag(0.01)
                }.pickerStyle(.segmented).frame(width:255)
                Button("←") { move(-1,0) }; Button("→") { move(1,0) }
                Button("↑") { move(0,-1) }; Button("↓") { move(0,1) }
                Text(all ? "入力基準 · 3面を一緒に移動" : "出力基準 · 選択面の映像を移動").font(.caption)
            }
            if g.wallFrame != nil || g.panelFrame != nil {
                Text("分割・ブレンド設定は保持されます。移動グリッドと単色を解除して素材で確認してください。").font(.caption).foregroundStyle(.secondary)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.orange) }
        }.padding(.vertical,4)
    }
}
