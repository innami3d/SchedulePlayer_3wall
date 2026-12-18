import SwiftUI
import PlayerCore
import AVFoundation

private struct RemoteSnapshot: Encodable {
    struct Device: Encodable { let id, name: String }
    struct Event: Encodable {
        let entry: CalendarEntry
        let seriesRepeat: ScheduleRepeat?
        let start, end: Date
    }
    let revision: UUID
    let locked, dirty, saved: Bool
    let project: PlayerProject
    let displays, audio: [Device]
    let rates: [Double]
    var files: [String] = []
    let week: Date
    let events: [Event]
    let zone: String

    @MainActor init(_ store: PlayerStore, day: Date) {
        revision = store.remoteRevision
        locked = store.locked
        dirty = store.isDirty
        saved = store.fileURL != nil
        var copy = store.project
        for i in copy.playlists.indices {
            for j in copy.playlists[i].tracks.indices {
                copy.playlists[i].tracks[j].path = copy.playlists[i].tracks[j].filename
            }
            let settings = copy.playlists[i].playbackSettings
            copy.playlists[i].playbackSettings = settings
        }
        copy.calendarEntries = []
        project = copy
        displays = store.devices.displays.map { Device(id: String($0.id), name: $0.name) }
        audio = store.devices.audio.map { Device(id: $0.id, name: $0.name) }
        rates = store.selectedDisplay?.rates ?? []
        let calendar = Calendar.current
        zone = calendar.timeZone.identifier
        week = calendar.startOfDay(for: day)
        let last = calendar.date(byAdding: .day, value: 7, to: week)!
        var repetitions: [UUID: ScheduleRepeat] = [:]
        for entry in store.project.calendarEntries ?? [] { repetitions[entry.id] = entry.repetition }
        events = CalendarScheduler.occurrences(project: store.project, from: week, through: last.addingTimeInterval(-1))
            .sorted { $0.interval.start < $1.interval.start }
            .map { item in
                Event(entry: item.entry, seriesRepeat: item.entry.parentSeriesID.flatMap { repetitions[$0] },
                      start: item.interval.start, end: item.interval.end)
            }
    }
}

@MainActor
final class RemoteLink: ObservableObject {
    @Published private(set) var status = "オフ"
    private var connection: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    var enabled: Bool { connection != nil }

    func configure(_ store: PlayerStore) {
        let alert = NSAlert()
        alert.messageText = "Web操作を有効にする"
        alert.informativeText = "信頼できる中継先のみ指定してください。接続中は機器名、素材名、予定を共有し、編集と出力操作を許可します。解除はMacで行います。"
        let address = NSTextField(string: UserDefaults.standard.string(forKey: "remoteURL") ?? "ws://127.0.0.1:8787")
        let key = NSSecureTextField()
        key.placeholderString = "プレイヤー用キー"
        let stack = NSStackView(views: [address, key])
        stack.orientation = .vertical
        stack.frame.size = NSSize(width: 370, height: 60)
        for field in [address, key] { field.widthAnchor.constraint(equalToConstant: 360).isActive = true }
        alert.accessoryView = stack
        alert.addButton(withTitle: "接続")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let url = URL(string: address.stringValue), let host = url.host, url.user == nil,
              url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "wss" || (url.scheme == "ws" && ["localhost","127.0.0.1"].contains(host)),
              key.stringValue.count >= 32 else {
            let error = NSAlert()
            error.messageText = "wss:// の接続先と32文字以上のキーを指定してください。"
            error.runModal()
            return
        }
        UserDefaults.standard.set(url.absoluteString, forKey: "remoteURL")
        connect(store, url: url, key: key.stringValue)
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        status = "オフ"
    }

    func connect(_ store: PlayerStore, url: URL, key: String) {
        disconnect()
        connection = Task {
            while !Task.isCancelled {
                status = "接続中"
                let ws = URLSession.shared.webSocketTask(with: url)
                socket = ws
                ws.resume()
                do { try await run(ws, store: store, key: key) }
                catch {
                    ws.cancel(with: .goingAway, reason: nil)
                    guard !Task.isCancelled else { return }
                    status = "接続失敗・再試行中"
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    private struct Request: Decodable {
        let action: String
        let nonce: UUID?
        let day: Date?
    }
    private struct Update: Encodable {
        let nonce: UUID
        let snapshot: RemoteSnapshot?
        let status: String
        let video, audio, result: String?
    }

    private func run(_ ws: URLSessionWebSocketTask, store: PlayerStore, key: String) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        try await ws.send(.string("player " + key))
        var day = Date()
        var revision: UUID?
        var dirty = false
        var tickets = [UUID: ContinuousClock.Instant]()
        var last = ContinuousClock.now
        let watchdog = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(5))
                if last.duration(to: .now) > .seconds(15) { ws.cancel(); return }
            }
        }
        defer { watchdog.cancel() }
        while !Task.isCancelled {
            let message = try await ws.receive()
            try Task.checkCancellation()
            guard case .string(let string) = message else { continue }
            last = .now
            if string == "idle" {
                if status != "接続済み・待機" { status = "接続済み・待機" }
                revision = nil
                tickets.removeAll()
                continue
            }
            if status != "Web操作中" { status = "Web操作中" }
            let data = Data(string.utf8)
            guard let request = try? decoder.decode(Request.self, from: data) else { continue }
            tickets = tickets.filter { $0.value.duration(to: .now) < .seconds(5) }
            var result: String?
            switch request.action {
            case "sync": revision = nil
            case "tick": break
            case "week":
                if let date = request.day, (0...7258118400).contains(date.timeIntervalSince1970) { day = date }
                revision = nil
            default:
                do {
                    guard let nonce = request.nonce, tickets.removeValue(forKey: nonce) != nil,
                          NSApp?.modalWindow == nil else { throw ProjectError.invalidValues }
                    try store.applyRemote(decoder.decode(RemoteCommand.self, from: data))
                    result = "操作を受け付けました"
                } catch { result = "操作できません。ロック、設定値、最新の状態を確認してください。" }
                revision = nil
            }
            let changed = revision != store.remoteRevision || dirty != store.isDirty
            revision = store.remoteRevision
            dirty = store.isDirty
            let nonce = UUID()
            tickets[nonce] = .now
            func playing(_ lane: MediaLane) -> String? {
                guard let track = store.engine.currentTrack(lane) else { return nil }
                let media = lane == .video ? store.engine.videoMedia : store.engine.audioMedia
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = media.image == nil ? media.player.currentTime().seconds : now - (media.started ?? now)
                let remaining = media.duration - elapsed
                return track.filename + (remaining.isFinite ? String(format: " · 残り %.0f 秒", max(0, remaining)) : "")
            }
            var snapshot = changed ? RemoteSnapshot(store, day: day) : nil
            if changed, let directory = store.directory {
                snapshot?.files = await Task.detached {
                    PlayerStore.remoteFiles(in: directory).map(\.lastPathComponent)
                }.value
                try Task.checkCancellation()
            }
            let update = Update(nonce: nonce, snapshot: snapshot,
                                status: store.engine.status, video: playing(.video), audio: playing(.audio), result: result)
            let bytes = try await Task.detached { try encoder.encode(update) }.value
            try await ws.send(.string(String(decoding: bytes, as: UTF8.self)))
        }
    }
}
