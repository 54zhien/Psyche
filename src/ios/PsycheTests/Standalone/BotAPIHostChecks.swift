//
//  BotAPIHostChecks.swift
//  Standalone checks for the pure HTTP wire layer used by the on-device Bot API
//  host (BotAPIHTTP.swift: incremental parser + response serializer).
//
//  xcrun swiftc src/ios/Agent/Bots/BotAPIHTTP.swift \
//    src/ios/PsycheTests/Standalone/BotAPIHostChecks.swift \
//    -o /tmp/psyche-bot-api-host-checks
//

import Foundation

@main
enum BotAPIHostChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        checkCompleteRequest()
        checkIncrementalDelivery()
        checkMissingAndExtraBodyBytes()
        checkMalformedRequests()
        checkLimits()
        checkSerializer()
        checkTerminalStates()

        if failures > 0 {
            print("\(failures) BotAPIHostChecks failure(s).")
            exit(1)
        }
        print("BotAPIHostChecks passed.")
    }

    // MARK: - Helpers

    static func data(_ string: String) -> Data {
        Data(string.utf8)
    }

    static func feed(_ parser: inout BotHTTPRequestParser, _ chunk: Data) -> BotHTTPParseOutcome {
        parser.append(chunk)
        return parser.nextOutcome()
    }

    // MARK: - Complete requests

    static func checkCompleteRequest() {
        var parser = BotHTTPRequestParser()
        let body = #"{"message":"hello"}"#
        let raw = "POST /hooks/api/bots/bot-1/messages?x=1 HTTP/1.1\r\n"
            + "Host: 127.0.0.1:8787\r\n"
            + "Authorization: Bearer bak_test\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "\r\n"
            + body
        let outcome = feed(&parser, data(raw))
        guard case .complete(let request) = outcome else {
            expect(false, "complete request parses: \(outcome)")
            return
        }
        expect(request.method == "POST", "method parsed")
        expect(request.target == "/hooks/api/bots/bot-1/messages?x=1", "raw target keeps query")
        expect(request.headers["host"] == "127.0.0.1:8787", "header names lowercased")
        expect(request.headers["content-length"] == "\(body.utf8.count)", "content-length kept")
        expect(request.body == data(body), "body exact")

        // HTTP/1.0 is accepted too.
        var parser10 = BotHTTPRequestParser()
        let outcome10 = feed(&parser10, data("GET /status HTTP/1.0\r\n\r\n"))
        if case .complete(let request10) = outcome10 {
            expect(request10.method == "GET" && request10.body.isEmpty, "HTTP/1.0 GET without body")
        } else {
            expect(false, "HTTP/1.0 GET parses: \(outcome10)")
        }
    }

    // MARK: - Incremental delivery

    static func checkIncrementalDelivery() {
        let body = #"{"message":"split across many TCP chunks"}"#
        let raw = "POST /hooks/api/bots/bot-1/messages HTTP/1.1\r\n"
            + "Host: test\r\n"
            + "X-Custom: one\r\n"
            + "X-Custom: two\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "\r\n"
            + body
        let bytes = Array(raw.utf8)

        // Byte-by-byte delivery: never completes early, completes exactly once.
        var parser = BotHTTPRequestParser()
        var result: BotHTTPInboundRequest?
        var completionCount = 0
        for index in bytes.indices {
            let chunk = Data([bytes[index]])
            let outcome = feed(&parser, chunk)
            switch outcome {
            case .incomplete:
                break
            case .complete(let request):
                completionCount += 1
                result = request
                expect(index == bytes.count - 1, "byte-by-byte completes on last byte")
            case .failure(let status, let message):
                expect(false, "byte-by-byte unexpected failure \(status) \(message)")
            }
        }
        expect(completionCount == 1, "byte-by-byte completes once")
        expect(result?.headers["x-custom"] == "one, two", "duplicate headers joined")
        expect(result?.body == data(body), "byte-by-byte body exact")

        // Split exactly between header terminator and body.
        let head = "POST /a HTTP/1.1\r\nContent-Length: 4\r\n\r\n"
        var splitParser = BotHTTPRequestParser()
        let first = feed(&splitParser, data(head))
        expect(first == .incomplete, "headers without body stay incomplete")
        let second = feed(&splitParser, data("ab"))
        expect(second == .incomplete, "partial body stays incomplete")
        let third = feed(&splitParser, data("cd"))
        if case .complete(let request) = third {
            expect(request.body == data("abcd"), "split body assembled")
        } else {
            expect(false, "split body completes: \(third)")
        }

        // CRLF split across chunks.
        var crlfParser = BotHTTPRequestParser()
        let part1 = feed(&crlfParser, data("GET / HTTP/1.1\r\nHost: x\r"))
        expect(part1 == .incomplete, "partial CRLF stays incomplete")
        let part2 = feed(&crlfParser, data("\n\r\n"))
        if case .complete(let request) = part2 {
            expect(request.target == "/", "CRLF split completes")
        } else {
            expect(false, "CRLF split completes: \(part2)")
        }
    }

    // MARK: - Body framing

    static func checkMissingAndExtraBodyBytes() {
        // No Content-Length: body is empty and any trailing bytes are ignored
        // (connection is closed after one response).
        var parser = BotHTTPRequestParser()
        let outcome = feed(&parser, data("GET /status HTTP/1.1\r\nHost: x\r\n\r\nignored-bytes"))
        if case .complete(let request) = outcome {
            expect(request.body.isEmpty, "no content-length means empty body")
        } else {
            expect(false, "request without content-length completes: \(outcome)")
        }

        // Content-Length: 0 completes with empty body.
        var zeroParser = BotHTTPRequestParser()
        let zero = feed(&zeroParser, data("POST /x HTTP/1.1\r\nContent-Length: 0\r\n\r\n"))
        if case .complete(let request) = zero {
            expect(request.body.isEmpty, "content-length 0 body empty")
        } else {
            expect(false, "content-length 0 completes: \(zero)")
        }

        // Duplicate identical Content-Length is accepted.
        var dupParser = BotHTTPRequestParser()
        let dup = feed(&dupParser, data("POST /x HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\nhi"))
        if case .complete(let request) = dup {
            expect(request.body == data("hi"), "duplicate identical content-length accepted")
        } else {
            expect(false, "duplicate identical content-length: \(dup)")
        }

        // Body longer than Content-Length is truncated to the declared length.
        var truncParser = BotHTTPRequestParser()
        let trunc = feed(&truncParser, data("POST /x HTTP/1.1\r\nContent-Length: 2\r\n\r\nabcdef"))
        if case .complete(let request) = trunc {
            expect(request.body == data("ab"), "body truncated to content-length")
        } else {
            expect(false, "truncated body completes: \(trunc)")
        }
    }

    // MARK: - Malformed requests

    static func checkMalformedRequests() {
        let cases: [(String, String)] = [
            ("garbage without terminator", "not an http request\r\n\r\n"),
            ("missing version", "GET /\r\n\r\n"),
            ("lowercase method", "get / HTTP/1.1\r\nHost: x\r\n\r\n"),
            ("bad version", "GET / HTTP/2.0\r\nHost: x\r\n\r\n"),
            ("relative target", "GET status HTTP/1.1\r\nHost: x\r\n\r\n"),
            ("header without colon", "GET / HTTP/1.1\r\nBadHeader\r\n\r\n"),
            ("empty header name", "GET / HTTP/1.1\r\n: value\r\n\r\n"),
            ("space in header name", "GET / HTTP/1.1\r\nBad Name: value\r\n\r\n"),
            ("negative content-length", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"),
            ("plus content-length", "POST / HTTP/1.1\r\nContent-Length: +1\r\n\r\n"),
            ("non-numeric content-length", "POST / HTTP/1.1\r\nContent-Length: 1x\r\n\r\n"),
            ("empty content-length", "POST / HTTP/1.1\r\nContent-Length: \r\n\r\n"),
            ("mismatched duplicate content-length", "POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n"),
            ("chunked transfer-encoding", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"),
            ("control character in header value", "GET / HTTP/1.1\r\nX-Bad: a\u{0001}b\r\n\r\n"),
            ("control character in target", "GET /a\u{0001}b HTTP/1.1\r\n\r\n")
        ]
        for (label, raw) in cases {
            var parser = BotHTTPRequestParser()
            let outcome = feed(&parser, data(raw))
            switch outcome {
            case .failure(let status, let message):
                expect(status == 400, "\(label) -> 400 (got \(status) \(message))")
            default:
                expect(false, "\(label) should fail with 400, got \(outcome)")
            }
        }

        // Incomplete header block without terminator is just incomplete.
        var incompleteParser = BotHTTPRequestParser()
        expect(
            feed(&incompleteParser, data("GET / HTTP/1.1\r\nHost: x\r\n")) == .incomplete,
            "header block without terminator stays incomplete"
        )

        // Tab in header value is allowed.
        var tabParser = BotHTTPRequestParser()
        let tab = feed(&tabParser, data("GET / HTTP/1.1\r\nX-Tab: a\tb\r\n\r\n"))
        if case .complete(let request) = tab {
            expect(request.headers["x-tab"] == "a\tb", "tab in header value allowed")
        } else {
            expect(false, "tab header parses: \(tab)")
        }
    }

    // MARK: - Limits

    static func checkLimits() {
        // Header block over the limit.
        var bigHeaderParser = BotHTTPRequestParser(maxHeaderBytes: 128, maxBodyBytes: 1024)
        let bigHeaderOutcome = feed(
            &bigHeaderParser,
            data("GET / HTTP/1.1\r\nX-Big: " + String(repeating: "a", count: 256) + "\r\n\r\n")
        )
        if case .failure(let status, _) = bigHeaderOutcome {
            expect(status == 431, "oversized headers -> 431, got \(status)")
        } else {
            expect(false, "oversized headers fail: \(bigHeaderOutcome)")
        }

        // Never-terminated header block also trips 431 once over the limit.
        var unterminatedParser = BotHTTPRequestParser(maxHeaderBytes: 64)
        let unterminated = feed(&unterminatedParser, data(String(repeating: "a", count: 200)))
        if case .failure(let status, _) = unterminated {
            expect(status == 431, "unterminated oversized headers -> 431, got \(status)")
        } else {
            expect(false, "unterminated oversized headers fail: \(unterminated)")
        }

        // Body over the limit is rejected before body arrives.
        var bigBodyParser = BotHTTPRequestParser(maxBodyBytes: 16)
        let bigBody = feed(&bigBodyParser, data("POST / HTTP/1.1\r\nContent-Length: 17\r\n\r\n"))
        if case .failure(let status, _) = bigBody {
            expect(status == 413, "declared body over limit -> 413, got \(status)")
        } else {
            expect(false, "declared body over limit fails: \(bigBody)")
        }

        // Body exactly at the limit is accepted.
        var exactParser = BotHTTPRequestParser(maxBodyBytes: 16)
        let exact = feed(&exactParser, data("POST / HTTP/1.1\r\nContent-Length: 16\r\n\r\n" + String(repeating: "b", count: 16)))
        if case .complete(let request) = exact {
            expect(request.body.count == 16, "body at limit accepted")
        } else {
            expect(false, "body at limit completes: \(exact)")
        }

        // Oversized content-length digits are rejected as 413.
        var hugeParser = BotHTTPRequestParser()
        let huge = feed(&hugeParser, data("POST / HTTP/1.1\r\nContent-Length: 999999999999\r\n\r\n"))
        if case .failure(let status, _) = huge {
            expect(status == 413, "huge content-length -> 413, got \(status)")
        } else {
            expect(false, "huge content-length fails: \(huge)")
        }

        // Over-long request target is 414 when the line budget is smaller.
        var targetParser = BotHTTPRequestParser(maxRequestLineBytes: 32)
        let target = feed(&targetParser, data("GET /" + String(repeating: "x", count: 64) + " HTTP/1.1\r\n\r\n"))
        if case .failure(let status, _) = target {
            expect(status == 414, "long target -> 414, got \(status)")
        } else {
            expect(false, "long target fails: \(target)")
        }

        // Default limit constants are what the host advertises.
        expect(BotHTTPLimits.maxBodyBytes == 1024 * 1024, "default body limit is 1 MB")
        expect(BotHTTPLimits.maxHeaderBytes == 32 * 1024, "default header limit is 32 KB")
        expect(BotHTTPLimits.maxHeaderCount == 64, "default header count limit")
        expect(BotHTTPLimits.readTimeout == 15, "default read timeout")
        expect(BotHTTPLimits.writeTimeout == 15, "default write timeout")
    }

    // MARK: - Response serialization

    static func checkSerializer() {
        let body = data(#"{"ok":true}"#)
        let output = BotHTTPResponseSerializer.serialize(
            status: 200,
            headers: ["X-Test": "1", "Content-Type": "application/json; charset=utf-8"],
            body: body
        )
        let text = String(decoding: output, as: UTF8.self)
        expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"), "status line 200 OK")
        expect(text.contains("\r\nContent-Type: application/json; charset=utf-8\r\n"), "content-type kept")
        expect(text.contains("\r\nX-Test: 1\r\n"), "custom header kept")
        expect(text.contains("\r\nContent-Length: \(body.count)\r\n"), "content-length matches body")
        expect(text.hasSuffix("\r\nConnection: close\r\n\r\n" + #"{"ok":true}"#), "connection close and body")
        expect(text.components(separatedBy: "\r\n\r\n").count == 2, "single header/body separator")

        // Content-Length, Connection and Transfer-Encoding from callers are ignored.
        let filtered = BotHTTPResponseSerializer.serialize(
            status: 200,
            headers: [
                "Content-Length": "999",
                "connection": "keep-alive",
                "Transfer-Encoding": "chunked"
            ],
            body: data("abc")
        )
        let filteredText = String(decoding: filtered, as: UTF8.self)
        expect(!filteredText.contains("999"), "caller content-length ignored")
        expect(!filteredText.lowercased().contains("keep-alive"), "caller connection ignored")
        expect(!filteredText.lowercased().contains("chunked"), "caller transfer-encoding ignored")
        expect(filteredText.contains("Content-Length: 3\r\n"), "computed content-length")
        expect(filteredText.contains("Connection: close\r\n"), "connection close")

        // Default content type when none supplied, and header injection is stripped.
        let sanitized = BotHTTPResponseSerializer.serialize(
            status: 400,
            headers: ["X-Evil": "a\r\nInjected: b"],
            body: data("")
        )
        let sanitizedText = String(decoding: sanitized, as: UTF8.self)
        expect(sanitizedText.contains("Content-Type: application/json; charset=utf-8\r\n"), "default content type")
        expect(!sanitizedText.contains("\r\nInjected:"), "CRLF stripped from header value")
        expect(sanitizedText.contains("Content-Length: 0\r\n"), "empty body content-length 0")

        // Error response is JSON with the message.
        let errorOutput = BotHTTPResponseSerializer.errorResponse(status: 401, message: "Unauthorized")
        let errorText = String(decoding: errorOutput, as: UTF8.self)
        expect(errorText.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"), "error status line")
        expect(errorText.contains("Content-Type: application/json; charset=utf-8\r\n"), "error content type")
        if let separator = errorOutput.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
            let errorBody = errorOutput.subdata(in: separator.upperBound..<errorOutput.endIndex)
            let object = try? JSONSerialization.jsonObject(with: errorBody) as? [String: Any]
            expect(object?["error"] as? String == "Unauthorized", "error body has error field")
        } else {
            expect(false, "error response has body separator")
        }

        expect(BotHTTPResponseSerializer.reasonPhrase(for: 413) == "Payload Too Large", "413 reason")
        expect(BotHTTPResponseSerializer.reasonPhrase(for: 431) == "Request Header Fields Too Large", "431 reason")
        expect(BotHTTPResponseSerializer.reasonPhrase(for: 408) == "Request Timeout", "408 reason")
        expect(BotHTTPResponseSerializer.reasonPhrase(for: 599) == "Response", "unknown status reason")
    }

    // MARK: - Terminal states

    static func checkTerminalStates() {
        var failureParser = BotHTTPRequestParser()
        let first = feed(&failureParser, data("garbage\r\n\r\n"))
        let second = feed(&failureParser, data("GET / HTTP/1.1\r\n\r\n"))
        guard case .failure(let firstStatus, _) = first,
              case .failure(let secondStatus, _) = second else {
            expect(false, "terminal failure repeats")
            return
        }
        expect(firstStatus == 400 && secondStatus == 400, "terminal failure stays 400")

        var completeParser = BotHTTPRequestParser()
        let completed = feed(&completeParser, data("GET / HTTP/1.1\r\n\r\n"))
        guard case .complete = completed else {
            expect(false, "first request completes")
            return
        }
        let afterComplete = completeParser.nextOutcome()
        guard case .failure(let status, _) = afterComplete else {
            expect(false, "second read after complete fails")
            return
        }
        expect(status == 400, "second read after complete is 400")
        completeParser.append(data("GET /again HTTP/1.1\r\n\r\n"))
        if case .failure(let againStatus, _) = completeParser.nextOutcome() {
            expect(againStatus == 400, "appended data after complete still fails")
        } else {
            expect(false, "appended data after complete fails")
        }
    }
}
