import XCTest
import AVFoundation
import Metal
import PlayerCore
@testable import GeoBoxPlayer

private final class TestFeed: CameraSource {
    let name = "Test camera", audioName = "Camera audio"
    var signal = CameraSignal()
    var audible = false
    var stopped = false
    func routeAudio(enabled: Bool, uid: String?) { audible = enabled }
    func stop() { stopped = true; audible = false }
    func refresh() throws {
        var raw: CVPixelBuffer?
        let options = [kCVPixelBufferMetalCompatibilityKey as String:true,
                       kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(nil,64,32,kCVPixelFormatType_32BGRA,options,&raw),kCVReturnSuccess)
        let pixel = try XCTUnwrap(raw)
        CVPixelBufferLockBaseAddress(pixel,[])
        memset(CVPixelBufferGetBaseAddress(pixel),255,CVPixelBufferGetDataSize(pixel))
        CVPixelBufferUnlockBaseAddress(pixel,[])
        var desc: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator:nil,imageBuffer:pixel,
                       formatDescriptionOut:&desc),noErr)
        var time = CMSampleTimingInfo(duration:CMTime(value:1,timescale:30),
                                      presentationTimeStamp:.zero,decodeTimeStamp:.invalid)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator:nil,imageBuffer:pixel,
                       formatDescription:try XCTUnwrap(desc),sampleTiming:&time,sampleBufferOut:&sample),noErr)
        signal = CameraSignal(video:sample,videoTime:CACurrentMediaTime(),audioTime:CACurrentMediaTime())
    }
}

final class CaptureTests: XCTestCase {
    @MainActor func testCueAndTakeAreSeparateAndSignalLossMutes() throws {
        let store = PlayerStore(restoreLastProject:false), a = TestFeed(), b = TestFeed()
        let e = store.engine
        defer { e.controlWindowDidClose() }
        e.startProject()
        e.cue(a)
        e.takeCamera()
        XCTAssertNil(e.camera)
        try a.refresh()
        XCTAssertTrue(e.canTake)
        XCTAssertFalse(a.audible)
        store.locked = true
        e.takeCamera()
        XCTAssertNil(e.camera)
        store.locked = false
        e.takeCamera()
        XCTAssertTrue(e.camera === a)
        XCTAssertTrue(e.videoVisible && a.audible)
        XCTAssertFalse(e.videoGate.active || e.audioGate.active)
        e.cue(b)
        XCTAssertTrue(a.audible)
        XCTAssertFalse(b.audible)
        a.signal.audioTime -= 3
        e.tick()
        XCTAssertFalse(a.audible || e.videoVisible)
        try a.refresh(); e.tick()
        XCTAssertTrue(a.audible)
        try b.refresh(); e.takeCamera()
        XCTAssertTrue(a.stopped && b.audible)
        e.setBlackout(true)
        XCTAssertFalse(b.audible || e.videoVisible)
        e.startProject()
        XCTAssertFalse(e.videoGate.active)
        e.setBlackout(false)
        XCTAssertTrue(b.audible)
        e.takeScheduler()
        XCTAssertTrue(b.stopped && e.schedulerSelected)
        XCTAssertNil(e.liveSample)
    }

    @MainActor func testCaptureSamplesReachMetalAndShutdown() async throws {
        let store = PlayerStore(restoreLastProject:false), feed = TestFeed()
        let e = store.engine
        let gpu = try XCTUnwrap(e.walls.gpu)
        let panels = e.walls.panels
        e.walls.hold()
        try feed.refresh()
        e.cue(feed); e.takeCamera()
        e.walls.updateCamera(e.liveSample,gpu:gpu)
        let texture = try XCTUnwrap(e.walls.source)
        XCTAssertEqual(texture.width,64)
        XCTAssertEqual(texture.height,32)
        XCTAssertEqual(e.walls.panels,panels)
        let surface = VideoSurface(frame:CGRect(x:0,y:0,width:64,height:32))
        surface.showCamera(e.liveSample)
        surface.showCamera(nil)
        feed.signal.videoTime -= 2
        e.tick()
        XCTAssertFalse(e.videoVisible || feed.audible)
        e.walls.updateCamera(e.liveSample,gpu:gpu)
        XCTAssertNil(e.walls.source)
        await e.shutdown()
        XCTAssertTrue(feed.stopped)
        XCTAssertFalse(e.outputIsActive)
    }

