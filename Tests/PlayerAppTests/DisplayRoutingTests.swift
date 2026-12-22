import XCTest
@testable import GeoBoxPlayer

final class DisplayRoutingTests: XCTestCase {
    func testSelectionAndOrder() {
        let route = DisplayRoute(assignments: [.right: 7, .left: 9, .center: 3])
        XCTAssertEqual(route.resolve(available: [3, 7, 9, 12]), [9, 3, 7])
        XCTAssertTrue(route.allows(9, for: .left, available: [9]))
        XCTAssertFalse(route.allows(9, for: .right, available: [9]))
        XCTAssertNil(route.resolve(available: [3, 7, 12]))
    }

    func testRejectMissingAndDuplicateScreens() {
        var route = DisplayRoute(assignments: [.left: 1, .center: 2])
        XCTAssertNil(route.resolve(available: [1, 2, 3]))
        route.assignments[.right] = 2
        XCTAssertNil(route.resolve(available: [1, 2, 3]))
    }
}

extension DisplayRoutingTests {
    func testExcludeControlsSheetAndMirroring() {
        let screen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let control = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let overlap = control.offsetBy(dx: -20, dy: 0)
        XCTAssertTrue(DisplayRoute.eligible(frame: screen, control: control, sheet: nil, mirrored: false))
        XCTAssertFalse(DisplayRoute.eligible(frame: screen, control: overlap, sheet: nil, mirrored: false))
        XCTAssertFalse(DisplayRoute.eligible(frame: screen, control: control, sheet: overlap, mirrored: false))
        XCTAssertFalse(DisplayRoute.eligible(frame: screen, control: control, sheet: nil, mirrored: true))
    }
}
