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
        var panels = Panel.thirds()
        for i in panels.indices {
            panels[i].enableGeo(true,index:i,input:CGSize(width:5760,height:1080),outputSize:CGSize(width:1920,height:1080))
            XCTAssertEqual(panels[i].activeGeo?.panH,i+1)
            XCTAssertEqual(panels[i].activeGeo?.inputW,5760)
        }
        panels[1].geo?.edge.left = 320
        panels[1].geo?.resize(9)
        panels[1].geo?.points[15].x = -30
        panels[1].geo?.offsets[4].b = 22
        panels[1].enableGeo(false,index:1,input:nil,outputSize:nil)
        XCTAssertNil(panels[1].activeGeo)
        let profile = WallProfile(panels:panels,screens:[])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mapping")
        defer { try? FileManager.default.removeItem(at:url) }
        try JSONEncoder().encode(profile).write(to:url,options:.atomic)
        var restored = try WallProfile.read(url)
        XCTAssertEqual(restored,profile)
        restored.panels[1].enableGeo(true,index:1,input:nil,outputSize:nil)
        XCTAssertEqual(restored.panels[1].activeGeo?.edge.left,320)
        XCTAssertEqual(restored.panels[1].activeGeo?.points[15].x,-30)
        XCTAssertEqual(restored.panels[1].activeGeo?.offsets[4].b,22)
        for tab in 0...3 {
            let view = NSHostingView(rootView: GeoEditor(panel:.constant(restored.panels[1]),tab:tab))
            view.frame = CGRect(x:0,y:0,width:920,height:270)
            view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(view.fittingSize.height,20)
        }
    }
}