    @MainActor func testReturnToCurrentScheduledImage() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".png")
        defer { try? FileManager.default.removeItem(at:path) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:8,pixelsHigh:8,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.calibratedRGB,bytesPerRow:0,bitsPerPixel:0))
        try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:path)
        let store = PlayerStore(restoreLastProject:false), feed = TestFeed()
        let e = store.engine
        defer { e.controlWindowDidClose() }
        var list = Playlist(name:"Now",lane:.video)
        list.tracks = [.init(path:path.path,kind:.image,imageDuration:120)]
        store.project.playlists = [list]
        let now = Date()
        store.project.calendarEntries = [CalendarEntry(playlistID:list.id,start:now.addingTimeInterval(-20),
                                            end:now.addingTimeInterval(80),fades:.init(fadeIn:0,fadeOut:0))]
        store.prepareMedia()
        for _ in 0..<100 {
            if store.library.prepared(path) != nil { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        try feed.refresh(); e.cue(feed); e.takeCamera()
        e.resetSchedule(reconcile:true); e.tick()
        XCTAssertNil(e.videoState.playlistID)
        e.takeScheduler()
        XCTAssertEqual(e.videoState.playlistID,list.id)
        XCTAssertEqual(ProcessInfo.processInfo.systemUptime - (try XCTUnwrap(e.videoMedia.started)),20,accuracy:2)
    }
}

import SwiftUI

extension CaptureTests {
    @MainActor func testControlWorkspaceInBothModes() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("No window server") }
        let domain = "CaptureTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:domain))
        defer { defaults.removePersistentDomain(forName:domain) }
        for capture in [false,true] {
            let store = PlayerStore(restoreLastProject:false)
            store.engine = PlaybackEngine(store:store,modeDefaults:defaults)
            var list = Playlist(name:"水の庭",lane:.video)
            list.tracks = [.init(path:"demo.mov",kind:.video)]
            store.project.playlists = [list]
            let now = Date()
            store.project.calendarEntries = [CalendarEntry(playlistID:list.id,start:now.addingTimeInterval(-120),
                                                            end:now.addingTimeInterval(1200))]
            let host = NSHostingView(rootView:WorkspaceView(store:store,engine:store.engine,library:store.library,
                                                           remote:RemoteLink(defaults:defaults),capture:capture))
            let window = NSWindow(contentRect:CGRect(x:0,y:0,width:1080,height:720),styleMask:[.titled,.closable],
                                  backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            defer { store.engine.controlWindowDidClose(); window.close() }
            window.contentView = host
            window.center(); window.orderBack(nil)
            try await Task.sleep(for:.milliseconds(200))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width,1080)
            XCTAssertNil(store.engine.candidate)
            XCTAssertTrue(store.engine.schedulerSelected)
            if let folder = ProcessInfo.processInfo.environment["PLAYER_UI_TEST_DIR"],
               let image = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                host.cacheDisplay(in:host.bounds,to:image)
                let path = URL(fileURLWithPath:folder).appendingPathComponent(capture ? "camera.png" : "today.png")
                try image.representation(using:.png,properties:[:])?.write(to:path)
            }
        }
    }

    @MainActor func testRemoteCannotOverrideLiveOrBlackout() throws {
        let store = PlayerStore(restoreLastProject:false)
        defer { store.engine.controlWindowDidClose() }
        let feed = TestFeed()
        try feed.refresh()
        store.engine.cue(feed); store.engine.takeCamera()
        func command(_ action:String) throws -> RemoteCommand {
            try JSONDecoder().decode(RemoteCommand.self,from:JSONSerialization.data(withJSONObject:
                ["action":action,"revision":store.remoteRevision.uuidString]))
        }
        XCTAssertThrowsError(try store.applyRemote(command("start")))
        XCTAssertTrue(feed.audible)
        try store.applyRemote(command("stop"))
        XCTAssertTrue(store.engine.blackout)
        XCTAssertFalse(feed.audible)
        store.engine.prepareProjectChange()
        XCTAssertTrue(feed.stopped)
        XCTAssertTrue(store.engine.schedulerSelected)
    }
}

extension CaptureTests {
    @MainActor func testThreeSurfaceCameraPresentation() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("No window server") }
        let store = PlayerStore(restoreLastProject:false)
        let e = store.engine, feed = TestFeed()
        defer { e.controlWindowDidClose() }
        e.walls.panels = try XCTUnwrap(ThreeWallLayout().applying(to:e.walls.panels))
        e.walls.hold()
        try feed.refresh()
        e.cue(feed); e.takeCamera()
        e.walls.openWindows((0..<3).map { i in
            (screen,NSRect(x:screen.visibleFrame.minX+CGFloat(i*102+4),y:screen.visibleFrame.minY+4,width:96,height:54))
        })
        for _ in 0..<90 {
            e.walls.render(e)
            try await Task.sleep(for:.milliseconds(20))
            if e.walls.outputStatus.contains("映像送出中") { break }
        }
        XCTAssertGreaterThan(e.walls.presentedBatches,0)
        XCTAssertEqual(e.walls.outputStatus,"3面 映像送出中")
        XCTAssertEqual(e.walls.source?.width,64)
    }
}
