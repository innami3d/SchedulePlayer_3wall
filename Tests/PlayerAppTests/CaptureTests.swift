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
