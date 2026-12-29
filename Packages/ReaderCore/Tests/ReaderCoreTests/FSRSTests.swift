import Foundation
import ReaderCore
import XCTest

final class FSRSTests: XCTestCase {
    private let baseTime: TimeInterval = 1_760_000_000

    func testInitialCardDefaultsToThreeDays() {
        let card = FSRSCard.initial(id: "n1", itemKind: .note, now: baseTime)
        XCTAssertEqual(card.id, "n1")
        XCTAssertEqual(card.itemKind, .note)
        XCTAssertEqual(card.stability, 3.17, accuracy: 0.0001)
        XCTAssertEqual(card.difficulty, 5.28, accuracy: 0.0001)
        XCTAssertEqual(card.retrievability, 1.0, accuracy: 0.0001)
        XCTAssertEqual(card.dueAt, baseTime + 3 * FSRSScheduler.daySeconds, accuracy: 0.001)
        XCTAssertFalse(card.retry)
        XCTAssertEqual(card.turn, 0)
        XCTAssertNil(card.lastGrade)
    }

    func testDay4ScheduleMatchesFSRS6Formulas() {
        let card = FSRSCard.initial(id: "d1", itemKind: .note, now: baseTime)
        let day4 = baseTime + 4 * FSRSScheduler.daySeconds

        let r = FSRSScheduler.recallProbability(elapsedDays: 4.0, stability: 3.17)
        XCTAssertGreaterThan(r, 0.85)
        XCTAssertLessThan(r, 0.90)

        let forgot = FSRSScheduler.schedule(card, grade: .forgot, now: day4, confidence: .blank)
        let hard = FSRSScheduler.schedule(card, grade: .hard, now: day4, confidence: .shaky)
        let good = FSRSScheduler.schedule(card, grade: .good, now: day4, confidence: .sure)
        let easy = FSRSScheduler.schedule(card, grade: .easy, now: day4, confidence: .sure)

        XCTAssertTrue(forgot.retry)
        XCTAssertEqual(forgot.dueAt, day4)
        XCTAssertEqual(forgot.lastConfidence, .blank)
        XCTAssertEqual(FSRSScheduler.intervalLabel(for: forgot), "This session")
        XCTAssertLessThan(forgot.stability, card.stability)

        XCTAssertFalse(good.retry)
        XCTAssertEqual(good.turn, 1)
        XCTAssertEqual(good.lastGrade, .good)
        XCTAssertGreaterThan(good.stability, hard.stability)
        XCTAssertGreaterThan(easy.stability, good.stability)
        XCTAssertGreaterThan(hard.difficulty, good.difficulty)
        XCTAssertGreaterThan(good.difficulty, easy.difficulty)

        // Exact cross-check against review.js FSRS-6 constants:
        let delta = -3.0194 * 0.0 * (10.0 - 5.28) / 9.0
        let expectedDifficulty = 0.999 * (5.28 + delta) + 0.001 * (6.4133 - exp(0.8334 * 3.0) + 1.0)
        let expectedGoodS = 3.17 * (1.0 + exp(1.8722) * (11.0 - 5.28) * pow(3.17, -0.1666) * expm1((1.0 - r) * 0.796) * 1.0)
        XCTAssertEqual(good.difficulty, expectedDifficulty, accuracy: 1e-6)
        XCTAssertEqual(good.stability, expectedGoodS, accuracy: 1e-6)
    }

    func testSameDayAndBoundsAndDefer() {
        let low = FSRSCard(
            id: "w_test",
            itemKind: .word,
            stability: 0.02,
            difficulty: 9.9,
            retrievability: 1.0,
            lastReviewedAt: baseTime,
            dueAt: baseTime,
            retry: false,
            turn: 2
        )
        let again = FSRSScheduler.schedule(low, grade: .forgot, now: baseTime + 600)
        XCTAssertGreaterThanOrEqual(again.stability, 0.01)
        XCTAssertLessThanOrEqual(again.difficulty, 10.0)

        let deferred = FSRSScheduler.deferToTomorrow(again, now: baseTime + 600)
        XCTAssertFalse(deferred.retry)
        XCTAssertEqual(deferred.dueAt, baseTime + 600 + FSRSScheduler.daySeconds)
        XCTAssertEqual(FSRSScheduler.intervalLabel(for: deferred), "Tomorrow")
    }

    func testDueCardsSortNonRetryBeforeRetriesAndOrderRetriesByLastReviewed() {
        let fresh1 = FSRSCard.initial(id: "b", itemKind: .note, now: baseTime - 5 * FSRSScheduler.daySeconds)
        let fresh2 = FSRSCard.initial(id: "a", itemKind: .note, now: baseTime - 4 * FSRSScheduler.daySeconds)
        let future = FSRSCard.initial(id: "future", itemKind: .note, now: baseTime)
        var retryEarly = FSRSCard.initial(id: "r1", itemKind: .word, now: baseTime - 5 * FSRSScheduler.daySeconds)
        retryEarly = FSRSScheduler.schedule(retryEarly, grade: .forgot, now: baseTime - 120)
        var retryLate = FSRSCard.initial(id: "r2", itemKind: .note, now: baseTime - 5 * FSRSScheduler.daySeconds)
        retryLate = FSRSScheduler.schedule(retryLate, grade: .forgot, now: baseTime - 60)

        let due = FSRSScheduler.dueCards([retryLate, future, fresh2, retryEarly, fresh1], now: baseTime)
        XCTAssertEqual(due.map(\.id), ["b", "a", "r1", "r2"])
    }

    func testJSONValueRoundTrip() {
        let original = FSRSScheduler.schedule(
            FSRSCard.initial(id: "n42", itemKind: .note, now: baseTime),
            grade: .easy,
            now: baseTime + 4 * FSRSScheduler.daySeconds,
            confidence: .sure
        )
        let encoded = original.toJSONValue()
        let decoded = FSRSCard.fromJSONValue(encoded, id: "n42", itemKind: .note)
        XCTAssertEqual(decoded, original)
        XCTAssertNil(FSRSCard.fromJSONValue(.object(["bad": .bool(true)]), id: "n42", itemKind: .note))
    }

    func testIntervalLabelsForMonthsAndDays() {
        var card = FSRSCard.initial(id: "n1", itemKind: .note, now: baseTime)
        card.dueAt = baseTime + 7 * FSRSScheduler.daySeconds
        XCTAssertEqual(FSRSScheduler.intervalLabel(for: card), "7 days")
        card.dueAt = baseTime + 90 * FSRSScheduler.daySeconds
        XCTAssertEqual(FSRSScheduler.intervalLabel(for: card), "3 months")
    }
}
