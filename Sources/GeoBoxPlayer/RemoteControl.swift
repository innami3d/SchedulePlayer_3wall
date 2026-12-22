import Foundation
import PlayerCore

struct RemoteCommand: Decodable {
    let action: String
    let revision: UUID
    let playlist, track, before, entry: UUID?
    let lane: MediaLane?
    let name, device, scope, file: String?
    let muted: Bool?
    let settings: PlaylistPlaybackSettings?
    let value: Double?
    let start, end, occurrence: Date?
    let fades: FadeSettings?
    let repetition: ScheduleRepeat?
}

extension PlayerStore {
    // Only direct children of the saved project's Media folder are selectable.
    nonisolated static func remoteFiles(in directory: URL?) -> [URL] {
        guard let folder = directory?.appendingPathComponent("Media"),
              folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
              let files = try? FileManager.default.contentsOfDirectory(at: folder,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        else { return [] }
        return files.filter {
            let flags = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return flags?.isRegularFile == true && flags?.isSymbolicLink == false && MediaKind.identify($0) != nil
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func applyRemote(_ c: RemoteCommand) throws {
        let invalid = ProjectError.invalidValues
        guard remoteRevision == c.revision else { throw invalid }
        if locked {
            guard c.action == "unlock" else { throw invalid }
            locked = false
            return
        }
        if !engine.schedulerSelected && ["start","play"].contains(c.action) { throw invalid }
        let p = project.playlist(c.playlist)
        let t = p?.tracks.first { $0.id == c.track }
        func select() throws {
            guard let p, c.track == nil || t != nil else { throw invalid }
            selectPlaylist(p.id)
            if let t { selectTrack(t.id) }
        }
        func checked(_ edit: (inout PlayerProject) -> Void) throws {
            var next = project
            edit(&next)
            try next.validate()
            change { $0 = next }
        }
        switch c.action {
        case "start": engine.startProject()
        case "stop": engine.endProject()
        case "play":
            guard let p, let t else { throw invalid }
            engine.playTrack(t.id, in: p.id)
        case "lock": locked = true
        case "undo": undo()
        case "redo": redo()
        case "save": guard fileURL != nil, save() else { throw invalid }
        case "refresh": devices.refresh()
        case "display":
            guard let id = c.device else { throw invalid }
            if id.isEmpty { selectDisplay(nil) }
            else {
                guard let display = devices.displays.first(where: { String($0.id) == id }) else { throw invalid }
                selectDisplay(display.id)
            }
        case "audio":
            guard let id = c.device, id.isEmpty || devices.audio.contains(where: { $0.id == id }) else { throw invalid }
            selectAudioDevice(id.isEmpty ? nil : id)
        case "rate":
            guard let rate = c.value, selectedDisplay?.rates.contains(rate) == true else { throw invalid }
            change { $0.refreshRate = rate }
        case "materialResolution":
            guard let size = c.device else { throw invalid }
            try checked { $0.materialResolution = size.isEmpty ? nil : size }
        case "materialFPS":
            guard let rate = c.value else { throw invalid }
            try checked { $0.materialFPS = rate == 0 ? nil : rate }
        case "create":
            guard let lane = c.lane else { throw invalid }
            createPlaylist(lane)
        case "delete": try select(); deleteSelection()
        case "duplicate": try select(); duplicate()
        case "copy", "cut": try select(); copySelection(cut: c.action == "cut")
        case "paste":
            try select()
            guard canPaste else { throw invalid }
            paste()
        case "move":
            guard let t, c.before == nil || p?.tracks.contains(where: { $0.id == c.before }) == true else { throw invalid }
            try select()
            moveTrack(t.id, before: c.before)
        case "add", "replace":
            guard let p, let url = Self.remoteFiles(in: directory).first(where: { $0.lastPathComponent == c.file }),
                  let kind = MediaKind.identify(url), kind.accepts(p.lane) else { throw invalid }
            try select()
            if c.action == "add" { addFiles([url]) }
            else {
                guard t?.kind == kind else { throw invalid }
                trackBinding(\.path, fallback: "").wrappedValue = url.path
            }
        case "playlist":
            guard let i = project.playlists.firstIndex(where: { $0.id == c.playlist }),
                  let name = c.name, name.count <= 256, let muted = c.muted, let settings = c.settings else { throw invalid }
            try checked {
                $0.playlists[i].name = name
                $0.playlists[i].muted = muted
                $0.playlists[i].playbackSettings = settings
            }
        case "track":
            guard let t, let value = c.value else { throw invalid }
            let defaults = project.defaults
            guard t.kind == .image ? (0.1...defaults.imageMax).contains(value) :
                (defaults.volumeMin...defaults.volumeMax).contains(value) else { throw invalid }
            try select()
            trackBinding(t.kind == .image ? \.imageDuration : \.volume, fallback: 0).wrappedValue = value
        case "schedule", "removeEvent":
            func valid(_ date: Date) -> Bool { (0...7258118400).contains(date.timeIntervalSince1970) }
            var replacement: CalendarEntry?
            if c.action == "schedule" {
                guard let p, let start = c.start, let end = c.end, valid(start), valid(end),
                      start < end, let fades = c.fades, let repetition = c.repetition else { throw invalid }
                replacement = CalendarEntry(playlistID: p.id, start: start, end: end, fades: fades, repetition: repetition)
            }
            if let id = c.entry {
                guard let source = project.calendarEntries?.first(where: { $0.id == id }),
                      let date = c.occurrence, valid(date), source.occurrence(on: date)?.start == date,
                      let scope = CalendarEditScope(rawValue: c.scope ?? "") else { throw invalid }
                try checked { $0.editCalendarEntry(id: id, occurrenceStart: date, replacement: replacement, scope: scope) }
            } else if let replacement {
                try checked { $0.calendarEntries = ($0.calendarEntries ?? []) + [replacement] }
            } else { throw invalid }
        default: throw invalid
        }
    }
}
