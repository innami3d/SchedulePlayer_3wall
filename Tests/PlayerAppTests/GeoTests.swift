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
        let navigation = MappingNavigation()
        let host = NSHostingView(rootView:WallSettings(store:store,renderer:renderer,test:engine.displayTest,navigation:navigation))
        window.contentView = host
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
        renderer.pattern = true
        var tabTimes = [Int](), screenTimes = [Int]()
        for _ in 0..<3 {
            for tab in [1,2,3,5,0] {
                for screen in [0,1,2] {
                    let begin = CACurrentMediaTime()
                    if screen == 0 { navigation.tab = tab }
                    else { navigation.selection = (navigation.selection + 1) % 3 }
                    host.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    CATransaction.flush()
                    renderer.render(engine)
                    try await Task.sleep(for:.milliseconds(17))
                    let duration = CACurrentMediaTime() - begin
                    if screen == 0 { tabTimes.append(Int(duration*1000)) }
                    else { screenTimes.append(Int(duration*1000)) }
                }
            }
        }
        // Includes one 17 ms preview interval. Keep a generous bound for slower CI hosts.
        for (kind,samples) in [("tab",tabTimes),("screen",screenTimes)] {
            let sorted = samples.sorted()
            print("mapping-ms",kind,sorted)
            XCTAssertLessThan(sorted[sorted.count/2],150)
        }
    }
}

extension WallTests {
    @MainActor func testMappingRowRebindsAndHonorsLock() throws {
        var left = 0.0, right = 300.0
        let row = GeoValue.Row(frame:CGRect(x:0,y:0,width:380,height:26))
        let a = GeoValue("Left",Binding(get:{left},set:{left = $0}),0...1920,edge:true)
        let b = GeoValue("Right",Binding(get:{right},set:{right = $0}),0...1920,edge:true)
        row.configure(a,enabled:true)
        let step = try XCTUnwrap(row.subviews.compactMap { $0 as? NSStepper }.first)
        step.integerValue = 1
        step.sendAction(step.action,to:step.target)
        XCTAssertEqual(left,50)
        row.configure(b,enabled:true)
        let slider = try XCTUnwrap(row.subviews.compactMap { $0 as? NSSlider }.first)
        XCTAssertEqual(slider.integerValue,300)
        slider.doubleValue = 421.8
        slider.sendAction(slider.action,to:slider.target)
        XCTAssertEqual(right,421.8)
        XCTAssertEqual(step.increment,0.1)
        let field = try XCTUnwrap(row.subviews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
        func enter(_ text: String) {
            field.stringValue = text
            row.controlTextDidEndEditing(Notification(name:NSText.didEndEditingNotification))
        }
        enter("51.27")
        XCTAssertEqual(right,51.27)
        enter("nan")
        XCTAssertEqual(right,51.27)
        enter("50")
        step.doubleValue = 49.9
        step.sendAction(step.action,to:step.target)
        XCTAssertEqual(right,0)
        XCTAssertEqual(left,50)
        row.configure(b,enabled:false)
        XCTAssertFalse(slider.isEnabled)
        XCTAssertFalse(step.isEnabled)
    }
}

extension WallTests {
    func testDecimalMapping() throws {
        var g = GeoParameters()
        g.overlap.left = -0.25
        g.points[0] = CGPoint(x:0.01,y:-0.37)
        g.edge.right = 100.25
        g.transition.b = 219.75
        g.brightness = 50.12
        XCTAssertTrue(g.valid)
        XCTAssertEqual(g.crop.minX * 3840,0.25,accuracy:0.0001)
        XCTAssertEqual(g.vertices[0].x * 1920,0.01,accuracy:0.0001)
        XCTAssertEqual(g.uniforms[1].y * 1920,100.25,accuracy:0.0001)
        XCTAssertEqual(g.uniforms[4].z,2.1975,accuracy:0.0001)
        XCTAssertEqual(g.uniforms[9].x,0.0012,accuracy:0.0001)
        XCTAssertEqual(try JSONDecoder().decode(GeoParameters.self,from:JSONEncoder().encode(g)),g)
        g.edge.right = 49.99
        XCTAssertFalse(g.valid)
    }
}

extension WallTests {
    func testFramingKeepsSeamsAndFits4KHeight() throws {
        var wall = Panel.geoThirds().compactMap { $0.geo }
        for i in wall.indices {
            wall[i].overlap = GeoSides(left:100,right:100,top:-120,bottom:-60)
            wall[i].edge.right = 160
        }
        let original = wall
        let fit = try XCTUnwrap(wall[1].fitted(.height,wall:wall))
        for i in wall.indices {
            wall[i].wallFrame = fit
            XCTAssertEqual(wall[i].crop.minY,0,accuracy:1e-9)
            XCTAssertEqual(wall[i].crop.maxY,1,accuracy:1e-9)
            XCTAssertEqual(wall[i].crop.minX,original[i].crop.minX,accuracy:1e-9)
            XCTAssertEqual(wall[i].uniforms,original[i].uniforms)
            XCTAssertTrue(wall[i].valid)
        }
        let frame = GeoFraming(zoomX:123.45,zoomY:91.25,x:0.02,y:-0.06)
        wall[0].wallFrame = frame
        wall[1].wallFrame = frame
        XCTAssertEqual(wall[0].crop.midX + wall[0].crop.width * 640/1480,
                       wall[1].crop.midX - wall[1].crop.width * 640/1480,accuracy:1e-9)
    }

