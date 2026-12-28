import AppKit
@testable import FluidVoice_Debug
import Foundation
import QuartzCore
import XCTest

@MainActor
final class StopToPasteLatencyTests: XCTestCase {
    func testCATransactionCompletionChainingPreservesAllThreeHandlersInOrder() {
        var order: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock { order.append("bottom_hide_cleanup") }
        CATransaction.appendCompletionBlock { order.append("notch_manager_cleanup") }
        CATransaction.appendCompletionBlock { order.append("menubar_deferred_flush") }
        let chained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if order.isEmpty {
            chained?()
        }
        XCTAssertEqual(order, ["bottom_hide_cleanup", "notch_manager_cleanup", "menubar_deferred_flush"])

        var nestedOrder: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nestedOrder.append("outer_1") }
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nestedOrder.append("inner_1") }
        CATransaction.appendCompletionBlock { nestedOrder.append("inner_2") }
        CATransaction.commit()
        CATransaction.appendCompletionBlock { nestedOrder.append("outer_2") }
        let nestedChained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if nestedOrder.isEmpty {
            nestedChained?()
        }
        XCTAssertEqual(nestedOrder, ["outer_1", "inner_1", "inner_2", "outer_2"])

        var nextTxnOrder: [String] = []
        CATransaction.begin()
        CATransaction.appendCompletionBlock { nextTxnOrder.append("second_txn") }
        let nextChained = CATransaction.completionBlock()
        CATransaction.commit()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if nextTxnOrder.isEmpty {
            nextChained?()
        }
        XCTAssertEqual(nextTxnOrder, ["second_txn"])
        XCTAssertEqual(nestedOrder.count, 4)
    }

    func testStreamPreviewFlushIfStreamedSkipsFastPathAndFlushesStreamedRemainder() async {
        var fastEvents: [String] = []
        let fastBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 60) { text in
            fastEvents.append(text)
        }
        fastBuffer.append("Fast cleaned dictation.")
        XCTAssertFalse(fastBuffer.hasPublished)
        fastBuffer.flushIfStreamed()
        await Task.yield()
        XCTAssertTrue(fastEvents.isEmpty)

        fastBuffer.flush()
        XCTAssertEqual(fastEvents, ["Fast cleaned dictation."])

        var armedEvents: [String] = []
        let armedBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 0) { text in
            armedEvents.append(text)
        }
        armedBuffer.append("Late chunk")
        XCTAssertFalse(armedBuffer.hasPublished)
        armedBuffer.flushIfStreamed()
        await Task.yield()
        await Task.yield()
        XCTAssertTrue(armedEvents.isEmpty)

        var slowEvents: [String] = []
        let slowBuffer = DictationAIStreamPreviewBuffer(minimumUpdateInterval: 60, initialUpdateDelay: 0) { text in
            slowEvents.append(text)
        }
        slowBuffer.append("Hello ")
        await Task.yield()
        XCTAssertTrue(slowBuffer.hasPublished)
        XCTAssertEqual(slowEvents, ["Hello "])
        slowBuffer.append("world.")
        slowBuffer.flushIfStreamed()
        XCTAssertEqual(slowEvents, ["Hello ", "Hello world."])
    }

    func testCohereFastModePreviewCadenceAndInternalPartialMargin() throws {
        let standard = CohereV2SpeechModelCatalog.standard
        let nano = CohereV2SpeechModelCatalog.nano
        let standardMetal = try XCTUnwrap(standard.metal)
        let nanoMetal = try XCTUnwrap(nano.metal)

        XCTAssertEqual(standard.streamingPreviewIntervalSeconds, 1.0)
        XCTAssertEqual(standard.minimumStreamingPreviewSeconds, 1.0)
        XCTAssertEqual(nano.streamingPreviewIntervalSeconds, 0.8)
        XCTAssertEqual(nano.minimumStreamingPreviewSeconds, 0.8)

        XCTAssertEqual(standardMetal.streamingPreviewIntervalSeconds, 0.45)
        XCTAssertEqual(standardMetal.minimumStreamingPreviewSeconds, 0.55)
        XCTAssertEqual(nanoMetal.streamingPreviewIntervalSeconds, 0.45)
        XCTAssertEqual(nanoMetal.minimumStreamingPreviewSeconds, 0.55)

        for descriptor in [standard, nano, standardMetal, nanoMetal] {
            XCTAssertLessThan(descriptor.streamPartialIntervalSeconds, descriptor.streamingPreviewIntervalSeconds)
            XCTAssertGreaterThanOrEqual(descriptor.streamPartialIntervalSeconds, 0.1)
        }
    }
}
