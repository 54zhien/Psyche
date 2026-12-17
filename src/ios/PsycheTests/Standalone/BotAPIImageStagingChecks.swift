//
//  BotAPIImageStagingChecks.swift
//  Standalone checks for BotAPIImageStaging.
//
//  xcrun swiftc src/ios/Agent/Bots/BotAPIAuth.swift \
//    src/ios/Agent/Bots/BotAPIImageStaging.swift \
//    src/ios/PsycheTests/Standalone/BotAPIImageStagingChecks.swift \
//    -o /tmp/psyche-bot-image-staging-checks
//

import Foundation

@main
enum BotAPIImageStagingChecks {
    /// 1x1 transparent PNG, base64-encoded.
    static let pngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    static func main() {
        var failures = 0

        func expect(_ condition: Bool, _ message: String) {
            if !condition {
                failures += 1
                print("FAIL: \(message)")
            }
        }

        func expectFailure(
            _ result: Result<URL, BotAPIImageStagingError>,
            _ expected: BotAPIImageStagingError,
            _ message: String
        ) {
            switch result {
            case .success(let url):
                BotAPIImageStaging.cleanup(url)
                failures += 1
                print("FAIL: \(message) — expected \(expected), got success(\(url.lastPathComponent))")
            case .failure(let error):
                expect(error == expected, "\(message) — expected \(expected), got \(error)")
            }
        }

        let fm = FileManager.default
        let pngBytes = Data(base64Encoded: pngBase64)!
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9])
        let webpBytes = Data([0x52, 0x49, 0x46, 0x46, 0x04, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x00])
        let gifBytes = Data(Array("GIF89a".utf8) + [0x01, 0x00, 0x01, 0x00])
        let stagingDir = BotAPIImageStaging.stagingDirectoryURL
            .standardizedFileURL.resolvingSymlinksInPath().path

        // MARK: Valid payloads

        let valid = BotAPIImageInput(mimeType: "image/png", base64: pngBase64)
        switch BotAPIImageStaging.stage(valid, botId: "bot-1") {
        case .success(let url):
            expect(fm.fileExists(atPath: url.path), "valid PNG is written to disk")
            expect(url.pathExtension == "png", "PNG gets a .png extension")
            expect(url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path == stagingDir,
                   "staged PNG lives directly in the staging directory")
            expect((try? Data(contentsOf: url)) == pngBytes, "staged bytes match decoded base64")
            BotAPIImageStaging.cleanup(url)
            expect(!fm.fileExists(atPath: url.path), "cleanup deletes staged PNG")
        case .failure(let error):
            expect(false, "valid PNG should stage, got \(error)")
        }

        // Whitespace/newlines inside base64 are tolerated, MIME is case-insensitive,
        // and odd bot identifiers must not affect the path.
        let wrapped = " \n" + String(pngBase64.prefix(12)) + "\r\n"
            + String(pngBase64.dropFirst(12)) + "\t "
        let wrappedInput = BotAPIImageInput(mimeType: "  IMAGE/PNG \n", base64: String(wrapped))
        switch BotAPIImageStaging.stage(wrappedInput, botId: "weird/../bot id?*") {
        case .success(let url):
            expect(fm.fileExists(atPath: url.path), "whitespace-wrapped base64 stages")
            expect(url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path == stagingDir,
                   "odd botId does not alter staging location")
            expect((try? Data(contentsOf: url)) == pngBytes, "wrapped base64 decodes to the same bytes")
            BotAPIImageStaging.cleanup(url)
            expect(!fm.fileExists(atPath: url.path), "wrapped PNG cleaned up")
        case .failure(let error):
            expect(false, "whitespace-wrapped PNG should stage, got \(error)")
        }

        let formatCases: [(BotAPIImageInput, String)] = [
            (BotAPIImageInput(mimeType: "image/jpeg", base64: jpegBytes.base64EncodedString()), "jpg"),
            (BotAPIImageInput(mimeType: "image/jpg", base64: jpegBytes.base64EncodedString()), "jpg"),
            (BotAPIImageInput(mimeType: "image/webp", base64: webpBytes.base64EncodedString()), "webp"),
            (BotAPIImageInput(mimeType: "image/gif", base64: gifBytes.base64EncodedString()), "gif"),
        ]
        for (input, expectedExt) in formatCases {
            switch BotAPIImageStaging.stage(input, botId: "bot-format") {
            case .success(let url):
                expect(url.pathExtension == expectedExt, "\(input.mimeType) uses .\(expectedExt)")
                expect(fm.fileExists(atPath: url.path), "\(input.mimeType) file exists")
                BotAPIImageStaging.cleanup(url)
                expect(!fm.fileExists(atPath: url.path), "\(input.mimeType) cleaned up")
            case .failure(let error):
                expect(false, "\(input.mimeType) should stage, got \(error)")
            }
        }

        // MARK: Empty payloads

        expectFailure(
            BotAPIImageStaging.stage(BotAPIImageInput(mimeType: "image/png", base64: ""), botId: "bot-empty"),
            .empty,
            "empty base64"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/png", base64: " \n\t\r "),
                botId: "bot-empty"
            ),
            .empty,
            "whitespace-only base64"
        )

        // MARK: Malformed base64

        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/png", base64: "not base64!"),
                botId: "bot-bad-b64"
            ),
            .invalidBase64,
            "invalid base64 characters"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/png", base64: "iVBORw0KGgo"),
                botId: "bot-bad-b64"
            ),
            .invalidBase64,
            "unpadded/invalid base64 length"
        )

        // MARK: MIME validation

        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/svg+xml", base64: pngBase64),
                botId: "bot-mime"
            ),
            .invalidMimeType,
            "unsupported SVG MIME"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "text/plain", base64: pngBase64),
                botId: "bot-mime"
            ),
            .invalidMimeType,
            "unsupported text MIME"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/png", base64: jpegBytes.base64EncodedString()),
                botId: "bot-magic"
            ),
            .invalidMimeType,
            "PNG MIME with JPEG magic bytes"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/jpeg", base64: pngBase64),
                botId: "bot-magic"
            ),
            .invalidMimeType,
            "JPEG MIME with PNG magic bytes"
        )
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/gif", base64: Data("GIF88a".utf8).base64EncodedString()),
                botId: "bot-magic"
            ),
            .invalidMimeType,
            "bad GIF version header"
        )

        // MARK: Size limit

        var oversized = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        oversized.append(Data(count: BotAPIImageStaging.maxBytes + 1 - oversized.count))
        expect(oversized.count == BotAPIImageStaging.maxBytes + 1, "oversized fixture is maxBytes + 1")
        expectFailure(
            BotAPIImageStaging.stage(
                BotAPIImageInput(mimeType: "image/png", base64: oversized.base64EncodedString()),
                botId: "bot-large"
            ),
            .tooLarge,
            "PNG over maxBytes rejected"
        )

        // MARK: Cleanup safety

        // Missing path inside staging dir: silently ignored.
        let ghost = stagingDir.isEmpty
            ? URL(fileURLWithPath: "/nonexistent")
            : URL(fileURLWithPath: stagingDir).appendingPathComponent("missing-\(UUID().uuidString).png")
        BotAPIImageStaging.cleanup(ghost)

        // Path outside the staging dir: must not be deleted.
        let outside = fm.temporaryDirectory
            .appendingPathComponent("psyche-bot-image-outside-\(UUID().uuidString).png")
        do {
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: outside)
        } catch {
            expect(false, "failed to write outside fixture: \(error)")
        }
        BotAPIImageStaging.cleanup(outside)
        expect(fm.fileExists(atPath: outside.path), "cleanup leaves files outside staging dir untouched")
        try? fm.removeItem(at: outside)

        if failures > 0 {
            print("\(failures) BotAPIImageStagingChecks failure(s).")
            exit(1)
        }
        print("BotAPIImageStagingChecks passed.")
    }
}
