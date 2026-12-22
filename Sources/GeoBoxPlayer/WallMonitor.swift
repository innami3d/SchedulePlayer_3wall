import AppKit

struct WallMonitor {
    var start: TimeInterval?
    var previous: TimeInterval?
    var intervalStart: TimeInterval = 0
    var samples = 0
    var gaps = 0
    var misses = 0
    var fps = 0.0
    var gpuMS = 0.0

    mutating func tick(_ now: TimeInterval, missed: Bool) -> Bool {
        if start == nil { start = now; intervalStart = now }
        if let previous { gaps += max(0,Int(((now-previous)*60).rounded())-1) }
        previous = now
        if missed { misses += 1 }
        samples += 1
        let elapsed = now-intervalStart
        guard elapsed >= 1 else { return false }
        fps = Double(samples)/elapsed
        intervalStart = now; samples = 0
        return true
    }

    var report: String {
        let elapsed = Int((previous ?? 0)-(start ?? 0))
        return String(format:"%02d:%02d:%02d   %.1f fps   GPU %.2f ms   遅延推定 %d   描画欠落 %d",
                      elapsed/3600, elapsed/60%60, elapsed%60, fps, gpuMS, gaps, misses)
    }
}

@MainActor
extension PlaybackEngine {
    func suspendWalls(_ reason: String) {
        guard walls.active else { return }
        walls.close()
        displayTest.refresh(controlWindow,changed:true)
        walls.message = reason
        store?.message = reason
    }

    func checkWalls() {
        guard walls.active, let expected = walls.expected else { return }
        let map = screenMap()
        guard let match = expected.route(map),
              match.assignments == displayTest.route.assignments else {
            suspendWalls("出力先が変化しました。再検出して復旧してください")
            return
        }
    }

    func recoverWalls() {
        guard let expected = walls.expected, !walls.active, !displayTest.running else { return }
        displayTest.refresh(controlWindow)
        guard let route = expected.route(screenMap()) else {
            walls.message = "3台の識別情報と解像度が一致しません"
            return
        }
        displayTest.route = route
        routeWalls()
    }
}

/// Only count frames the window server actually presented. Ignore stale callbacks
/// from windows that have been closed or from an earlier playback state.
struct WallPresentation {
    enum Content: Equatable {
        case idle, waiting, pattern, media
    }
    private(set) var generation = 0
    private(set) var content = Content.idle
    private var last = [Double](repeating: -.infinity, count: 3)

    mutating func reset(_ state: Content = .idle) {
        generation &+= 1
        content = state
        last = Array(repeating: -.infinity, count: 3)
    }

    mutating func record(_ index: Int, at time: Double, generation: Int) {
        guard self.generation == generation, last.indices.contains(index), time > 0 else { return }
        last[index] = max(last[index],time)
    }

    func summary(at now: Double) -> String {
        let missing = last.indices.filter { now - last[$0] > 1 }
        if !missing.isEmpty {
            let names = missing.map { ["左","中央","右"][$0] }.joined(separator:"・")
            return "表示未確認：\(names)"
        }
        switch content {
        case .idle: return "3面 黒待機 · 映像の再生待ち"
        case .waiting: return "3面 黒待機 · 素材フレーム未取得"
        case .pattern: return "3面 パターン表示中"
        case .media: return "3面 映像送出中"
        }
    }
}
