import XCTest
@testable import GeoBoxPlayer

final class OutputModeTests: XCTestCase {
    @MainActor func testSwitchAndLockDuringPlayback() throws {
        let domain = "WallMode."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        let store = PlayerStore(restoreLastProject:false)
        let engine = PlaybackEngine(store:store,modeDefaults:defaults)
        defer { engine.controlWindowDidClose() }
        XCTAssertFalse(PlaybackEngine.prefersThreeWalls(defaults))
        engine.startProject()
        engine.setThreeWalls(true)
        XCTAssertTrue(engine.walls.multi)
        XCTAssertTrue(PlaybackEngine.prefersThreeWalls(defaults))
        XCTAssertTrue(engine.outputIsActive)
        engine.routeWalls()
        XCTAssertFalse(engine.hasVideoOutput)
        XCTAssertTrue(engine.modeSummary.contains("保留"))
        store.locked = true
        engine.setThreeWalls(false)
        XCTAssertTrue(engine.walls.multi)
        store.locked = false
        engine.setThreeWalls(false)
        XCTAssertFalse(engine.walls.multi)
        XCTAssertFalse(PlaybackEngine.prefersThreeWalls(defaults))
        XCTAssertTrue(engine.outputIsActive)
        XCTAssertTrue(engine.modeSummary.contains("1面"))
    }

    @MainActor func testSingleOverridesLegacyStartupProfile() throws {
        let domain = "WallMode."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        defaults.set(Data([1]),forKey:PlaybackEngine.mappingKey)
        XCTAssertTrue(PlaybackEngine.prefersThreeWalls(defaults))
        let store = PlayerStore(restoreLastProject:false)
        let engine = PlaybackEngine(store:store,modeDefaults:defaults)
        engine.startClock()
        XCTAssertTrue(engine.walls.multi)
        engine.setThreeWalls(false)
        engine.controlWindowDidClose()
        let next = PlaybackEngine(store:store,modeDefaults:defaults)
        defer { next.controlWindowDidClose() }
        next.startClock()
        XCTAssertFalse(next.walls.multi)
        XCTAssertNotNil(defaults.data(forKey:PlaybackEngine.mappingKey))
    }
}
