import XCTest
@testable import Psyche

/// Guards the stripMarkdown underscore rules: the trailing cleanup pass must not eat underscores inside
/// identifiers (snake_case), while still stripping emphasis markers and boundary underscores.
final class VoiceTextSanitizerTests: XCTestCase {

    // MARK: - snake_case survival (the bug)

    func testSnakeCaseSurvivesUnderscoreStripping() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("call read_image_file now"),
                       "call read_image_file now")
    }

    func testCommonIdentifiersSurvive() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("tool_use max_tokens session_id"),
                       "tool_use max_tokens session_id")
    }

    // MARK: - Boundary underscores still stripped

    func testLeadingUnderscoreStripped() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("_leading"), "leading")
    }

    func testTrailingUnderscoreStripped() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("trailing_"), "trailing")
    }

    // MARK: - Emphasis stripping not loosened

    func testDoubleUnderscoreBoldStripped() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("__bold__"), "bold")
    }

    func testSingleUnderscoreItalicStripped() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("an _italic_ word"),
                       "an italic word")
    }

    func testAsteriskAndTildeMarkersStillUnconditional() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("**bold** ~~gone~~ *i*"),
                       "bold gone i")
    }

    func testInlineCodeWithSnakeCase() {
        XCTAssertEqual(VoiceTextSanitizer.sanitize("run `read_image_file` today"),
                       "run read_image_file today")
    }
}
