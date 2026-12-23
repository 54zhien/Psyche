import XCTest

final class ThinkingLevelTests: XCTestCase {

    func testDecodedKnownValues() {
        XCTAssertEqual(ThinkingLevel.decoded("off"), .off)
        XCTAssertEqual(ThinkingLevel.decoded("low"), .low)
        XCTAssertEqual(ThinkingLevel.decoded("medium"), .medium)
        XCTAssertEqual(ThinkingLevel.decoded("high"), .high)
        XCTAssertEqual(ThinkingLevel.decoded("xhigh"), .xhigh)
        XCTAssertEqual(ThinkingLevel.decoded("max"), .max)
        XCTAssertEqual(ThinkingLevel.decoded("ultra"), .ultra)
    }

    func testDecodedUnknownValueFallsBackToXHigh() {
        XCTAssertEqual(ThinkingLevel.decoded("some-future-level"), .xhigh)
        XCTAssertEqual(ThinkingLevel.decoded(""), .xhigh)
        XCTAssertEqual(ThinkingLevel.decoded("supermax"), .xhigh)
    }

    func testComparable() {
        XCTAssertTrue(ThinkingLevel.off < .low)
        XCTAssertTrue(ThinkingLevel.low < .medium)
        XCTAssertTrue(ThinkingLevel.medium < .high)
        XCTAssertTrue(ThinkingLevel.high < .xhigh)
        XCTAssertTrue(ThinkingLevel.xhigh < .max)
        XCTAssertTrue(ThinkingLevel.max < .ultra)
        XCTAssertFalse(ThinkingLevel.ultra < .off)
    }
    func testDirectSelectionsSurviveRetiredBindings() throws {
        let json = Data(#"""
        {"instances":[],"modelEntries":[],"defaultPrimaryGroupId":"legacy","defaultSubGroupId":"legacy",
         "visionGroupId":"legacy","agentLoopModelEntryIds":["provider/chat"],"sessionBindings":{
          "direct":{"sessionId":"direct","primarySource":{"directEntry":{"modelEntryId":"entry","compositeKey":"provider/chat"}},
                    "subModelSource":{"group":{"groupId":"legacy"}}},
          "old":{"sessionId":"old","primarySource":{"group":{"groupId":"legacy","resolvedEntryId":"old-entry"}}}
        }}
        """#.utf8)
        let config = try JSONDecoder().decode(ProviderConfig.self, from: json)
        XCTAssertNil(config.defaultPrimaryEntryId)
        XCTAssertNil(config.defaultSubEntryId)
        XCTAssertNil(config.visionEntryId)
        XCTAssertEqual(config.agentLoopModelEntryIds, ["provider/chat"])
        XCTAssertNil(config.sessionBindings["direct"]?.subModelSource)
        XCTAssertNil(config.sessionBindings["old"])
        XCTAssertEqual(config.sessionBindings["direct"]?.primarySource.preferredReference, "provider/chat")
    }

    func testSessionInferenceConfigDecodeWithUnknownLevel() throws {
        let json = """
        { "thinkingLevel": "hyper-future" }
        """.data(using: .utf8)!
        let cfg = try JSONDecoder().decode(SessionInferenceConfig.self, from: json)
        XCTAssertEqual(cfg.thinkingLevel, .xhigh)
    }
}
