import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class TTSFollowTests: XCTestCase {
    // 800pt viewport with no insets -> eye level is 0.38 * 800 = 304pt from viewport top.
    private let viewport = TTSScrollViewport(offsetY: 1000, height: 800, maxOffsetY: 5000)
    // 800pt viewport with 136pt floating player pill -> usable height 664pt, eye level 252.32pt.
    private let pillViewport = TTSScrollViewport(offsetY: 1000, height: 800, maxOffsetY: 5000, bottomInset: 136)

    private func line(_ mid: Double, height: Double = 20, container: Int = 0) -> TTSFollowLine {
        TTSFollowLine(container: container, mid: mid, height: height)
    }

    private func plan(
        _ planner: inout TTSFollowPlanner, _ intent: TTSScrollIntent, at mid: Double,
        height: Double = 20, in viewport: TTSScrollViewport? = nil
    ) -> Double? {
        planner.plan(intent, line: line(mid, height: height), lineMidY: mid, viewport: viewport ?? self.viewport)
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
        for mid in [0.0, 1304, 4000, 9000] {
            XCTAssertNil(plan(&planner, .none, at: mid))
        }
        XCTAssertNil(planner.handledLine)
        XCTAssertFalse(planner.wants(.none, line: line(4000)))
        // A paused repaint must not use up the line that playback follows next.
        XCTAssertEqual(plan(&planner, .follow, at: 4000)!, 4000 - 304, accuracy: 0.001)
    }

    // MARK: Eye-level anchor

    func testEyeLevelAccountsForBottomPlayerPillAndTopInset() {
        XCTAssertEqual(viewport.eyeLevelY(), 304, accuracy: 0.001)
        // Unobstructed reading height is 800 - 136 = 664; 38% is 252.32pt from top.
        XCTAssertEqual(pillViewport.eyeLevelY(), 664 * 0.38, accuracy: 0.001)

        let bothInsets = TTSScrollViewport(offsetY: 1000, height: 800, maxOffsetY: 5000, topInset: 40, bottomInset: 136)
        XCTAssertEqual(bothInsets.usableHeight, 624, accuracy: 0.001)
        XCTAssertEqual(bothInsets.eyeLevelY(), 40 + 624 * 0.38, accuracy: 0.001)
    }

    func testEyeLevelFallsBackWhenInsetsExceedHeight() {
        let tiny = TTSScrollViewport(offsetY: 0, height: 100, maxOffsetY: 500, bottomInset: 136)
        XCTAssertEqual(tiny.usableHeight, 100, accuracy: 0.001)
        XCTAssertEqual(tiny.eyeLevelY(), 38, accuracy: 0.001)
    }

    func testTallBlockDoesNotClipAboveTopEdge() {
        // A 600pt display-math block centered at 252.32pt would clip 48pt above the top edge.
        let anchor = pillViewport.eyeLevelY(lineHeight: 600)
        XCTAssertEqual(anchor, TTSFollowPlanner.minTopMargin + 300, accuracy: 0.001)
        var planner = TTSFollowPlanner()
        let target = plan(&planner, .follow, at: 2000, height: 600, in: pillViewport)
        XCTAssertEqual(target!, 2000 - (TTSFollowPlanner.minTopMargin + 300), accuracy: 0.001)
    }

    // MARK: .follow

    func testFollowTracksEveryNewLineToEyeLevelWithoutSawtoothDeadzone() {
        var planner = TTSFollowPlanner()
        // Eye level in `viewport` is offset 1000 + 304 = 1304.
        // Stepping down one 24pt line immediately glides 24pt so the line stays at eye level.
        let line1 = plan(&planner, .follow, at: 1328)
        XCTAssertEqual(line1!, 1024, accuracy: 0.001)

        let movedViewport = TTSScrollViewport(offsetY: 1024, height: 800, maxOffsetY: 5000)
        let line2 = plan(&planner, .follow, at: 1352, in: movedViewport)
        XCTAssertEqual(line2!, 1048, accuracy: 0.001)

        // A jump back up (e.g., top of column 2 in a multi-column PDF) also glides cleanly to eye level.
        let col2 = plan(&planner, .follow, at: 1100, in: movedViewport)
        XCTAssertEqual(col2!, 796, accuracy: 0.001)
    }

    func testFollowTracksToUnobstructedEyeLevelWithPlayerPill() {
        var planner = TTSFollowPlanner()
        let target = plan(&planner, .follow, at: 1500, in: pillViewport)
        XCTAssertEqual(target!, 1500 - 664 * 0.38, accuracy: 0.001)
    }

    func testFollowSkipsMovesWithinSettleTolerance() {
        var planner = TTSFollowPlanner()
        // Eye level is 1304; within ±1.5pt does not scroll.
        XCTAssertNil(plan(&planner, .follow, at: 1304))
        XCTAssertEqual(planner.handledLine, line(1304))

        var slightlyOff = TTSFollowPlanner()
        XCTAssertNil(plan(&slightlyOff, .follow, at: 1305.5))

        var outside = TTSFollowPlanner()
        XCTAssertEqual(plan(&outside, .follow, at: 1306)!, 1002, accuracy: 0.001)
    }

    func testFollowScrollsOncePerLineAndAbsorbsInlineVariance() {
        var planner = TTSFollowPlanner()
        XCTAssertEqual(plan(&planner, .follow, at: 1700)!, 1396, accuracy: 0.001)
        // Words on the same line (including slight baseline/superscript shift) never trigger a scroll.
        XCTAssertNil(plan(&planner, .follow, at: 1700))
        XCTAssertNil(plan(&planner, .follow, at: 1706))
        XCTAssertFalse(planner.wants(.follow, line: line(1694)))
        XCTAssertFalse(planner.wants(.follow, line: line(1693, height: 10))) // superscript
        // Next line 20pt down (even 1.0x tight leading) is a distinct line.
        XCTAssertTrue(planner.wants(.follow, line: line(1720, height: 20)))
        XCTAssertEqual(plan(&planner, .follow, at: 1724)!, 1420, accuracy: 0.001)
    }

    func testTallHeadingAndAdjacentBodyLineAreDistinctLines() {
        let heading = line(130, height: 60) // 100...160
        let body = line(170, height: 20)    // 160...180
        XCTAssertFalse(heading.isSameLine(as: body))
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
        // Lines above eye level at top of document stay calmly at offset 0 until reaching eye level.
        XCTAssertNil(plan(&planner, .follow, at: 40, in: atTop))
        XCTAssertNil(plan(&planner, .follow, at: 120, in: atTop))
        XCTAssertNil(plan(&planner, .follow, at: 280, in: atTop))
        // Once a line crosses past eye level (304pt), smooth eye-level tracking engages.
        XCTAssertEqual(plan(&planner, .follow, at: 328, in: atTop)!, 24, accuracy: 0.001)

        let atBottom = TTSScrollViewport(offsetY: 4999, height: 800, maxOffsetY: 5000)
        XCTAssertNil(plan(&planner, .follow, at: 5780, in: atBottom))
        let unscrollable = TTSScrollViewport(offsetY: 0, height: 800, maxOffsetY: 0)
        XCTAssertNil(plan(&planner, .recenter, at: 700, in: unscrollable))
    }

    // MARK: .recenter

    func testRecenterIgnoresDedupe() {
        var planner = TTSFollowPlanner()
        XCTAssertEqual(plan(&planner, .follow, at: 1450)!, 1146, accuracy: 0.001)
        XCTAssertNil(plan(&planner, .follow, at: 1450))
        XCTAssertEqual(plan(&planner, .recenter, at: 1450)!, 1146, accuracy: 0.001)
        XCTAssertEqual(plan(&planner, .recenter, at: 1450)!, 1146, accuracy: 0.001)
    }

    func testRecenterSkipsOnlyWhenAlreadyAtEyeLevel() {
        var planner = TTSFollowPlanner()
        XCTAssertNil(plan(&planner, .recenter, at: 1305.5))
        XCTAssertEqual(plan(&planner, .recenter, at: 1306)!, 1002, accuracy: 0.001)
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
        let flipped = TTSScrollAxis(
            originY: 400, viewportHeight: 800, minOriginY: 0, maxOriginY: 2200,
            isFlipped: true, topInset: 10, bottomInset: 136
        )
        let unflipped = TTSScrollAxis(
            originY: 1800, viewportHeight: 800, minOriginY: 0, maxOriginY: 2200,
            isFlipped: false, topInset: 10, bottomInset: 136
        )
        let expected = TTSScrollViewport(offsetY: 400, height: 800, maxOffsetY: 2200, topInset: 10, bottomInset: 136)
        for (axis, lineY) in [(flipped, 1000.0), (unflipped, 2000.0)] {
            XCTAssertEqual(axis.viewport, expected)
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

    // MARK: Spring physics

    func testSpringConvergesMonotonicallyWithZeroOvershoot() {
        var spring = TTSScrollSpring()
        spring.start(from: 1000, to: 1024, omega: TTSScrollSpring.followOmega)
        var previous = 1000.0
        var frames = 0
        while spring.isActive && frames < 120 {
            let pos = spring.step(dt: 1.0 / 60.0)
            XCTAssertGreaterThanOrEqual(pos, previous, "Spring must not move backwards")
            XCTAssertLessThanOrEqual(pos, 1024.0 + 1e-9, "Critically damped spring must never overshoot")
            previous = pos
            frames += 1
        }
        XCTAssertFalse(spring.isActive, "1-line glide should settle well within 2 seconds")
        XCTAssertEqual(spring.position, 1024.0)
        XCTAssertEqual(spring.velocity, 0.0)
        // Should settle gently in ~0.35s–0.65s (21–39 frames at 60Hz).
        XCTAssertGreaterThan(frames, 12)
        XCTAssertLessThan(frames, 45)
    }

    func testSpringWorksInNegativeDirectionWithZeroOvershoot() {
        var spring = TTSScrollSpring()
        spring.start(from: 1500, to: 1200, omega: TTSScrollSpring.recenterOmega)
        var previous = 1500.0
        var frames = 0
        while spring.isActive && frames < 120 {
            let pos = spring.step(dt: 1.0 / 60.0)
            XCTAssertLessThanOrEqual(pos, previous)
            XCTAssertGreaterThanOrEqual(pos, 1200.0 - 1e-9)
            previous = pos
            frames += 1
        }
        XCTAssertFalse(spring.isActive)
        XCTAssertEqual(spring.position, 1200.0)
    }

    func testSpringRetargetInSameDirectionPreservesVelocity() {
        var spring = TTSScrollSpring()
        spring.start(from: 1000, to: 1024, omega: TTSScrollSpring.followOmega)
        for _ in 0..<6 { spring.step(dt: 1.0 / 60.0) }
        let velBefore = spring.velocity
        let posBefore = spring.position
        XCTAssertGreaterThan(velBefore, 40)

        // Rapid next line arrives mid-glide (e.g. 2.5x playback or short line).
        spring.retarget(to: 1048, omega: TTSScrollSpring.followOmega)
        XCTAssertEqual(spring.position, posBefore)
        XCTAssertEqual(spring.velocity, velBefore, "Same-direction retarget must preserve velocity")

        let nextPos = spring.step(dt: 1.0 / 60.0)
        XCTAssertGreaterThan(nextPos, posBefore)
    }

    func testSpringRetargetReversingDirectionZeroesVelocityToAvoidWrongWayDrift() {
        var spring = TTSScrollSpring()
        spring.start(from: 1000, to: 1200, omega: TTSScrollSpring.followOmega)
        for _ in 0..<6 { spring.step(dt: 1.0 / 60.0) }
        XCTAssertGreaterThan(spring.velocity, 0)
        let posBefore = spring.position

        // Jump upward (e.g., column wrap or skip-back).
        spring.retarget(to: 900, omega: TTSScrollSpring.recenterOmega)
        XCTAssertEqual(spring.velocity, 0)
        let nextPos = spring.step(dt: 1.0 / 60.0)
        XCTAssertLessThan(nextPos, posBefore)
    }

    func testSpringHandlesFrameDropWithoutOvershooting() {
        var spring = TTSScrollSpring()
        spring.start(from: 0, to: 100, omega: TTSScrollSpring.followOmega)
        let pos = spring.step(dt: 5.0)
        XCTAssertGreaterThan(pos, 0)
        XCTAssertLessThanOrEqual(pos, 100)
    }

    func testSpringSnapThresholdSkipsHugeMultiPageJumps() {
        XCTAssertTrue(TTSScrollSpring.shouldAnimate(from: 1000, to: 1024, viewportHeight: 800))
        XCTAssertTrue(TTSScrollSpring.shouldAnimate(from: 1000, to: 2500, viewportHeight: 800))
        XCTAssertFalse(TTSScrollSpring.shouldAnimate(from: 1000, to: 5000, viewportHeight: 800))
        // Small viewport still allows at least `minAnimatedJumpFloor`.
        XCTAssertTrue(TTSScrollSpring.shouldAnimate(from: 0, to: 1500, viewportHeight: 400))
        XCTAssertFalse(TTSScrollSpring.shouldAnimate(from: 0, to: 1700, viewportHeight: 400))
    }

    func testSpringStopHaltsImmediately() {
        var spring = TTSScrollSpring()
        spring.start(from: 0, to: 200, omega: TTSScrollSpring.followOmega)
        let mid = spring.step(dt: 1.0 / 60.0)
        spring.stop()
        XCTAssertFalse(spring.isActive)
        XCTAssertEqual(spring.velocity, 0)
        XCTAssertEqual(spring.step(dt: 1.0 / 60.0), mid)
    }
}
