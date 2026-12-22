import XCTest
@testable import GeoBoxPlayer

extension WallTests {
    func testVideoWallExamples() throws {
        var g = GeoParameters()
        g.zoomV = 3
        g.overlap = GeoSides(left:-320,right:320,bottom:80)
        XCTAssertTrue(g.valid)
        XCTAssertEqual(g.crop.minX*3840,320,accuracy:0.01)
        XCTAssertEqual(g.crop.width*3840,1280,accuracy:0.01)
        XCTAssertEqual(g.crop.height*2160,800,accuracy:0.01)
        g.panH = 4
        XCTAssertFalse(g.valid)
        g.panH = 2; g.edge.left = 49
        XCTAssertFalse(g.valid)
        g.edge.left = 50
        XCTAssertTrue(g.valid)
    }

    func testGeoBlendAndWarp() throws {
        var panel = Panel.thirds()[0]
        var g = GeoParameters()
        g.resize(9)
        g.edge.left = 960
        g.mask.right = 160
        g.transition.r = 100
        panel.geo = g
        XCTAssertTrue(panel.valid)
        let row = try pixels(panel)
        XCTAssertLessThan(row[4*8+2],row[4*8+1])
        XCTAssertEqual(row[4*41],255)
        XCTAssertEqual(row[4*63],0)
        g.points[0].x = 601
        XCTAssertFalse(g.valid)
        let data = try JSONEncoder().encode(panel)
        XCTAssertEqual(try JSONDecoder().decode(Panel.self,from:data),panel)
        XCTAssertNil(try JSONDecoder().decode(Panel.self,from:JSONEncoder().encode(Panel.thirds()[0])).geo)
    }
}

import SwiftUI

extension WallTests {
    @MainActor func testGeoEditorAndVenueFile() throws {
        var panels = Panel.geoThirds()
        for i in panels.indices {
            panels[i].geo?.inputW = 5760
            XCTAssertEqual(panels[i].geo?.panH,i+1)
            XCTAssertEqual(panels[i].geo?.inputW,5760)
        }
        panels[1].geo?.edge.left = 320
        panels[1].geo?.resize(9)
        panels[1].geo?.points[15].x = -30
        panels[1].geo?.offsets[4].b = 22
        let profile = WallProfile(panels:panels,screens:[])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mapping")
        defer { try? FileManager.default.removeItem(at:url) }
        try JSONEncoder().encode(profile).write(to:url,options:.atomic)
        let restored = try WallProfile.read(url)
        XCTAssertEqual(restored,profile)
        XCTAssertEqual(restored.panels[1].geo?.edge.left,320)
        XCTAssertEqual(restored.panels[1].geo?.points[15].x,-30)
        XCTAssertEqual(restored.panels[1].geo?.offsets[4].b,22)
        let start = ProcessInfo.processInfo.systemUptime
        for tab in 0...3 {
            let view = NSHostingView(rootView: GeoEditor(panel:.constant(restored.panels[1]),tab:tab))
            view.frame = CGRect(x:0,y:0,width:920,height:270)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.fittingSize.height,20)
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 5,
                          "Mapping controls should not block the main thread for seconds")
    }
}

extension WallTests {
    @MainActor func testAlwaysGeoOnNewAndImportedPanels() throws {
        let store = PlayerStore(restoreLastProject:false)
        let engine = store.engine
        XCTAssertEqual(engine.walls.panels.compactMap { $0.geo?.panH },[1,2,3])
        var legacy = Panel.thirds()
        legacy[0].right = 0.1
        legacy[1].corners[0].x = 0.1
        legacy[2].geo = GeoParameters()
        legacy[2].geo?.pitch = 84
        let value = try WallProfile(panels:legacy,screens:[]).validated()
        engine.applyProfile(value,start:false)
        let saved = try engine.profile()
        XCTAssertEqual(saved.panels.compactMap { $0.geo }.count,3)
        XCTAssertEqual(saved.panels[0].geo?.edge.right,192)
        XCTAssertEqual(saved.panels[1].geo?.points[0].x,192)
        XCTAssertEqual(saved.panels[2].geo?.pitch,84)
        engine.applyProfile(saved,start:false)
        XCTAssertEqual(engine.walls.panels,saved.panels)
    }
}

extension WallTests {
    @MainActor func testMappingWindowOpensAndRendersPreview() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("No window server") }
        let store = PlayerStore(restoreLastProject:false)
        let engine = store.engine
        let renderer = engine.walls
        let start = ProcessInfo.processInfo.systemUptime
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:980,height:650),
                              styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        defer { window.close(); engine.controlWindowDidClose() }
        window.contentView = NSHostingView(rootView:WallSettings(store:store,renderer:renderer,test:engine.displayTest))
        window.center()
        window.orderBack(nil)
        window.displayIfNeeded()
        for _ in 0..<30 {
            try await Task.sleep(for:.milliseconds(16))
            renderer.render(engine)
            if renderer.frame > 0 { break }
        }
        XCTAssertGreaterThan(renderer.frame,0)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start,5)
    }
}