    func testFitFillAndLocalFraming() throws {
        let wall = Panel.geoThirds().compactMap { $0.geo }
        var center = wall[1]
        center.wallFrame = try XCTUnwrap(center.fitted(.inset,wall:wall))
        XCTAssertEqual(center.crop.minY * -0.95,0.025,accuracy:1e-8)
        XCTAssertEqual(center.crop.width,1.0/3,accuracy:1e-8)
        let fit = try XCTUnwrap(center.fitted(.fit,wall:wall))
        XCTAssertEqual(fit.zoomX,100.0/3,accuracy:1e-8)
        XCTAssertEqual(fit.zoomY,100,accuracy:1e-8)
        let fill = try XCTUnwrap(center.fitted(.fill,wall:wall))
        XCTAssertEqual(fill.zoomY,300,accuracy:1e-8)
        center.wallFrame = GeoFraming(zoomX:120,zoomY:90,x:0.1,y:0.05)
        center.panelFrame = try XCTUnwrap(center.fitted(.stretch,wall:nil))
        XCTAssertEqual(center.crop.minX,0,accuracy:1e-9)
        XCTAssertEqual(center.crop.minY,0,accuracy:1e-9)
        XCTAssertEqual(center.crop.width,1,accuracy:1e-9)
        XCTAssertEqual(center.crop.height,1,accuracy:1e-9)
        center.panelFrame?.zoomY = 0
        XCTAssertFalse(center.valid)
        let old = try JSONEncoder().encode(wall[0])
        XCTAssertFalse(String(decoding:old,as:UTF8.self).contains("wallFrame"))
        XCTAssertEqual(try JSONDecoder().decode(GeoParameters.self,from:old).crop,wall[0].baseCrop)
    }
}

extension WallTests {
    func testTatami4KLayout() throws {
        var original = Panel.geoThirds()
        original[1].geo?.width = 3840
        original[1].geo?.height = 2160
        original[1].geo?.points[1].x = -3.75
        original[0].geo?.brightness = 61
        let result = try XCTUnwrap(ThreeWallLayout().applying(to:original))
        XCTAssertEqual(result[1].geo?.points, original[1].geo?.points)
        XCTAssertEqual(result[0].geo?.brightness,61)
        let wall = result.compactMap { $0.geo }
        XCTAssertEqual(wall.count,3)
        for (i,g) in wall.enumerated() {
            XCTAssertEqual(g.crop.minX * 3840,Double(1161*i),accuracy:1e-8)
            XCTAssertEqual(g.crop.width * 3840,1518,accuracy:1e-8)
            XCTAssertEqual(g.crop.minY * 2160,653,accuracy:1e-8)
            XCTAssertEqual(g.crop.maxY * 2160,1507,accuracy:1e-8)
            XCTAssertEqual(g.edge.left/Double(g.width),i == 0 ? 0 : 357.0/1518,accuracy:1e-9)
            XCTAssertEqual(g.edge.right/Double(g.width),i == 2 ? 0 : 357.0/1518,accuracy:1e-9)
            if i > 0 {
                XCTAssertEqual((wall[i-1].crop.maxX-g.crop.minX)*3840,357,accuracy:1e-8)
            }
            var fitted = g
            fitted.wallFrame = try XCTUnwrap(g.fitted(.height,wall:wall))
            XCTAssertEqual(fitted.crop.height * 2160,854,accuracy:1e-8)
        }
        let profile = try WallProfile(panels:result,screens:[]).validated()
        XCTAssertEqual(try JSONDecoder().decode(WallProfile.self,from:JSONEncoder().encode(profile)).validated(),profile)
        let strip = try XCTUnwrap(ThreeWallLayout(height:854,top:0,bottom:0).applying(to:result))
        XCTAssertEqual(strip[0].geo?.crop.height,1)
        XCTAssertNil(ThreeWallLayout(height:1000).applying(to:original))
        XCTAssertNil(ThreeWallLayout(seam:1000).applying(to:original))
    }
}

import Metal

extension WallTests {
    func testTatamiMetalExcludesLetterboxAtBothEdges() throws {
        let gpu = try XCTUnwrap(WallGPU())
        let source = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:3840,height:2160,mipmapped:false)
        source.storageMode = .shared
        let input = try XCTUnwrap(gpu.device.makeTexture(descriptor:source))
        var pixels = [UInt32](repeating:0xff000000,count:3840*2160)
        for i in (653*3840)..<(1507*3840) { pixels[i] = 0xffffffff }
        pixels.withUnsafeBytes {
            input.replace(region:MTLRegionMake2D(0,0,3840,2160),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:3840*4)
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1920,height:1080,mipmapped:false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let output = try XCTUnwrap(gpu.device.makeTexture(descriptor:desc))
        let panels = try XCTUnwrap(ThreeWallLayout().applying(to:Panel.geoThirds()))
        for (channel,panel) in panels.enumerated() {
            let cmd = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            XCTAssertTrue(gpu.encode(cmd,into:output,input:input,panel:panel,fade:SIMD4(0,0,0,1),
                                     pattern:false,frame:0,channel:channel))
            cmd.commit(); cmd.waitUntilCompleted()
            XCTAssertEqual(cmd.status,.completed)
            for y in [0,540,1079] {
                var pixel: UInt32 = 0
                output.getBytes(&pixel,bytesPerRow:4,from:MTLRegionMake2D(960,y,1,1),mipmapLevel:0)
                XCTAssertEqual(pixel,0xffffffff)
            }
        }
    }
}
