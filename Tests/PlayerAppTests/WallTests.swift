import XCTest
import Metal
@testable import GeoBoxPlayer

final class WallTests: XCTestCase {
    func testGPU() throws {
        let gpu = try XCTUnwrap(WallGPU())
        let cmd = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 32, mipmapped: false)
        desc.usage = .renderTarget
        let outputs = try Panel.thirds().map { panel in
            let target = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
            gpu.encode(cmd, into: target, input: nil, panel: panel, fade: .zero, pattern: true, frame: 42)
            return target
        }
        cmd.commit(); cmd.waitUntilCompleted()
        XCTAssertEqual(cmd.status, .completed)
        let greens = outputs.map { t -> UInt8 in
            var pixel = [UInt8](repeating: 0, count: 4)
            t.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(30,8,1,1), mipmapLevel: 0)
            return pixel[1]
        }
        XCTAssertLessThan(greens[0],greens[1])
        XCTAssertLessThan(greens[1],greens[2])
    }
}

extension WallTests {
    func testMapping() {
        var p = Panel.thirds()[1]
        XCTAssertTrue(Panel.validCrop(p.crop))
        p.output = CGRect(x: -0.1, y: 0.2, width: 0.8, height: 0.5)
        XCTAssertEqual(p.vertices[0].x, -0.1, accuracy: 0.00001)
        XCTAssertEqual(p.vertices[0].z, 1/3.0, accuracy: 0.00001)
        XCTAssertEqual(p.vertices[44].y, 0.7, accuracy: 0.00001)
        p.crop.origin.x = 0.9
        XCTAssertFalse(Panel.validCrop(p.crop))
    }
}

extension WallTests {
    func testProjectiveQuad() {
        var p = Panel.thirds()[0]
        p.corners[0].x = 0.25
        p.corners[1].x = 0.75
        XCTAssertTrue(Panel.convex(p.corners))
        let mid = p.project(CGPoint(x:0.5,y:0.5)).0
        XCTAssertEqual(mid.x, 0.5, accuracy: 0.00001)
        XCTAssertEqual(mid.y, 1/3.0, accuracy: 0.00001)
        p.corners[1].x = 0
        XCTAssertFalse(Panel.convex(p.corners))
    }
}

extension WallTests {
    func testBlendEnergy() throws {
        let panels = Panel.panorama(0.25)
        XCTAssertEqual(panels[0].crop.maxX-panels[1].crop.minX,panels[0].crop.width/4,accuracy:0.00001)
        XCTAssertEqual(panels[2].crop.maxX,1,accuracy:0.00001)
        let a = try pixels(panels[0]), b = try pixels(panels[1])
        for i in 0..<16 {
            let l = pow(Double(a[(48+i)*4])/255,2.2)
            let r = pow(Double(b[i*4])/255,2.2)
            XCTAssertEqual(l+r,1,accuracy:0.012)
        }
    }

    func pixels(_ panel: Panel) throws -> [UInt8] {
        let gpu = try XCTUnwrap(WallGPU())
        let buffer = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:64,height:32,mipmapped:false)
        desc.usage = .renderTarget
        let t = try XCTUnwrap(gpu.device.makeTexture(descriptor:desc))
        gpu.encode(buffer, into:t, input:nil, panel:panel, fade:.zero, pattern:false, frame:0, level:1)
        buffer.commit(); buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating:0,count:256)
        t.getBytes(&bytes,bytesPerRow:256,from:MTLRegionMake2D(0,16,64,1),mipmapLevel:0)
        return bytes
    }
}

extension WallTests {
    func testMeshColorMask() throws {
        var p = Panel.thirds()[1]
        p.mesh[4].x = 0.6
        XCTAssertTrue(Panel.validMesh(p.mesh))
        XCTAssertEqual(p.vertices[8].x, 0.6, accuracy:0.0001)
        p.red = 0.5; p.maskLeft = 0.25
        let row = try pixels(p)
        XCTAssertEqual(row[2],0)
        XCTAssertEqual(Int(row[130]),128,accuracy:1)
        XCTAssertEqual(row[129],255)
        p.mesh[4] = .zero
        XCTAssertFalse(Panel.validMesh(p.mesh))
    }
}

extension WallTests {
    func testProfileRoundTripAndMatching() throws {
        let screens = ["a","b","c"].map { WallProfile.Screen(uuid:$0,width:1920,height:1080) }
        var profile = WallProfile(panels:Panel.panorama(0.2),screens:screens)
        profile.panels[1].mesh[4].x = 0.55
        let data = try JSONEncoder().encode(profile)
        XCTAssertEqual(try JSONDecoder().decode(WallProfile.self,from:data).validated(),profile)
        var map: [UInt32:WallProfile.Screen] = [9:screens[1],3:screens[2],2:screens[0]]
        XCTAssertEqual(profile.route(map)?.assignments[.center],9)
        map[7] = screens[1]
        XCTAssertNil(profile.route(map))
        map[7] = nil; map[3]?.height = 720
        XCTAssertNil(profile.route(map))
        profile.panels[0].mesh = []
        XCTAssertThrowsError(try profile.validated())
        profile.panels = []
        XCTAssertThrowsError(try profile.validated())
    }
}

extension WallTests {
    func testDiagnostics() {
        var meter = WallMonitor()
        for i in 0...60 where i != 12 { _ = meter.tick(Double(i)/60, missed:i == 22) }
        XCTAssertEqual(meter.gaps,1)
        XCTAssertEqual(meter.misses,1)
        XCTAssertEqual(meter.fps,60)
    }

    func testThreeWallSoak() throws {
        let gpu = try XCTUnwrap(WallGPU())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1920,height:1080,mipmapped:false)
        desc.usage = .renderTarget
        let panels = Panel.panorama(0.1)
        let outputs = try panels.map { _ in try XCTUnwrap(gpu.device.makeTexture(descriptor:desc)) }
        for frame in 0..<180 {
            try autoreleasepool {
                let cmd = try XCTUnwrap(gpu.queue.makeCommandBuffer())
                for i in 0..<3 {
                    gpu.encode(cmd, into:outputs[i],input:nil,panel:panels[i],fade:.zero,pattern:true,frame:frame)
                }
                cmd.commit(); cmd.waitUntilCompleted()
                XCTAssertEqual(cmd.status,.completed)
            }
        }
    }
}
