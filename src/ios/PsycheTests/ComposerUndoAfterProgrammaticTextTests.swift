//
//  ComposerUndoAfterProgrammaticTextTests.swift
//  Psyche
//

import XCTest
import UIKit
@testable import Psyche

@MainActor
final class ComposerUndoAfterProgrammaticTextTests: XCTestCase {

    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// A composer in a key window.
    private func makeComposer() -> PastableUITextView {
        let w = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let vc = UIViewController()
        w.rootViewController = vc
        w.makeKeyAndVisible()
        window = w
        let tv = PastableUITextView(frame: CGRect(x: 0, y: 100, width: 390, height: 120))
        vc.view.addSubview(tv)
        _ = tv.becomeFirstResponder()
        return tv
    }

    /// Let the undo manager close the current group (it groups by run-loop pass).
    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    private func type(_ s: String, into tv: PastableUITextView) {
        tv.insertText(s)
        settle()
    }

    /// Press Undo the way the keyboard's shortcut bar does; nil = no raise.
    private func undoCatchingRaise(_ tv: PastableUITextView) -> String? {
        var reason: NSString?
        let ok = PsycheCatchObjCException({
            if tv.undoManager?.canUndo == true { tv.undoManager?.undo() }
        }, &reason)
        settle()
        return ok ? nil : (reason as String? ?? "raised")
    }

    func testUndoAfterClearingPostSendDoesNotRaise() {
        let tv = makeComposer()
        type("hello world, a message long enough to send", into: tv)
        XCTAssertEqual(tv.undoManager?.canUndo, true, "test premise: typing registered an undo")

        tv.applyProgrammaticText("")
        settle()

        XCTAssertNil(undoCatchingRaise(tv))
        XCTAssertEqual(tv.text, "")
    }

    func testUndoAfterReplacingWithShorterDraftDoesNotRaise() {
        let tv = makeComposer()
        type("a long draft that the user typed in this session", into: tv)
        XCTAssertEqual(tv.undoManager?.canUndo, true, "test premise: typing registered an undo")

        tv.applyProgrammaticText("hi")
        settle()

        XCTAssertNil(undoCatchingRaise(tv))
        XCTAssertEqual(tv.text, "hi")
    }

    func testTypingAfterAProgrammaticWriteIsStillUndoable() {
        let tv = makeComposer()
        type("old text", into: tv)
        tv.applyProgrammaticText("")
        settle()

        type("new", into: tv)
        XCTAssertEqual(tv.undoManager?.canUndo, true, "Undo keeps working for text typed afterwards")
        XCTAssertNil(undoCatchingRaise(tv))
        XCTAssertEqual(tv.text, "", "undo removes only what was typed after the write")
    }
}
