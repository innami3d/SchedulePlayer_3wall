import XCTest
import PlayerCore
@testable import GeoBoxPlayer

final class RemoteTests: XCTestCase {
    @MainActor private func command(_ store: PlayerStore, _ action: String, _ args: [String: Any] = [:]) throws -> RemoteCommand {
        var json = args
        json["action"] = action
        json["revision"] = store.remoteRevision.uuidString
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(RemoteCommand.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @MainActor func testRemoteMaterialLimits() throws {
        let store = PlayerStore(restoreLastProject: false)
        try store.applyRemote(command(store, "materialFPS", ["value": 59.94]))
        try store.applyRemote(command(store, "materialResolution", ["device": "3840×2160"]))
        XCTAssertEqual(store.project.materialFPS, 59.94)
        XCTAssertEqual(store.project.materialResolution, "3840×2160")
        XCTAssertThrowsError(try store.applyRemote(command(store, "materialFPS", ["value": -1])))
        XCTAssertThrowsError(try store.applyRemote(command(store, "materialResolution", ["device": "invalid"])))
        try store.applyRemote(command(store, "materialFPS", ["value": 0]))
        try store.applyRemote(command(store, "materialResolution", ["device": ""]))
        XCTAssertNil(store.project.materialFPS)
        XCTAssertNil(store.project.materialResolution)
    }

    @MainActor func testLockAndOutdatedRevision() async throws {
        let store = PlayerStore(restoreLastProject: false)
        let create = try command(store, "create", ["lane": "audio"])
        try store.applyRemote(create)
        XCTAssertThrowsError(try store.applyRemote(create))
        try store.applyRemote(command(store, "lock"))
        XCTAssertThrowsError(try store.applyRemote(command(store, "undo")))
        XCTAssertThrowsError(try store.applyRemote(command(store, "stop")))
        let staleUnlock = try command(store, "unlock")
        store.locked = false
        store.locked = true
        XCTAssertThrowsError(try store.applyRemote(staleUnlock))
        XCTAssertTrue(store.locked)
        let project = store.project
        try store.applyRemote(command(store, "unlock"))
        XCTAssertFalse(store.locked)
        XCTAssertEqual(store.project, project)
        XCTAssertThrowsError(try store.applyRemote(command(store, "unlock")))
        try store.applyRemote(command(store, "undo"))
        XCTAssertTrue(store.project.playlists.isEmpty)
    }

    @MainActor func testScheduleValidationAndScope() async throws {
        let store = PlayerStore(restoreLastProject: false)
        store.createPlaylist(.video)
        let id = try XCTUnwrap(store.selectedPlaylistID)
        let start = 1800000000000
        var args: [String: Any] = ["playlist": id.uuidString, "start": start, "end": start - 1,
            "repetition": "daily", "fades": ["fadeIn": 1, "fadeOut": 2]]
        XCTAssertThrowsError(try store.applyRemote(command(store, "schedule", args)))
        XCTAssertEqual(store.project.calendarEntries?.count, 0)
        args["end"] = start + 3600000
        try store.applyRemote(command(store, "schedule", args))
        let entry = try XCTUnwrap(store.project.calendarEntries?.first)
        try store.applyRemote(command(store, "removeEvent", ["entry": entry.id.uuidString,
            "occurrence": start, "scope": "occurrence"]))
        XCTAssertNil(store.project.calendarEntries?.first?.occurrence(on: entry.start))
        XCTAssertNotNil(store.project.calendarEntries?.first?.occurrence(on: entry.start.addingTimeInterval(86400)))
    }

    @MainActor func testRemoteTrackBoundsAndMissingTargets() async throws {
        let store = PlayerStore(restoreLastProject: false)
        var p = Playlist(name: "Test", lane: .video)
        let t = MediaTrack(path: "file.png", kind: .image)
        p.tracks = [t]
        store.project.playlists = [p]
        let ids = ["playlist": p.id.uuidString, "track": t.id.uuidString]
        XCTAssertThrowsError(try store.applyRemote(command(store, "track", ["playlist": p.id.uuidString,
            "track": t.id.uuidString, "value": -1])))
        XCTAssertThrowsError(try store.applyRemote(command(store, "delete", ["playlist": p.id.uuidString,
            "track": UUID().uuidString])))
        XCTAssertThrowsError(try store.applyRemote(command(store, "replace", ids.merging(["file":"../file.png"]) { a,_ in a })))
        XCTAssertEqual(store.project.playlists, [p])
    }
}
