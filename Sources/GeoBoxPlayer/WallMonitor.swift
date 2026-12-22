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
