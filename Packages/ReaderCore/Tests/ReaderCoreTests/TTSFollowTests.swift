import XCTest
@testable import ReaderCore

final class TTSFollowTests: XCTestCase {
    private let viewport = TTSScrollViewport(offsetY: 1000, height: 800, maxOffsetY: 5000)

    private func line(_ mid: Double, container: Int = 0) -> TTSFollowLine {
        TTSFollowLine(container: container, mid: mid, height: 20)
    }

    private func plan(
        _ planner: inout TTSFollowPlanner, _ intent: TTSScrollIntent, at mid: Double,
        in viewport: TTSScrollViewport? = nil
    ) -> Double? {
        planner.plan(intent, line: line(mid), lineMidY: mid, viewport: viewport ?? self.viewport)
    }

    // MARK: Intent policy

    func testPausedRepaintsAndAdvancesNeverScroll() {
        for cause in [TTSRepaintCause.advance, .repaint] {
            XCTAssertEqual(cause.scrollIntent(isPlaying: false, followEnabled: true), .none)
            XCTAssertEqual(cause.scrollIntent(isPlaying: false, followEnabled: false), .none)
        }
    }

    func testPlayingFollowsOnlyWhileFollowIsOn() {
        for cause in [TTSRepaintCause.advance, .repaint] {
            XCTAssertEqual(cause.scrollIntent(isPlaying: true, followEnabled: true), .follow)
            XCTAssertEqual(cause.scrollIntent(isPlaying: true, followEnabled: false), .none)
        }
    }

    func testJumpAlwaysRecenters() {
        for playing in [true, false] {
            for follow in [true, false] {
                XCTAssertEqual(TTSRepaintCause.jump.scrollIntent(isPlaying: playing, followEnabled: follow), .recenter)
            }
        }
    }

    // MARK: .none

    func testNoneNeverScrollsAndRemembersNothing() {
        var planner = TTSFollowPlanner()
        for mid in [0.0, 1400, 4000, 9000] {
            XCTAssertNil(plan(&planner, .none, at: mid))
        }
        XCTAssertNil(planner.handledLine)
        XCTAssertFalse(planner.wants(.none, line: line(4000)))
        // A paused repaint must not use up the line that playback follows next.
        XCTAssertEqual(plan(&planner, .follow, at: 4000), 3600)
    }

    // MARK: .follow

    func testFollowCentersALineOutsideTheDeadzone() {
        var planner = TTSFollowPlanner()
        XCTAssertEqual(plan(&planner, .follow, at: 1700), 1300)
        // Above the middle scrolls back up.
        XCTAssertEqual(plan(&planner, .follow, at: 1100), 700)
    }

    func testFollowSkipsLinesInsideTheDeadzone() {
        // The middle is 1400 and the deadzone reaches 96 points either side.
        for mid in [1304.0, 1400, 1496] {
            var planner = TTSFollowPlanner()
            XCTAssertNil(plan(&planner, .follow, at: mid))
            XCTAssertEqual(planner.handledLine, line(mid))
        }
        var below = TTSFollowPlanner()
        XCTAssertEqual(plan(&below, .follow, at: 1497), 1097)
        var above = TTSFollowPlanner()
        XCTAssertEqual(plan(&above, .follow, at: 1303), 903)
    }

    func testFollowScrollsOncePerLine() {
        var planner = TTSFollowPlanner()
        XCTAssertEqual(plan(&planner, .follow, at: 1700), 1300)
        // The next words arrive while the view has not moved yet, or the reader moved it.
        XCTAssertNil(plan(&planner, .follow, at: 1700))
        XCTAssertNil(plan(&planner, .follow, at: 1706))
        XCTAssertFalse(planner.wants(.follow, line: line(1694)))
        XCTAssertEqual(plan(&planner, .follow, at: 1724), 1324)
    }

    func testSameHeightOnAnotherPageIsAnotherLine() {
        var planner = TTSFollowPlanner()
        XCTAssertNotNil(planner.plan(.follow, line: line(500, container: 0), lineMidY: 1700, viewport: viewport))
        XCTAssertNotNil(planner.plan(.follow, line: line(500, container: 1), lineMidY: 2500, viewport: viewport))
    }

    func testFollowClampsAtTheTopAndBottom() {
        var top = TTSFollowPlanner()
        XCTAssertEqual(plan(&top, .follow, at: 100), 0)
        var bottom = TTSFollowPlanner()
        XCTAssertEqual(plan(&bottom, .follow, at: 5790), 5000)
    }

