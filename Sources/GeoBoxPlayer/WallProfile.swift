import AppKit
import UniformTypeIdentifiers

struct WallProfile: Codable, Equatable {
    struct Screen: Codable, Hashable {
        var uuid: String
        var width: Int
        var height: Int
    }
    var version = 1
    var panels: [Panel]
    var screens: [Screen]

    func validated() throws -> Self {
        guard version == 1, panels.count == 3, panels.allSatisfy(\.valid),
              screens.isEmpty || (screens.count == 3 && Set(screens.map(\.uuid)).count == 3 &&
                screens.allSatisfy { !$0.uuid.isEmpty && $0.width > 0 && $0.height > 0 })
        else { throw CocoaError(.fileReadCorruptFile) }
        return self
    }

    func route(_ available: [UInt32:Screen]) -> DisplayRoute? {
        guard screens.count == 3 else { return nil }
        var route = DisplayRoute()
        for wall in Wall.allCases {
            let screen = screens[wall.rawValue]
            let matches = available.filter { $0.value.uuid == screen.uuid }
            guard matches.count == 1, let match = matches.first, match.value == screen else { return nil }
            route.assignments[wall] = match.key
        }
        return route
    }

    var convertedPanels: [Panel] {
        var result = panels
        for i in result.indices where result[i].geo == nil {
            result[i].geo = panels[i].convertedGeo(index:i, screen:screens.isEmpty ? nil : screens[i])
        }
        return result
    }

    static func read(_ url: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf:url)).validated()
    }
}

extension Panel {
    var valid: Bool {
        guard geo?.valid != false, Self.validCrop(crop), crop.size.width >= 0.001, crop.size.height >= 0.001,
              (0.001...2).contains(output.size.width), (0.001...2).contains(output.size.height),
              (-1...1).contains(output.origin.x), (-1...1).contains(output.origin.y),
              Self.convex(corners), Self.validMesh(mesh),
              corners.allSatisfy({ (-1...2).contains($0.x) && (-1...2).contains($0.y) }),
              mesh.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return false }
        return [gain,red,green,blue].allSatisfy { (0...2).contains($0) } &&
            [maskLeft,maskRight,maskTop,maskBottom].allSatisfy { (0...1).contains($0) } &&
            [left,right].allSatisfy { (0...0.5).contains($0) } &&
            (0...0.3).contains(lift) && (0.25...5).contains(curve) && (1...4).contains(gamma)
    }
}

@MainActor
extension PlaybackEngine {
    static let mappingKey = "SchedulePlayerDev.startupMapping"

    func screenMap() -> [UInt32:WallProfile.Screen] {
        var result: [UInt32:WallProfile.Screen] = [:]
        for target in displayTest.candidates(controlWindow) {
            guard let ref = CGDisplayCreateUUIDFromDisplayID(target.id)?.takeRetainedValue() else { continue }
            let size = target.screen.convertRectToBacking(target.screen.frame).size
            result[target.id] = WallProfile.Screen(uuid: CFUUIDCreateString(nil,ref) as String,
                                                  width:Int(size.width), height:Int(size.height))
        }
        return result
    }

    func profile() throws -> WallProfile {
        let map = screenMap()
        let ids = displayTest.route.resolve(available: Set(map.keys))
        if ids == nil && !displayTest.route.assignments.isEmpty { throw CocoaError(.fileWriteInvalidFileName) }
        return try WallProfile(panels: walls.panels, screens:(ids ?? []).compactMap { map[$0] }).validated()
    }

    func saveProfile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Venue.mapping"
        if let type = UTType(filenameExtension:"mapping") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url, store?.locked == false else { return }
        do {
            let value = try profile()
            try JSONEncoder().encode(value).write(to:url,options:.atomic)
            walls.message = "保存済み " + url.lastPathComponent
        } catch { walls.message = "保存失敗。画面を3台選ぶか全て未選択にしてください。\(error.localizedDescription)" }
    }

    func loadProfile() {
        let panel = NSOpenPanel()
        if let type = UTType(filenameExtension:"mapping") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url, store?.locked == false else { return }
        do { applyProfile(try WallProfile.read(url), start:false) }
        catch { walls.message = "読み込み失敗 " + error.localizedDescription }
    }

    func applyProfile(_ value: WallProfile, start: Bool) {
        // Automatic routing must preserve project settings and live edits.
        let legacy = !start && value.panels.contains { $0.geo == nil }
        if !start { walls.panels = value.convertedPanels }
        displayTest.refresh(controlWindow)
        if let route = value.route(screenMap()) {
            displayTest.route = route
            walls.message = "設定を復元しました"
            if start { routeWalls() }
        } else {
            walls.message = "補正を復元しました。出力先を選択してください"
        }
        if legacy { walls.message += " 旧設定を変換しました。投影位置と色を確認してください。" }
    }

    func rememberMapping() {
        do {
            let value = try profile()
            guard value.screens.count == 3 else { walls.message = "3台を割り当ててください"; return }
            modeDefaults.set(try JSONEncoder().encode(value),forKey: Self.mappingKey)
            walls.message = "現在の設定を起動時に復元します"
        } catch { walls.message = "出力構成を確認してください" }
    }

    func restoreMapping() {
        guard let data = modeDefaults.data(forKey:Self.mappingKey) else { return }
        guard walls.multi else { return }
        do {
            let value = try JSONDecoder().decode(WallProfile.self,from:data).validated()
            walls.expected = value
            applyProfile(value,start:true)
        } catch { walls.message = "起動設定が不正です。送出を保留しています" }
    }
}
