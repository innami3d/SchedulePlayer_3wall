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

extension OutputModeTests {
    @MainActor func testProjectMappingWithoutDisplayAssignments() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".player")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PlayerStore(restoreLastProject:false)
        store.fileURL = url
        let walls = store.engine.walls
        walls.panels = try XCTUnwrap(ThreeWallLayout().applying(to:walls.panels))
        for i in 0..<3 {
            walls.panels[i].geo?.wallFrame = GeoFraming(zoomX:120.3,zoomY:98.6,x:-0.1,y:0.03)
        }
        walls.panels[1].geo?.panelFrame = GeoFraming(zoomX:95.55,zoomY:110,x:0.03,y:0.04)
        walls.panels[0].geo?.edge.right = 200.45
        walls.panels[1].geo?.mask.left = 120.5
        walls.panels[2].geo?.transition.r = 100.01
        XCTAssertTrue(store.isDirty)
        XCTAssertTrue(store.save())
        XCTAssertFalse(store.isDirty)
        let next = PlayerStore(restoreLastProject:false)
        next.openProject(at:url)
        XCTAssertEqual(next.engine.walls.panels, walls.panels)
        XCTAssertFalse(next.isDirty)
        XCTAssertTrue(next.engine.displayTest.route.assignments.isEmpty)
        next.engine.applyProfile(WallProfile(panels:Panel.geoThirds(),screens:[]),start:true)
        XCTAssertEqual(next.engine.walls.panels, walls.panels)
    }
}

import AppKit

extension OutputModeTests {
    @MainActor func testAutomaticRouteWaitsForExactScreensWithoutRestoringOldPanels() throws {
        let domain = "WallAuto."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        let store = PlayerStore(restoreLastProject:false)
        let e = PlaybackEngine(store:store,modeDefaults:defaults)
        defer { e.controlWindowDidClose() }
        let screens = ["left","center","right"].map { WallProfile.Screen(uuid:$0,width:1920,height:1080) }
        let saved = WallProfile(panels:Panel.geoThirds(),screens:screens)
        e.saveWallRoute(saved)
        e.walls.panels[1].geo?.brightness = 67.5
        defaults.set(true,forKey:PlaybackEngine.threeWallKey)
        e.startClock()
        XCTAssertTrue(e.waitingForScreens)
        XCTAssertFalse(e.walls.active)
        XCTAssertEqual(e.walls.panels[1].geo?.brightness,67.5)
        let expected = try XCTUnwrap(e.walls.expected)
        XCTAssertEqual(expected.screens,screens)
        var available: [UInt32:WallProfile.Screen] = [31:screens[0],11:screens[1]]
        XCTAssertNil(expected.route(available))
        available[42] = screens[2]
        XCTAssertEqual(expected.route(available)?.resolve(available:Set(available.keys)),[31,11,42])
        available[42]?.width = 3840
        XCTAssertNil(expected.route(available))
        e.testingRoutes = true
        XCTAssertFalse(e.canRouteWalls)
        e.testingRoutes = false
        store.locked = true
        XCTAssertFalse(e.canRouteWalls)
        store.locked = false
        e.beginWallAssignment()
        XCTAssertFalse(e.waitingForScreens)
        XCTAssertNil(e.walls.expected)
        e.setThreeWalls(false)
        e.setThreeWalls(true)
        XCTAssertTrue(e.waitingForScreens)
        e.setThreeWalls(false)
        XCTAssertFalse(e.waitingForScreens)
        XCTAssertFalse(e.canRouteWalls)
    }

    @MainActor func testExplicitStopAndLaunchOptOut() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("No window server") }
        let domain = "WallPause."+UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        let store = PlayerStore(restoreLastProject:false)
        let e = PlaybackEngine(store:store,modeDefaults:defaults)
        defer { e.controlWindowDidClose() }
        let screens = ["L","C","R"].map { WallProfile.Screen(uuid:$0,width:1920,height:1080) }
        e.saveWallRoute(WallProfile(panels:Panel.geoThirds(),screens:screens))
        e.autoStartWalls = false
        defaults.set(true,forKey:PlaybackEngine.threeWallKey)
        e.startClock()
        XCTAssertFalse(e.waitingForScreens)
        XCTAssertEqual(e.walls.expected?.screens,screens)
        let targets = (0..<3).map { i in
            (screen,CGRect(x:screen.visibleFrame.minX+CGFloat(i*102+4),y:screen.visibleFrame.minY+4,width:96,height:54))
        }
        e.walls.openWindows(targets)
        e.suspendWalls("test")
        XCTAssertTrue(e.waitingForScreens)
        e.walls.openWindows(targets)
        e.pauseWalls()
        e.retryWallRoute()
        XCTAssertFalse(e.waitingForScreens)
        XCTAssertFalse(e.walls.active)
        e.recoverWalls()
        XCTAssertTrue(e.waitingForScreens)
        XCTAssertFalse(e.autoStartWalls)
    }
}