    func testClampedViewDoesNotScrollAgain() {
        var planner = TTSFollowPlanner()
        let atTop = TTSScrollViewport(offsetY: 0, height: 800, maxOffsetY: 5000)
        XCTAssertNil(plan(&planner, .follow, at: 40, in: atTop))
        XCTAssertNil(plan(&planner, .follow, at: 80, in: atTop))
        let atBottom = TTSScrollViewport(offsetY: 4999, height: 800, maxOffsetY: 5000)
        XCTAssertNil(plan(&planner, .follow, at: 5780, in: atBottom))
        let unscrollable = TTSScrollViewport(offsetY: 0, height: 800, maxOffsetY: 0)
        XCTAssertNil(plan(&planner, .recenter, at: 700, in: unscrollable))
    }

    // MARK: .recenter

    func testRecenterIgnoresDedupeAndDeadzone() {
        var planner = TTSFollowPlanner()
        XCTAssertNil(plan(&planner, .follow, at: 1450))
        XCTAssertEqual(plan(&planner, .recenter, at: 1450), 1050)
        XCTAssertEqual(plan(&planner, .recenter, at: 1450), 1050)
    }

    func testRecenterSkipsOnlyWhenAlreadyCentered() {
        var planner = TTSFollowPlanner()
        XCTAssertNil(plan(&planner, .recenter, at: 1402))
        XCTAssertEqual(plan(&planner, .recenter, at: 1403), 1003)
    }

    func testRecenterClamps() {
        var planner = TTSFollowPlanner()
        XCTAssertEqual(plan(&planner, .recenter, at: -50), 0)
        XCTAssertEqual(plan(&planner, .recenter, at: 8000), 5000)
    }

    func testResetForgetsTheHandledLine() {
        var planner = TTSFollowPlanner()
        XCTAssertNotNil(plan(&planner, .follow, at: 1700))
        planner.reset()
        XCTAssertNotNil(plan(&planner, .follow, at: 1700))
    }

    func testEmptyViewportDoesNothing() {
        var planner = TTSFollowPlanner()
        let empty = TTSScrollViewport(offsetY: 0, height: 0, maxOffsetY: 100)
        XCTAssertNil(plan(&planner, .recenter, at: 50, in: empty))
        XCTAssertNil(planner.handledLine)
    }

    // MARK: Axis

    func testFlippedAndUnflippedAxesAgree() {
        // 3000 points of content, an 800 point viewport, 400 points down, line 1000 down.
        let flipped = TTSScrollAxis(originY: 400, viewportHeight: 800, minOriginY: 0, maxOriginY: 2200, isFlipped: true)
        let unflipped = TTSScrollAxis(originY: 1800, viewportHeight: 800, minOriginY: 0, maxOriginY: 2200, isFlipped: false)
        for (axis, lineY) in [(flipped, 1000.0), (unflipped, 2000.0)] {
            XCTAssertEqual(axis.viewport, TTSScrollViewport(offsetY: 400, height: 800, maxOffsetY: 2200))
            XCTAssertEqual(axis.contentY(lineY), 1000)
        }
        XCTAssertEqual(flipped.originY(forOffset: 600), 600)
        XCTAssertEqual(unflipped.originY(forOffset: 600), 1600)
    }

    func testAxisHonorsNegativeOriginsFromInsets() {
        let axis = TTSScrollAxis(originY: -10, viewportHeight: 500, minOriginY: -10, maxOriginY: 636, isFlipped: true)
        XCTAssertEqual(axis.viewport, TTSScrollViewport(offsetY: 0, height: 500, maxOffsetY: 646))
        XCTAssertEqual(axis.contentY(240), 250)
        XCTAssertEqual(axis.originY(forOffset: 646), 636)
    }

    // MARK: Pending load

    func testPendingScrollKeepsAJumpThroughLaterRequests() {
        let jump = TTSPendingScroll(section: 2, intent: .recenter)
        XCTAssertEqual(jump.merging(section: 2, intent: .follow), jump)
        XCTAssertEqual(jump.merging(section: 3, intent: .follow), TTSPendingScroll(section: 3, intent: .recenter))
        XCTAssertEqual(jump.merging(section: 9, intent: .none), jump)
        let follow = TTSPendingScroll(section: 2, intent: .follow)
        XCTAssertEqual(follow.merging(section: 4, intent: .recenter), TTSPendingScroll(section: 4, intent: .recenter))
    }
}
