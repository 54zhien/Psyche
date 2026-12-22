import XCTest
@testable import Psyche

/// Locks the multi-signal admission rule against the 35 REAL correction_events captured from the
/// author's device (the dataset that motivated the redesign).
final class CorrectionAdmissionTests: XCTestCase {

    private let zh = PinyinNormalizer.shared

    /// Default sentence length generously large so a bare span is not rejected as "too global" - in
    /// production a span is one word inside a full transcript, so locality is small.
    private func judge(_ from: String, _ to: String, sentence: Int? = nil) -> CorrectionAdmission.Verdict {
        CorrectionAdmission.judge(from: from, to: to, normalizer: zh,
                                  sentenceLength: sentence ?? max(from.count, to.count, 40))
    }

    // MARK: - The four signal families (spans, as tokenPairs would emit them)

    func testChineseHomophones() {
        XCTAssertTrue(judge("审推", "闪退").isAdmitted)
        XCTAssertTrue(judge("绘画", "会话").isAdmitted)
        XCTAssertTrue(judge("LifeActivity", "LiveActivity").isAdmitted)
    }

    func testChineseEnglishPhoneticMix() {
        XCTAssertTrue(judge("cloud", "claude").isAdmitted)
        XCTAssertTrue(judge("worker", "work on").isAdmitted)
        XCTAssertTrue(judge("I worker", "I work on").isAdmitted)
    }

    func testAcronymExpansion_newlyCollected() {
        XCTAssertEqual(judge("MediaS", "Media Server"), .acronym)
        XCTAssertTrue(judge("上帝", "上").isAdmitted)
    }

    func testDigitNormalization_newlyCollected() {
        XCTAssertEqual(judge("十七", "17"), .digitNorm)
        XCTAssertEqual(judge("二V三", "v3"), .digitNorm)
    }

    // MARK: - Must stay REJECTED (no new false positives)

    func testSemanticRewritesRejected() {
        XCTAssertFalse(judge("挂载", "规则").isAdmitted)
        XCTAssertFalse(judge("secure", "SSH key").isAdmitted)
        XCTAssertFalse(judge("英雄", "Issue", sentence: 6).isAdmitted)
    }

    func testReorderRejected() {
        XCTAssertEqual(judge("最后是", "是最后"), .rejectedReorder)
    }

    func testGlobalEditRejected() {
        let v = judge("看看下一个英雄", "看看下一个Issue", sentence: 8)
        XCTAssertFalse(v.isAdmitted)
    }

    func testLocalityGuard() {
        XCTAssertTrue(judge("审推", "闪退", sentence: 20).isAdmitted)
        if case .rejectedTooGlobal = judge("审推", "闪退", sentence: 2) {
        } else {
            XCTFail("expected rejectedTooGlobal when span == whole sentence")
        }
    }

    // MARK: - Signal unit checks

    func testIsPureReorder() {
        XCTAssertTrue(CorrectionAdmission.isPureReorder("最后是", "是最后"))
        XCTAssertTrue(CorrectionAdmission.isPureReorder("abc", "cba"))
        XCTAssertFalse(CorrectionAdmission.isPureReorder("审推", "闪退")) // different chars
        XCTAssertFalse(CorrectionAdmission.isPureReorder("abc", "abc"))
    }

    func testIsAcronymRelated() {
        XCTAssertTrue(CorrectionAdmission.isAcronymRelated("medias", "mediaserver"))
        XCTAssertTrue(CorrectionAdmission.isAcronymRelated("shang", "shangdi"))
        XCTAssertFalse(CorrectionAdmission.isAcronymRelated("cat", "dog"))
        XCTAssertFalse(CorrectionAdmission.isAcronymRelated("abcd", "abce"))
        XCTAssertFalse(CorrectionAdmission.isAcronymRelated("acb", "abcd"))
    }

    func testIsDigitTermNormalization() {
        XCTAssertTrue(CorrectionAdmission.isDigitTermNormalization("十七", "17"))
        XCTAssertTrue(CorrectionAdmission.isDigitTermNormalization("二V三", "v3"))
        XCTAssertFalse(CorrectionAdmission.isDigitTermNormalization("挂载", "规则"))
        XCTAssertFalse(CorrectionAdmission.isDigitTermNormalization("17", "18"))
    }

    // MARK: - RTU→Retry stays deliberately UNCOLLECTED (per design decision)

    func testRTUNowAdmittedViaLatinPhonetic() {
        XCTAssertEqual(judge("RTU", "Retry"), .latinPhonetic)
    }

    // MARK: - Signal 4: Latin phonetic (consonant skeleton)

    func testLatinPhoneticSimilarity() {
        let f = CorrectionAdmission.isLatinPhoneticSimilar

        XCTAssertTrue(f("linux", "psyche"))

        XCTAssertFalse(f("cursor", "claude"))
        XCTAssertTrue(judge("cursor", "claude").isAdmitted)

        XCTAssertFalse(f("cat", "dog"))

        XCTAssertFalse(f("linux", "python"))
        XCTAssertFalse(f("psyche", "minutes"))
        XCTAssertFalse(f("cloud", "claude"))

        XCTAssertFalse(f("", ""))
        XCTAssertFalse(f("aeiou", "aeiou"))
    }

    func testLatinOriginGuardKeepsChineseOnThePinyinPath() {
        XCTAssertFalse(CorrectionAdmission.isLatinOrigin("挂载"))
        XCTAssertTrue(CorrectionAdmission.isLatinOrigin("linux"))
        XCTAssertTrue(CorrectionAdmission.isLatinOrigin("Media Server"))
        XCTAssertFalse(judge("挂载", "规则").isAdmitted)
    }

    func testLinuxPsycheAdmitted() {
        XCTAssertEqual(judge("linux", "psyche"), .latinPhonetic)
        XCTAssertEqual(judge("Linux", "psyche"), .latinPhonetic)
        XCTAssertEqual(judge("Linux", "Psyche"), .latinPhonetic)
    }

    // MARK: - Aggregate: collection rate over the classified real-data spans

    /// The representative admitted spans distilled from the 35 real events (deduped, one per distinct
    /// edit).
    func testRealDataAdmissionMatrix() {
        let shouldCollect: [(String, String)] = [
            ("审推", "闪退"), ("绘画", "会话"), ("LifeActivity", "LiveActivity"),
            ("cloud", "claude"), ("worker", "work on"), ("I worker", "I work on"),
            ("MediaS", "Media Server"), ("十七", "17"), ("二V三", "v3"),
            ("linux", "psyche"),
        ]
        let shouldReject: [(String, String)] = [
            ("挂载", "规则"), ("secure", "SSH key"),
            ("最后是", "是最后"),
        ]
        for (a, b) in shouldCollect {
            XCTAssertTrue(judge(a, b, sentence: 40).isAdmitted,
                          "expected COLLECT for \(a)→\(b), got \(judge(a, b, sentence: 40).reason)")
        }
        for (a, b) in shouldReject {
            XCTAssertFalse(judge(a, b, sentence: 40).isAdmitted,
                           "expected REJECT for \(a)→\(b), got \(judge(a, b, sentence: 40).reason)")
        }
    }
}
