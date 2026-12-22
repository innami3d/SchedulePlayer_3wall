import XCTest
@testable import GeoBoxPlayer

final class WallPresentationTests: XCTestCase {
    func testNoFalseSuccessForMissingOrLateFrames() {
        var display = WallPresentation()
        display.reset(.media)
        let id = display.generation
        display.record(0,at:1,generation:id)
        display.record(1,at:0,generation:id)
        display.record(2,at:1,generation:id)
        XCTAssertEqual(display.summary(at:1.2),"表示未確認：中央")
        display.record(1,at:1,generation:id)
        XCTAssertEqual(display.summary(at:1.2),"3面 映像送出中")
        XCTAssertTrue(display.summary(at:2.5).contains("未確認"))
        display.reset(.media)
        for i in 0..<3 { display.record(i,at:3,generation:id) }
        XCTAssertTrue(display.summary(at:3).contains("未確認"))
    }

    func testBlackIsNotVideo() {
        var display = WallPresentation()
        for content in [WallPresentation.Content.idle, .waiting, .pattern] {
            display.reset(content)
            for i in 0..<3 { display.record(i,at:1,generation:display.generation) }
            XCTAssertFalse(display.summary(at:1.2).contains("映像送出中"))
        }
    }
}

import AppKit

extension WallPresentationTests {
    @MainActor func testPresentationOnThreeWindowSurfaces() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("No window server") }
        let store = PlayerStore(restoreLastProject:false)
        let engine = store.engine
        let renderer = engine.walls
        let targets = (0..<3).map { i in
            (screen, NSRect(x:screen.visibleFrame.minX+CGFloat(i*102+4),y:screen.visibleFrame.minY+4,width:96,height:54))
        }
        renderer.openWindows(targets)
        defer { renderer.close() }
        renderer.pattern = true
        for _ in 0..<90 {
            renderer.render(engine)
            try await Task.sleep(for:.milliseconds(20))
            if renderer.outputStatus.contains("パターン表示中") { break }
        }
        XCTAssertEqual(renderer.outputStatus,"3面 パターン表示中")
        // Let the last submitted batch finish, then withhold one output.
        try await Task.sleep(for:.milliseconds(100))
        let views = NSApp.windows.compactMap { $0.contentView?.subviews.first as? WallView }
            .filter { $0.window?.isVisible == true && $0.window?.level == .screenSaver }
        XCTAssertEqual(views.count, 3)
        let withheld = try XCTUnwrap(views.first)
        let before = renderer.presentedBatches
        XCTAssertGreaterThan(before, 0)
        withheld.isHidden = true
        for _ in 0..<8 {
            renderer.render(engine)
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertEqual(renderer.presentedBatches, before)
        withheld.isHidden = false
        for _ in 0..<120 {
            renderer.render(engine)
            try await Task.sleep(for:.milliseconds(20))
        }
        XCTAssertGreaterThan(renderer.presentedBatches, before + 30)
        XCTAssertEqual(renderer.outputStatus,"3面 パターン表示中")
        renderer.compatibility = true
        for _ in 0..<90 {
            renderer.render(engine)
            try await Task.sleep(for:.milliseconds(20))
            if renderer.outputStatus == "互換 · 3面 パターン表示中" { break }
        }
        XCTAssertEqual(renderer.outputStatus,"互換 · 3面 パターン表示中")
        renderer.compatibility = false
        renderer.pattern = false
        for _ in 0..<90 {
            renderer.render(engine)
            try await Task.sleep(for:.milliseconds(20))
            if renderer.outputStatus.contains("黒待機") { break }
        }
        XCTAssertEqual(renderer.outputStatus,"3面 黒待機 · 映像の再生待ち")
    }
}
