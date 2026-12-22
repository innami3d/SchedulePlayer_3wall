import AppKit
import SwiftUI

enum Wall: Int, CaseIterable {
    case left, center, right
    var title: String { ["1   LEFT   左", "2   CENTER   中央", "3   RIGHT   右"][rawValue] }
    var color: Color { [.red, .green, .blue][rawValue] }
}

struct DisplayRoute {
    typealias ID = CGDirectDisplayID
    var assignments: [Wall: ID] = [:]

    static func eligible(frame: CGRect, control: CGRect, sheet: CGRect?, mirrored: Bool) -> Bool {
        !mirrored && !frame.intersects(control) && sheet?.intersects(frame) != true
    }

    func allows(_ id: ID, for wall: Wall, available: Set<ID>) -> Bool {
        available.contains(id) && !assignments.contains { $0.key != wall && $0.value == id }
    }

    func resolve(available: Set<ID>) -> [ID]? {
        let ids = Wall.allCases.compactMap { assignments[$0] }
        guard Set(ids).count == Wall.allCases.count, Set(ids).isSubset(of: available) else { return nil }
        return ids
    }
}

@MainActor
final class DisplayTest: ObservableObject {
    struct Target: Identifiable {
        let id: CGDirectDisplayID
        let screen: NSScreen
        var label: String {
            let size = screen.convertRectToBacking(screen.frame).size
            return "\(screen.localizedName)  #\(id)   \(Int(size.width)) × \(Int(size.height))"
        }
    }
    @Published var route = DisplayRoute()
    @Published private(set) var targets: [Target] = []
    @Published private(set) var message = ""
    @Published private(set) var running = false
    private var windows: [NSWindow] = []
    var available: Set<CGDirectDisplayID> { Set(targets.map(\.id)) }

    func candidates(_ control: NSWindow?) -> [Target] {
        guard let control, control.screen != nil, control.isVisible else { return [] }
        return NSScreen.screens.compactMap { screen in
            guard screen != control.screen,
                  !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0.frame.intersects(screen.frame) }),
                  let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                  DisplayRoute.eligible(frame: screen.frame, control: control.frame,
                                        sheet: control.attachedSheet?.frame,
                                        mirrored: CGDisplayIsInMirrorSet(id) != 0) else { return nil }
            return Target(id: id, screen: screen)
        }
    }

    func refresh(_ control: NSWindow?, changed: Bool = false) {
        stop()
        targets = candidates(control)
        route = DisplayRoute()
        message = changed ? "画面構成が変わりました。出力先を再選択してください。" : ""
    }

    func start(_ engine: PlaybackEngine) {
        guard !running, engine.schedulerSelected, !engine.videoGate.active, !engine.hasVideoOutput else {
            message = "映像出力を終了してから再試行してください。"
            return
        }
        let current = candidates(engine.controlWindow)
        let lookup = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0.screen) })
        guard let ids = route.resolve(available: Set(lookup.keys)) else {
            refresh(engine.controlWindow, changed: true)
            return
        }
        windows = zip(Wall.allCases, ids).map { wall, id in
            let screen = lookup[id]!
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false, screen: screen)
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.contentView = NSHostingView(rootView: GridPattern(wall: wall, id: id))
            window.setFrame(screen.frame, display: false)
            return window
        }
        running = true
        message = "テスト中  •  Esc で停止"
        windows.forEach { $0.orderFrontRegardless() }
    }

    func stop(_ reason: String = "") {
        windows.forEach { $0.close() }
        windows.removeAll()
        running = false
        message = reason
    }
}

private struct GridPattern: View {
    let wall: Wall
    let id: CGDirectDisplayID
    var body: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width, geo.size.height) / 12
            ZStack {
                wall.color.opacity(0.55).background(.black)
                Canvas { context, size in
                    guard unit > 0 else { return }
                    var grid = Path()
                    for x in stride(from: size.width / 2, through: size.width, by: unit) {
                        for v in [x, size.width - x] {
                            grid.move(to: CGPoint(x: v, y: 0))
                            grid.addLine(to: CGPoint(x: v, y: size.height))
                        }
                    }
                    for y in stride(from: size.height / 2, through: size.height, by: unit) {
                        for v in [y, size.height - y] {
                            grid.move(to: CGPoint(x: 0, y: v))
                            grid.addLine(to: CGPoint(x: size.width, y: v))
                        }
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.7)), lineWidth: 1)
                }
                Circle().stroke(.white, lineWidth: 3).frame(width: unit * 8, height: unit * 8)
                VStack {
                    Text(wall.title).font(.system(size: unit, weight: .bold))
                    Text("DISPLAY  #\(id)").font(.system(size: unit * 0.4, design: .monospaced))
                }.foregroundStyle(.white).padding(unit / 3).background(.black)
            }.border(.white, width: 4)
        }.ignoresSafeArea()
    }
}

struct DisplayTestSheet: View {
    @ObservedObject var test: DisplayTest
    let engine: PlaybackEngine
    @Environment(\.dismiss) private var dismiss
    @State private var tested = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("3画面の出力テスト").font(.title2.bold())
            Text("操作画面とミラーリング中の画面は対象外です。拡張画面を3台選択してください。")
            if engine.walls.multi {
                Text("3面モードではテストを終えて閉じると、確認した3台に自動送出します。").font(.caption)
            }
            ForEach(Wall.allCases, id: \.self) { wall in
                HStack {
                    Circle().fill(wall.color).frame(width: 12)
                    Text(wall.title).bold().frame(width: 150, alignment: .leading)
                    Picker("出力先", selection: $test.route.assignments[wall]) {
                        Text("未選択").tag(CGDirectDisplayID?.none)
                        ForEach(test.targets) { target in
                            Text(target.label).tag(Optional(target.id))
                                .disabled(!test.route.allows(target.id, for: wall, available: test.available))
                        }
                    }.labelsHidden().accessibilityLabel(wall.title)
                }
            }.disabled(test.running)
            Divider()
            Text(test.message.isEmpty ? "選択可能な画面  \(test.targets.count) 台" : test.message)
            HStack {
                Button("再検出") { test.refresh(engine.controlWindow) }.disabled(test.running)
                Spacer()
                if test.running {
                    Button("テスト停止") { test.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("テスト開始") {
                        test.start(engine)
                        tested = test.running
                    }
                        .disabled(test.route.resolve(available: test.available) == nil)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24).frame(width: 610)
        .interactiveDismissDisabled(test.running)
        .onAppear {
            if engine.walls.active { dismiss(); return }
            engine.testingRoutes = true
            test.refresh(engine.controlWindow)
        }
        .onChange(of:test.route.assignments) { _, _ in tested = false }
        .onDisappear {
            test.stop()
            engine.testingRoutes = false
            if tested && engine.canRouteWalls && test.route.resolve(available:test.available) != nil {
                engine.beginWallAssignment()
                engine.startAssignedWalls()
            } else {
                engine.retryWallRoute()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            test.refresh(engine.controlWindow, changed: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            if test.running { test.stop("アプリを非表示にしたためテストを停止しました。") }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { event in
            if let window = event.object as? NSWindow, window === engine.controlWindow {
                test.refresh(window, changed: true)
            }
        }
    }
}
