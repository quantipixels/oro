import OroCore
import XCTest

final class DictationMachineTests: XCTestCase {
    private var machine = DictationMachine(model: .ready)

    private func send(_ event: DictationMachine.Event) -> [DictationMachine.Effect] {
        machine.handle(event)
    }

    private let down = DictationMachine.Event.keyDown(micAllowed: true)

    // MARK: Another microphone

    func testAMicrophoneThatTakesOverBeforeThePressCountsIsSaidOnceItDoes() {
        _ = send(down)
        XCTAssertEqual(send(.microphoneSwitched(1, "Built-in")), [], "the press may still not count")
        let started = send(.pressed(toggle: false, micAllowed: true))
        XCTAssertEqual(started.last, .showSwitched("Built-in"))
        XCTAssertTrue(started.dropLast().contains(.showListening))
        XCTAssertEqual(send(.microphoneSwitched(1, "USB")), [.showSwitched("USB")])
        _ = send(.released(hold: true))
        XCTAssertEqual(send(.microphoneSwitched(1, "Built-in")), [], "no longer listening")
    }

    func testAMicrophoneThatTookOverForADroppedPressIsNotSaidForTheNext() {
        _ = send(down)
        _ = send(.microphoneSwitched(1, "Built-in"))
        _ = send(.keyAbandoned)
        _ = send(.microphoneSwitched(1, "Built-in"))
        _ = send(down)
        XCTAssertFalse(send(.pressed(toggle: false, micAllowed: true)).contains(.showSwitched("Built-in")))
    }
    private let press = DictationMachine.Event.pressed(toggle: false, micAllowed: true)
    private let toggle = DictationMachine.Event.pressed(toggle: true, micAllowed: true)
    private let release = DictationMachine.Event.released(hold: true)

    /// The box take `id` started in has been read.
    private func found(_ id: TakeID) {
        _ = send(.targetRead(id, editable: true))
    }

    /// Holds the key and lets go, leaving take `id` in its tail.
    private func dictate(_ id: TakeID) {
        _ = send(down)
        _ = send(press)
        XCTAssertEqual(machine.listening, id)
        found(id)
        _ = send(release)
    }

    /// Ends the tail of take `id` and hands it to transcription.
    private func close(_ id: TakeID) {
        XCTAssertEqual(send(.tailElapsed(id)), [.finishTail(id)])
        XCTAssertEqual(send(.microphoneClosed(id)), [.transcribe(id)])
    }

    // MARK: Key-down capture

    func testKeepHandsOverTheTakeHeardSinceKeyDownAndLeavesTheMicrophoneOpen() {
        XCTAssertEqual(send(down), [.create(1), .openMicrophone(1)])
        XCTAssertFalse(machine.isListening)
        // Take 1 is kept: no second open, no close and no drop.
        XCTAssertEqual(send(press), [.stopWaitingForClick, .readTarget(1), .showListening, .startCues(1)])
        XCTAssertEqual(machine.listening, 1)
        XCTAssertEqual(send(.keyAbandoned), [])
    }

    func testTapAbandonedClosesTheMicrophoneAndDropsTheTake() {
        _ = send(down)
        XCTAssertEqual(send(.keyAbandoned), [.closeMicrophone, .drop(1)])
        XCTAssertFalse(machine.isBusy)
        // Nothing is left to keep: a press now opens the microphone for a new take.
        XCTAssertEqual(send(press), [.stopWaitingForClick, .create(2), .readTarget(2), .showListening, .openMicrophone(2), .startCues(2)])
    }

    func testAbandonWithNothingCapturedDoesNotTouchTheMicrophone() {
        XCTAssertEqual(send(.keyAbandoned), [])
    }

    func testKeyDownTwiceKeepsTheFirstTake() {
        _ = send(down)
        XCTAssertEqual(send(down), [])
        XCTAssertEqual(send(.keyAbandoned), [.closeMicrophone, .drop(1)])
    }

    func testAMicrophoneThatWontStartDuringTheCaptureCapturesNothing() {
        _ = send(down)
        XCTAssertEqual(send(.microphoneFailed(1)), [.closeMicrophone, .drop(1)])
        XCTAssertEqual(send(.keyAbandoned), [])
        XCTAssertTrue(send(press).contains(.openMicrophone(2)))
    }

    func testAfterAbandonANewKeyDownStartsAgain() {
        _ = send(down)
        _ = send(.keyAbandoned)
        XCTAssertEqual(send(down), [.create(2), .openMicrophone(2)])
        XCTAssertFalse(send(press).contains(.openMicrophone(2)))
        XCTAssertEqual(machine.listening, 2)
    }

    // MARK: Messages the pill must not lose

    /// Take 1 is being written, and `request` says whether the click request was still up when clicked.
    private func clickWhileWriting() {
        dictate(1)
        close(1)
        _ = send(.pasteEnded(.kept("No"), text: "old"))
        XCTAssertEqual(send(.lateClickPasting(requestShown: true)), [.showPill(.writing)])
    }

    func testALateClickPasteEndingLeavesANewerMessageUp() {
        clickWhileWriting()
        XCTAssertEqual(send(press), [.stopWaitingForClick, .create(2), .readTarget(2), .showListening, .openMicrophone(2), .startCues(2)])
        XCTAssertEqual(send(.microphoneFailed(2)).contains(.flash(.microphoneUnavailable)), true)
        XCTAssertEqual(send(.pasteEnded(.pasted, text: nil)), [], "the failure stays up")
        XCTAssertEqual(send(.pillFreed), [.showPill(.writing)])
    }

    func testALateClickPasteWithNothingElseEndingLeavesANewerFailureUp() {
        _ = send(.lateClickPasting(requestShown: true))
        _ = send(press)
        _ = send(.microphoneFailed(1))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: nil)), [])
    }

    /// It says where the text is, so it is shown late rather than never.
    func testALateClickPasteThatFailedWaitsForTheNewerMessage() {
        for newer in [[press, .microphoneFailed(1)], [.messageShown]] {
            machine = DictationMachine(model: .ready)
            _ = send(.lateClickPasting(requestShown: true))
            for event in newer { _ = send(event) }
            XCTAssertEqual(send(.pasteEnded(.kept("On the clipboard"), text: nil)), [], "the newer message stays up")
            XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.kept("On the clipboard"))])
            XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)], "said once")
        }
    }

    func testAHeldPasteFailureGivesWayToANewerOne() {
        _ = send(.lateClickPasting(requestShown: true))
        _ = send(.messageShown)
        _ = send(.pasteEnded(.kept("Old"), text: nil))
        XCTAssertEqual(send(.pasteEnded(.kept("New"), text: "new")), [.keepForClick("new", .kept("New"))])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    func testAHeldPasteFailureIsDroppedOnceNewerTextIsOnTheClipboard() {
        machine = DictationMachine(model: .ready)
        _ = send(.lateClickPasting(requestShown: true))
        _ = send(.messageShown)
        _ = send(.pasteEnded(.kept("Old"), text: nil))
        _ = send(press)  // the newer paste ends while the next take is being spoken
        XCTAssertEqual(send(.pasteEnded(.sent("New"), text: "new")), [])
        XCTAssertFalse(send(.shortcut(hold: true)).contains(.flash(.kept("Old"))))
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    func testALateClickPasteDoesNotCoverTheHotkeyPrompt() {
        for (outcome, after) in [(PasteOutcome.kept("No"), [.showPill(.hidden), .flash(.kept("No"))]),
                                 (.pasted, [.showPill(.hidden)])] as [(PasteOutcome, [DictationMachine.Effect])] {
            _ = send(.lateClickPasting(requestShown: true))
            XCTAssertEqual(machine.handle(.pasteEnded(outcome, text: nil), pillAsking: true), [])
            XCTAssertEqual(send(.pillFreed), after)
        }
    }

    func testAHeldMessageWaitsForALateClickPaste() {
        _ = send(.lateClickPasting(requestShown: true))
        XCTAssertEqual(send(.downloadFailed), [], "Pasted would cover it")
        XCTAssertEqual(send(.pasteEnded(.pasted, text: nil)), [.flash(.pasted)])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.downloadFailed)])
    }

    func testALoadStartingDuringALateClickPasteShowsOnThePill() {
        machine = DictationMachine(model: .ready)
        dictate(1)
        _ = send(.model(.failed))
        _ = send(.microphoneClosed(1))  // not handed over: held, with no model coming
        _ = send(.pasteEnded(.kept("No"), text: "old"))
        _ = send(.lateClickPasting(requestShown: true))
        XCTAssertTrue(send(.model(.loading)).contains(.showPill(.loading)), "Escape can cancel it now, so the pill says so")
    }

    func testTheShellsOwnMessageIsNotReplacedByALoadOrAHeldMessage() {
        machine = DictationMachine(model: .loading)
        dictate(1)
        _ = send(.microphoneClosed(1))
        _ = send(.messageShown)
        XCTAssertFalse(send(.model(.failed)).contains(.showPill(.keeping)))
        XCTAssertEqual(send(.downloadFailed), [])
    }

    // MARK: Dictating

    func testHoldReleaseTailTextPaste() {
        _ = send(down)
        _ = send(press)
        found(1)
        XCTAssertEqual(send(release), [.markReleased(1), .restoreSound, .showWriting, .startTail(1)])
        XCTAssertFalse(machine.isListening)
        XCTAssertTrue(machine.isBusy)
        close(1)
        XCTAssertEqual(send(.transcribed(1, .text("hi"))), [.paste(1, "hi"), .remember("hi"), .drop(1)])
        XCTAssertFalse(machine.isBusy)
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "hi")), [.flash(.pasted)])
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: "hi")), [.keepForClick("hi", .kept("No"))])
        _ = send(.lateClickPasting(requestShown: true))
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: nil)), [.flash(.kept("No"))])  // after a late click
    }

    func testToggle() {
        XCTAssertEqual(send(toggle), [.stopWaitingForClick, .create(1), .readTarget(1), .showListening, .openMicrophone(1), .startCues(1)])
        XCTAssertEqual(send(.released(hold: false)), [])
        XCTAssertEqual(send(.shortcut(hold: false)), [])
        XCTAssertEqual(send(down), [])
        XCTAssertEqual(send(toggle), [.markReleased(1), .restoreSound, .showWriting, .startTail(1)])
    }

    func testAPressWhileListeningInHoldModeDoesNothing() {
        _ = send(press)
        XCTAssertEqual(send(press), [])
    }

    func testMicrophoneNotAllowed() {
        XCTAssertEqual(send(.keyDown(micAllowed: false)), [])
        let denied = DictationMachine.Event.pressed(toggle: false, micAllowed: false)
        XCTAssertEqual(send(denied), [.stopWaitingForClick, .flash(.microphoneNotAllowed), .openPermissionsSettings])
        _ = send(down)  // permission taken away during the hold delay
        XCTAssertEqual(send(denied), [.stopWaitingForClick, .closeMicrophone, .drop(1), .flash(.microphoneNotAllowed), .openPermissionsSettings])
        XCTAssertFalse(machine.isBusy)
    }

    func testMicrophoneFailureWhileListening() {
        _ = send(press)
        XCTAssertEqual(send(.microphoneFailed(1)), [.restoreSound, .showIdle, .flash(.microphoneUnavailable), .drop(1)])
        XCTAssertFalse(machine.isBusy)
        XCTAssertEqual(send(release), [])
    }

    func testModifierTurnedIntoAShortcut() {
        _ = send(press)
        XCTAssertEqual(send(.shortcut(hold: true)), [.restoreSound, .closeMicrophone, .showIdle, .showPill(.hidden), .drop(1)])
        XCTAssertFalse(machine.isBusy)
    }

    func testNewTakeDuringTheTail() {
        dictate(1)
        XCTAssertEqual(send(down), [.finishTail(1), .create(2), .openMicrophone(2)])
        XCTAssertEqual(send(.tailElapsed(1)), [])
        XCTAssertEqual(send(press), [.stopWaitingForClick, .readTarget(2), .showListening, .startCues(2)])
    }

    func testAPressWithNoKeyDownDuringTheTailEndsItFirst() {
        dictate(1)
        XCTAssertEqual(send(press), [.stopWaitingForClick, .finishTail(1), .create(2), .readTarget(2), .showListening,
                                     .openMicrophone(2), .startCues(2)])
    }

    func testANewTakeWhileAnOlderOneIsStillBeingWritten() {
        dictate(1)
        close(1)
        dictate(2)
        close(2)
        _ = send(press)
        XCTAssertEqual(send(.transcribed(2, .text("b"))), [])  // waits for the take spoken before it
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [.paste(1, "a"), .remember("a"), .drop(1),
                                                           .paste(2, "b"), .remember("b"), .drop(2)])
        XCTAssertEqual(machine.listening, 3)
    }

    // MARK: Spoken order

    /// Takes 1 and 2 are both being written.
    private func dictateTwo() {
        for id in 1...2 {
            dictate(id)
            close(id)
        }
    }

    func testAHeldTakeIsPastedOnceTheOneBeforeItIsSilentOrFails() {
        for first in [DictationMachine.Transcript.silence, .failed] {
            machine = DictationMachine(model: .ready)
            dictateTwo()
            XCTAssertEqual(send(.transcribed(2, .text("b"))), [])
            XCTAssertEqual(send(.transcribed(2, .text("again"))), [])
            XCTAssertEqual(send(.transcribed(1, first)), [.drop(1), .paste(2, "b"), .remember("b"), .drop(2)])
            XCTAssertFalse(machine.isBusy)
        }
    }

    func testACancelledTakeHoldsNobodyUp() {
        dictate(1)
        close(1)
        _ = send(.escape)
        dictate(2)
        close(2)
        XCTAssertEqual(send(.transcribed(2, .text("b"))), [.paste(2, "b"), .remember("b"), .drop(2)])
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [.drop(1)])
    }

    func testEscapeCancelsAHeldTake() {
        dictateTwo()
        _ = send(.transcribed(2, .text("b")))
        XCTAssertEqual(send(.escape), [.drop(2)])
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [.paste(1, "a"), .remember("a"), .drop(1)])
        XCTAssertFalse(machine.isBusy)
    }

    // MARK: The box a take started in

    /// Presses and releases take 1 without any answer about its box, then writes it.
    private func writeBeforeTheBoxIsRead() -> [DictationMachine.Effect] {
        _ = send(press)
        _ = send(release)
        close(1)
        return send(.transcribed(1, .text("hi")))
    }

    func testTextIsNotPastedBeforeTheBoxIsRead() {
        let effects = writeBeforeTheBoxIsRead()
        XCTAssertFalse(effects.contains(.paste(1, "hi")), "\(effects)")
        XCTAssertTrue(machine.isBusy)
    }

    func testTextIsPastedWhenTheBoxAnswers() {
        XCTAssertEqual(writeBeforeTheBoxIsRead(), [.awaitTarget(1)])
        XCTAssertEqual(send(.targetRead(1, editable: false)), [.paste(1, "hi"), .remember("hi"), .drop(1)])
        XCTAssertEqual(send(.targetWaitElapsed(1)), [])
    }

    func testTextIsPastedWhenTheWaitForTheBoxEnds() {
        _ = writeBeforeTheBoxIsRead()
        XCTAssertEqual(send(.targetWaitElapsed(1)), [.paste(1, "hi"), .remember("hi"), .drop(1)])
        XCTAssertEqual(send(.targetRead(1, editable: true)), [])
    }

    func testTheWaitForTheBoxStartsOnlyWhenItIsTheTakesTurn() {
        dictate(1)
        close(1)
        _ = send(press)
        _ = send(release)
        close(2)
        XCTAssertEqual(send(.transcribed(2, .text("b"))), [])
        XCTAssertEqual(send(.targetWaitElapsed(2)), [])
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [.paste(1, "a"), .remember("a"), .drop(1), .awaitTarget(2)])
    }

    func testABoxThatTakesNoTextIsReadAgainWhileListening() {
        _ = send(press)
        XCTAssertEqual(send(.targetRead(1, editable: false)), [.retryTarget(1)])
        XCTAssertEqual(send(.targetRetryDue(1)), [.readTarget(1)])
        _ = send(release)
        close(1)
        XCTAssertEqual(send(.transcribed(1, .text("hi"))), [.awaitTarget(1)])  // the second read is still out
        XCTAssertEqual(send(.targetRead(1, editable: false)).first, .paste(1, "hi"))
    }

    func testATakeReleasedBeforeTheSecondReadKeepsRetryAliveWhileTranscribing() {
        _ = send(press)
        _ = send(.targetRead(1, editable: false))
        _ = send(release)
        XCTAssertEqual(send(.targetRetryDue(1)), [.readTarget(1)])
        close(1)
        XCTAssertEqual(send(.transcribed(1, .text("hi"))), [.awaitTarget(1)])
        XCTAssertEqual(send(.targetRead(1, editable: true)).first, .paste(1, "hi"))
    }

    func testChromiumRetryWhenTranscriptionFinishesFirstDeliversImmediately() {
        _ = send(press)
        XCTAssertEqual(send(.targetRead(1, editable: false)), [.retryTarget(1)])
        _ = send(release)
        close(1)
        XCTAssertEqual(send(.transcribed(1, .text("hi"))), [.awaitTarget(1)])
        XCTAssertEqual(send(.targetRetryDue(1)), [.paste(1, "hi"), .remember("hi"), .drop(1)])
    }

    // MARK: Older takes and the pill

    /// Take 1 is being written and take 2 is listening, or also being written.
    private func dictateOverAnOlderTake(listening: Bool) {
        dictate(1)
        close(1)
        _ = send(press)
        found(2)
        if !listening {
            _ = send(release)
            close(2)
        }
    }

    func testAnOlderTakesSilenceAndPastedAreNotShownOverANewerOne() {
        for listening in [true, false] {
            machine = DictationMachine(model: .ready)
            dictateOverAnOlderTake(listening: listening)
            XCTAssertEqual(send(.transcribed(1, .silence)), [.drop(1)], "listening \(listening)")
            XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [], "listening \(listening)")
        }
    }

    func testAnUncheckedPasteEndsAsAPastedOneDoes() {
        dictate(1)
        close(1)
        _ = send(.transcribed(1, .text("a")))
        XCTAssertEqual(send(.pasteEnded(.sent("Sent"), text: "a")), [.flash(.sent("Sent"))])
        _ = send(.lateClickPasting(requestShown: true))
        XCTAssertEqual(send(.pasteEnded(.sent("Sent"), text: nil)), [.flash(.sent("Sent"))])  // after a late click
    }

    func testAnUncheckedPasteIsNotShownOverANewerTake() {
        for listening in [true, false] {
            machine = DictationMachine(model: .ready)
            dictateOverAnOlderTake(listening: listening)
            _ = send(.transcribed(1, .text("a")))
            XCTAssertEqual(send(.pasteEnded(.sent("Sent"), text: "a")), [], "listening \(listening)")
            // A late click's paste gives the takes their pill back.
            XCTAssertEqual(send(.pasteEnded(.sent("Sent"), text: nil)), listening ? [] : [.showPill(.writing)], "listening \(listening)")
        }
    }

    func testAnOlderTakesFailureIsShownInPlaceOfPasted() {
        dictateOverAnOlderTake(listening: false)
        XCTAssertEqual(send(.transcribed(1, .failed)), [.drop(1)])
        _ = send(.transcribed(2, .text("b")))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "b")), [.flash(.earlierWriteFailed(several: false))])
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "b")), [.flash(.pasted)])
    }

    func testAnOlderTakesFailureIsShownWhenTheNewerOneEndsWithNothingToPaste() {
        for end in [DictationMachine.Event.escape, .transcribed(2, .silence)] {
            machine = DictationMachine(model: .ready)
            dictateOverAnOlderTake(listening: false)
            _ = send(.transcribed(1, .failed))
            XCTAssertEqual(send(end).first, .flash(.earlierWriteFailed(several: false)), "\(end)")
        }
        machine = DictationMachine(model: .ready)
        dictateOverAnOlderTake(listening: true)
        _ = send(.transcribed(1, .failed))
        XCTAssertEqual(send(.shortcut(hold: true)).last, .flash(.earlierWriteFailed(several: false)))
    }

    func testANewerTakesFailureWaitsForTheOlderOneAndReplacesItsPasted() {
        dictateTwo()
        XCTAssertEqual(send(.transcribed(2, .failed)), [.drop(2)])
        _ = send(.transcribed(1, .text("a")))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [.flash(.writeFailed)])
    }

    func testAFailureNotYetShownOutlivesALaterTake() {
        // Take 2 is kept for a click, or its paste hasn't ended, when take 3 starts.
        for paste in [PasteOutcome.kept("No"), nil] {
            machine = DictationMachine(model: .ready)
            dictateOverAnOlderTake(listening: false)
            _ = send(.transcribed(1, .failed))
            _ = send(.transcribed(2, .text("b")))
            if let paste { _ = send(.pasteEnded(paste, text: "b")) }
            dictate(3)
            close(3)
            _ = send(.transcribed(3, .text("c")))
            if paste == nil { XCTAssertEqual(send(.pasteEnded(.pasted, text: "b")), [.flash(.pasted)]) }
            XCTAssertEqual(send(.pasteEnded(.pasted, text: "c")), [.flash(.earlierWriteFailed(several: false))], "\(String(describing: paste))")
        }
    }

    func testAFailureIsShownAfterALaterTakeLosesItsMicrophone() {
        dictateOverAnOlderTake(listening: true)
        _ = send(.transcribed(1, .failed))
        XCTAssertEqual(send(.microphoneFailed(2)).suffix(2), [.flash(.microphoneUnavailable), .drop(2)])
        XCTAssertEqual(send(.pillFreed).last, .flash(.earlierWriteFailed(several: false)))
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    func testAFailureDoesNotCoverTheClickMessage() {
        dictateOverAnOlderTake(listening: false)
        _ = send(.transcribed(1, .failed))
        _ = send(.transcribed(2, .text("b")))
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: "b")), [.keepForClick("b", .kept("No"))])
        XCTAssertEqual(machine.handle(.pillFreed, pillAsking: true), [.showPill(.hidden)])
        XCTAssertEqual(send(.pillFreed).last, .flash(.earlierWriteFailed(several: false)))
    }

    func testAFailureWaitsForAPasteThatHasNotEnded() {
        dictate(1)
        close(1)
        _ = send(.transcribed(1, .text("a")))
        dictate(2)
        close(2)
        XCTAssertEqual(send(.transcribed(2, .failed)), [.drop(2)])
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [.flash(.writeFailed)])
    }

    /// Takes 1, 2 and 3 are all being written.
    private func dictateThree() {
        for id in 1...3 {
            dictate(id)
            close(id)
        }
    }

    func testTheLatestTakesFailureIsToldFirstAndAnOlderOneAfterIt() {
        dictateThree()
        _ = send(.transcribed(1, .failed))
        _ = send(.transcribed(2, .text("b")))
        _ = send(.pasteEnded(.pasted, text: "b"))
        XCTAssertEqual(send(.transcribed(3, .failed)), [.flash(.writeFailed), .drop(3)])
        XCTAssertEqual(send(.pillFreed).last, .flash(.earlierWriteFailed(several: false)))
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    func testSeveralOlderFailuresShareOnePluralMessage() {
        dictateThree()
        _ = send(.transcribed(1, .failed))
        _ = send(.transcribed(2, .failed))
        _ = send(.transcribed(3, .text("c")))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "c")), [.flash(.earlierWriteFailed(several: true))])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    // MARK: Without a model

    /// Speaks take `id` and closes its microphone while there is no model to write it.
    private func dictateWaiting(_ id: TakeID) {
        dictate(id)
        XCTAssertEqual(send(.tailElapsed(id)), [.finishTail(id)])
        XCTAssertEqual(send(.microphoneClosed(id)).filter { $0 == .transcribe(id) }, [])
    }

    func testTakesSpokenWhileTheModelLoadsAreWrittenInOrderOnceItIsReady() {
        machine = DictationMachine()  // as at launch
        XCTAssertEqual(send(down), [.create(1), .openMicrophone(1)])
        _ = send(press)
        found(1)
        XCTAssertEqual(send(release), [.markReleased(1), .restoreSound, .showLoading, .startTail(1)])
        _ = send(.tailElapsed(1))
        XCTAssertEqual(send(.microphoneClosed(1)), [])
        dictateWaiting(2)
        XCTAssertTrue(machine.isWorking && machine.canCancel && machine.hasWaiting)
        XCTAssertEqual(send(.model(.ready)), [.showPill(.writing), .transcribe(1), .transcribe(2)])
        XCTAssertEqual(send(.model(.ready)), [])
        // Long after it was spoken, with its box read at the start: no new wait.
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [.paste(1, "a"), .remember("a"), .drop(1)])
    }

    func testAFailedLoadKeepsTheTakesSaysSoOnceAndThePressRetries() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(send(.model(.failed)), [.flash(.keptWithoutModel(missing: false))])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
        XCTAssertTrue(machine.isBusy && !machine.isWorking && !machine.canCancel)
        XCTAssertEqual(send(.escape), [])  // Escape in another app drops nothing
        XCTAssertEqual(send(down), [.create(2), .openMicrophone(2)])
        XCTAssertEqual(send(press).last, .retryLoad)
        XCTAssertEqual(machine.model, .loading)
        XCTAssertEqual(send(.model(.loading)), [])
        found(2)
        _ = send(release)
        _ = send(.tailElapsed(2))
        _ = send(.microphoneClosed(2))
        XCTAssertEqual(send(.model(.ready)), [.showPill(.writing), .transcribe(1), .transcribe(2)])
    }

    func testALoadThatFailsWhileYouSpeakIsToldOnceTheMicrophoneCloses() {
        _ = send(.model(.loading))
        _ = send(press)
        XCTAssertEqual(send(.model(.failed)), [])
        XCTAssertEqual(send(release), [.markReleased(1), .restoreSound, .showKeeping, .startTail(1)])
        // An older message ends during the tail. Nothing would take the pill down but the notice.
        XCTAssertEqual(send(.pillFreed), [.showPill(.keeping)])
        XCTAssertEqual(send(.tailElapsed(1)), [.finishTail(1)])
        XCTAssertEqual(send(.microphoneClosed(1)), [.flash(.keptWithoutModel(missing: false))])
    }

    func testAMissingModelRecordsNothingButKeepsWhatWaits() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(send(.model(.missing)), [.flash(.keptWithoutModel(missing: true))])
        XCTAssertEqual(send(down), [])
        XCTAssertEqual(send(press), [.openModelSettings])
        XCTAssertEqual(send(.model(.loading)), [])  // another model chosen, while the notice is up
        XCTAssertEqual(send(.pillFreed), [.showPill(.loading)])
        XCTAssertEqual(send(.model(.ready)), [.showPill(.writing), .transcribe(1)])
    }

    func testAModelSwitchNeverWritesATakeTwice() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        _ = send(.model(.ready))
        _ = send(.model(.loading))
        dictateWaiting(2)
        XCTAssertEqual(send(.model(.ready)), [.showPill(.writing), .transcribe(2)])
    }

    /// The download ends and the load starts: the machine already says loading, so only the freed pill
    /// brings "Loading model…" back.
    func testADownloadThatEndsLeavesTheWaitingTakesPill() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(send(.model(.loading)), [])
        XCTAssertEqual(send(.pillFreed), [.showPill(.loading)])
        _ = send(.model(.ready))
        XCTAssertEqual(send(.pillFreed), [.showPill(.writing)])
        XCTAssertEqual(send(.pasteEnded(.pasted, text: nil)), [.showPill(.writing)])  // a late click's paste
    }

    func testAHeldTakesNoticeComesWhenTheClickWaitEnds() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(machine.handle(.model(.failed), pillAsking: true), [])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.keptWithoutModel(missing: false))])
    }

    func testEscapeDropsWaitingTakesNewestFirst() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        dictateWaiting(2)
        XCTAssertEqual(send(.escape), [.drop(2)])
        XCTAssertEqual(send(.escape), [.drop(1), .flash(.cancelled)])
        XCTAssertFalse(machine.isBusy)
        XCTAssertEqual(send(.model(.ready)), [])
    }

    func testQuittingDropsWaitingTakes() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(send(.quit), [])
    }

    // MARK: One message at a time

    /// Take 1 is being pasted, take 2 is held, and the model has failed.
    private func pasteWhileATakeIsHeld() {
        dictate(1)
        close(1)
        _ = send(.transcribed(1, .text("a")))
        _ = send(.model(.loading))
        dictateWaiting(2)
        XCTAssertEqual(send(.model(.failed)), [.showPill(.hidden)])  // "Loading model…" comes down
    }

    func testTheKeptNoticeWaitsForTheMessageThatEndsAPaste() {
        for outcome in [PasteOutcome.pasted, .kept("No")] {
            machine = DictationMachine(model: .ready)
            pasteWhileATakeIsHeld()
            let message: DictationMachine.Effect = outcome == .pasted ? .flash(.pasted) : .keepForClick("a", outcome)
            XCTAssertEqual(send(.pasteEnded(outcome, text: "a")), [message])
            XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.keptWithoutModel(missing: false))])
        }
    }

    func testTheKeptNoticeWaitsForCancelledAndForALostMicrophone() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        dictate(2)
        _ = send(.model(.failed))
        XCTAssertEqual(send(.escape), [.flash(.cancelled)])
        XCTAssertEqual(send(.pillFreed).last, .flash(.keptWithoutModel(missing: false)))

        machine = DictationMachine()
        dictateWaiting(1)
        _ = send(press)
        _ = send(.model(.failed))
        XCTAssertEqual(send(.microphoneFailed(2)), [.restoreSound, .showIdle, .flash(.microphoneUnavailable), .drop(2), .retryLoad].dropLast())
        XCTAssertEqual(send(.pillFreed).last, .flash(.keptWithoutModel(missing: false)))
    }

    func testAHeldMessageDoesNotCoverOneAlreadyUp() {
        dictate(1)
        close(1)
        XCTAssertEqual(send(.transcribed(1, .silence)).first, .flash(.nothingHeard))
        XCTAssertEqual(send(.downloadFailed), [])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.downloadFailed)])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden)])
    }

    func testADownloadThatFailsWhileYouSpeakIsToldAfterTheTake() {
        _ = send(press)
        found(1)
        XCTAssertEqual(send(.downloadFailed), [])
        _ = send(release)
        close(1)
        _ = send(.transcribed(1, .text("a")))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [.flash(.pasted)])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.downloadFailed)])
    }

    func testADownloadFailureAndAKeptDictationAreToldOneAfterTheOther() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        XCTAssertEqual(send(.downloadFailed), [])
        XCTAssertEqual(send(.model(.missing)), [.flash(.keptWithoutModel(missing: true))])
        XCTAssertEqual(send(.pillFreed), [.showPill(.hidden), .flash(.downloadFailed)])
    }

    // MARK: What the pill says without a model

    func testAReleaseWithNoModelComingSaysNeitherLoadingNorWriting() {
        _ = send(press)
        _ = send(.model(.failed))
        XCTAssertEqual(send(release), [.markReleased(1), .restoreSound, .showKeeping, .startTail(1)])
        XCTAssertEqual(send(.pillFreed), [.showPill(.keeping)])
    }

    func testAReleaseWithNoModelSaysWritingWhileAnOlderTakeIsWritten() {
        dictate(1)
        close(1)
        _ = send(press)
        _ = send(.model(.failed))
        XCTAssertEqual(send(release), [.markReleased(2), .restoreSound, .showWriting, .startTail(2)])
    }

    func testALoadThatFailsWhileAnOlderTakeIsWrittenTakesLoadingDown() {
        dictate(1)
        close(1)
        _ = send(.model(.loading))
        dictateWaiting(2)
        XCTAssertEqual(send(.pillFreed), [.showPill(.loading)])
        XCTAssertEqual(send(.model(.failed)), [.showPill(.writing)])
    }

    func testEscapeOfTheOnlyTakeWaitingForTheModelTakesLoadingDown() {
        dictate(1)
        close(1)
        _ = send(.model(.loading))
        dictateWaiting(2)
        XCTAssertEqual(send(.escape), [.drop(2), .showPill(.writing)])
    }

    func testAMessageStaysUpWhenTheModelBecomesReady() {
        _ = send(.model(.loading))
        dictateWaiting(1)
        _ = send(press)
        XCTAssertEqual(send(.microphoneFailed(2)).suffix(2), [.flash(.microphoneUnavailable), .drop(2)])
        XCTAssertEqual(send(.model(.ready)), [.transcribe(1)])
        XCTAssertEqual(send(.pillFreed), [.showPill(.writing)])
    }

    // MARK: What the pill rests on

    func testAFreedPillShowsAnOpenRequestBeforeTheTakes() {
        XCTAssertEqual(PillContent.freed(.writing, clickWaiting: true, recordingHotkey: true), .clickRequest)
        XCTAssertEqual(PillContent.freed(.writing, clickWaiting: false, recordingHotkey: true), .hotkeyPrompt)
        XCTAssertEqual(PillContent.freed(.hidden, clickWaiting: false, recordingHotkey: true), .hotkeyPrompt)
        XCTAssertEqual(PillContent.freed(.loading, clickWaiting: false, recordingHotkey: false), .resting(.loading))
        XCTAssertEqual(PillContent.freed(.hidden, clickWaiting: false, recordingHotkey: false), .hidden)
    }

    func testDownloadProgressLeavesTheHotkeyPrompt() {
        for content in [PillContent.hidden, .resting(.loading)] {
            XCTAssertTrue(content.yieldsToProgress(listening: false, recordingHotkey: false, ready: false, busy: true))
            XCTAssertFalse(content.yieldsToProgress(listening: false, recordingHotkey: true, ready: false, busy: true))
        }
    }

    func testTheEndOfARecordingFreesAllButWhatEndsByItself() {
        for content in [PillContent.hidden, .hotkeyPrompt, .downloading, .resting(.writing), .resting(.loading)] {
            XCTAssertEqual(content.afterRecording(listening: false), .free, "\(content)")
        }
        XCTAssertEqual(PillContent.hotkeyPrompt.afterRecording(listening: true), .showListening)
        XCTAssertEqual(PillContent.message.afterRecording(listening: false), .leave)
        XCTAssertEqual(PillContent.clickRequest.afterRecording(listening: false), .leave)
    }

    // MARK: Quitting

    func testQuittingRemembersTheTextsStillWaitingAndNothingElse() {
        dictateThree()
        _ = send(.transcribed(2, .text("b")))
        _ = send(.transcribed(3, .text("c")))
        XCTAssertEqual(send(.quit), [.remember("b"), .remember("c")])
        XCTAssertEqual(send(.quit), [])
        XCTAssertEqual(send(.transcribed(1, .text("a"))), [])  // no paste, no second save
    }

    func testQuittingRemembersATextWaitingForItsBoxButNotACancelledTake() {
        _ = writeBeforeTheBoxIsRead()
        XCTAssertEqual(send(.quit), [.remember("hi")])
        XCTAssertEqual(send(.targetWaitElapsed(1)), [])

        machine = DictationMachine(model: .ready)
        dictate(1)
        close(1)
        _ = send(.escape)
        XCTAssertEqual(send(.quit), [])
    }

    func testAFailureIsKeptWhenATakeStartsWhileAnOlderOneIsStillBeingWritten() {
        dictateTwo()
        _ = send(.transcribed(2, .failed))
        dictate(3)
        close(3)
        _ = send(.transcribed(1, .text("a")))
        _ = send(.transcribed(3, .text("c")))
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [.flash(.pasted)])
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "c")), [.flash(.earlierWriteFailed(several: false))])
    }

    func testKeptTextIsStillOfferedWhileANewerTakeIsBeingWritten() {
        dictateOverAnOlderTake(listening: false)
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: "a")), [.keepForClick("a", .kept("No"))])
    }

    func testASecondPressStopsAToggleTakeWhileTheModelReloads() {
        _ = send(toggle)
        _ = send(.model(.loading))
        XCTAssertEqual(send(toggle), [.markReleased(1), .restoreSound, .showLoading, .startTail(1)])
        XCTAssertFalse(machine.isListening)
    }

    func testSilenceFailureAndEmptyText() {
        for (id, transcript, notice) in [(1, DictationMachine.Transcript.silence, DictationMachine.Notice.nothingHeard),
                                         (2, .failed, .writeFailed), (3, .text(""), .nothingHeard)] {
            dictate(id)
            close(id)
            XCTAssertEqual(send(.transcribed(id, transcript)), [.flash(notice), .drop(id)])
            XCTAssertFalse(machine.isBusy)
        }
    }

    func testAPasteKeptWhileANewTakeIsListeningLeavesItsPillUp() {
        _ = send(press)
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: "a")), [])
        XCTAssertEqual(send(.pasteEnded(.kept("No"), text: nil)), [])
        XCTAssertEqual(send(.pasteEnded(.pasted, text: "a")), [])
    }

    func testLateEventsForATakeThatIsGoneDoNothing() {
        dictate(1)
        XCTAssertEqual(send(.microphoneClosed(1)), [])  // still in its tail
        XCTAssertEqual(send(.transcribed(1, .text("early"))), [])
        XCTAssertEqual(send(.microphoneFailed(1)), [])  // released: what was heard is still written
        close(1)
        XCTAssertEqual(send(.microphoneClosed(1)), [])
        _ = send(.transcribed(1, .silence))
        for event: DictationMachine.Event in [.tailElapsed(1), .microphoneClosed(1), .microphoneFailed(1), .transcribed(1, .text("late"))] {
            XCTAssertEqual(send(event), [])
        }
    }

    // MARK: Escape

    func testNothingToCancelWhenNothingIsWriting() {
        XCTAssertFalse(machine.canCancel)
        XCTAssertEqual(send(.escape), [])
        _ = send(press)
        XCTAssertFalse(machine.canCancel)
    }

    func testCancelledTakeIsNotDelivered() {
        dictate(1)
        close(1)
        XCTAssertEqual(send(.escape), [.flash(.cancelled)])
        XCTAssertTrue(machine.isBusy)  // until its transcription comes back
        XCTAssertEqual(send(.transcribed(1, .text("hi"))), [.drop(1)])  // its text arrives later and is dropped
        XCTAssertFalse(machine.isBusy)
    }

    func testFinishedTakeIsDeliveredAndCanNoLongerBeCancelled() {
        dictate(1)
        close(1)
        XCTAssertEqual(send(.transcribed(1, .text("hi"))).first, .paste(1, "hi"))
        XCTAssertFalse(machine.canCancel)
        XCTAssertEqual(send(.escape), [])
    }

    func testEscapeCancelsTheNewestThenTheNext() {
        dictate(1)
        close(1)
        dictate(2)
        close(2)
        XCTAssertEqual(send(.escape), [])  // one is still being written, so its pill stays
        XCTAssertTrue(machine.canCancel)
        XCTAssertEqual(send(.transcribed(1, .text("a"))).first, .paste(1, "a"))
        XCTAssertFalse(machine.canCancel)
        XCTAssertEqual(send(.transcribed(2, .text("b"))), [.drop(2)])
    }

    func testEscapeTwiceCancelsBoth() {
        dictate(1)
        close(1)
        dictate(2)
        XCTAssertEqual(send(.escape), [])
        XCTAssertEqual(send(.escape), [.flash(.cancelled)])
        XCTAssertEqual(send(.escape), [])
    }

    func testEscapeDuringTheTail() {
        dictate(1)
        XCTAssertEqual(send(.escape), [.flash(.cancelled)])
        XCTAssertEqual(send(.tailElapsed(1)), [.finishTail(1)])
        XCTAssertEqual(send(.microphoneClosed(1)), [.drop(1)])
        XCTAssertFalse(machine.isBusy)
    }

    func testEscapeWhileListeningToANewTakeCancelsWithoutTouchingItsPill() {
        dictate(1)
        _ = send(press)
        XCTAssertEqual(send(.escape), [])
        XCTAssertEqual(machine.listening, 2)
    }

    // MARK: Any order

    /// Random events, including late, repeated and unknown ones. Takes are pasted in the order spoken, and a
    /// written take is only ever held behind an older live one or its own target. Once every callback still owed
    /// has arrived, no take is kept or left unpasted, the microphone is closed, the sound is back and no failure
    /// is left untold. Quitting at any point remembers the finished takes not yet pasted.
    func testNoSequenceLeavesATakeTheMicrophoneOrMutedSound() {
        for seed in 1...5_000 as ClosedRange<UInt64> {
            var random = SeededRandom(state: seed)
            var shell = FakeShell()
            for _ in 0..<60 {
                let id = Int.random(in: max(1, shell.newest - 2)...(shell.newest + 1), using: &random)
                let bit = Bool.random(using: &random), rare = Int.random(in: 0..<8, using: &random) == 0
                let events: [DictationMachine.Event] = [
                    .keyDown(micAllowed: !rare), .keyAbandoned,
                    .pressed(toggle: bit, micAllowed: true), .pressed(toggle: false, micAllowed: !rare),
                    .model([.ready, .ready, .loading, .failed, .missing].randomElement(using: &random)!),
                    .released(hold: !rare), .shortcut(hold: !rare), .escape, .tailElapsed(id), .microphoneClosed(id),
                    .microphoneFailed(id), .transcribed(id, [.silence, .failed, .text(""), .text("\(id)")].randomElement(using: &random)!),
                    .targetRead(id, editable: bit), .targetRetryDue(id), .targetWaitElapsed(id),
                ]
                // Half the time, answer a callback that is owed, so takes get all the way through.
                if Int.random(in: 0..<4, using: &random) == 0 {
                    shell.step(ShellStep.allCases.randomElement(using: &random)!, ok: bit)
                } else if bit, let owed = shell.owed.randomElement(using: &random) {
                    switch owed {
                    case .transcribed(let id, _) where seed >> UInt64(id % 10) & 1 == 1:
                        shell.owed.removeAll { $0 == owed }
                        shell.send(.transcribed(id, .failed))
                    case .pasteEnded(_, let text) where seed % 2 == 0:
                        shell.owed.remove(at: shell.owed.firstIndex(of: owed)!)
                        shell.send(.pasteEnded(.kept("No"), text: text))
                    default: shell.send(owed)
                    }
                } else {
                    // The hotkey recorder takes the keys, so no press starts under it.
                    let event = events.randomElement(using: &random)!
                    switch event {
                    case .keyDown where shell.recording, .pressed where shell.recording: break
                    default: shell.send(event)
                    }
                }
                var quitting = shell.machine
                let unpasted = shell.written.subtracting(shell.cancelled).subtracting(shell.pasted).sorted()
                XCTAssertEqual(quitting.handle(.quit), unpasted.map { .remember("\($0)") }, "seed \(seed)")
                XCTAssertEqual(shell.owed.flatMap { quitting.handle($0) }, [], "seed \(seed)")
            }
            shell.send(.keyAbandoned)
            shell.send(release)
            shell.send(.model(.ready))
            while !shell.owed.isEmpty || shell.waiting || shell.recording || shell.downloading || shell.flashDue {
                if let owed = shell.owed.first {
                    shell.send(owed)
                } else {
                    for step in [ShellStep.recordingEnds, .downloadEnds, .clickExpires, .messageEnds] {
                        shell.step(step, ok: seed % 2 == 0)
                    }
                }
            }
            XCTAssertEqual(shell.shown, .hidden, "seed \(seed)")
            XCTAssertEqual(shell.untold, [], "seed \(seed)")
            XCTAssertFalse(shell.untoldDownload, "seed \(seed)")
            XCTAssertFalse(shell.untoldKept && shell.machine.hasWaiting, "seed \(seed)")
            XCTAssertEqual(shell.kept, [], "seed \(seed)")
            XCTAssertNil(shell.microphone, "seed \(seed)")
            XCTAssertFalse(shell.muted, "seed \(seed)")
            XCTAssertFalse(shell.machine.isBusy, "seed \(seed)")
            XCTAssertEqual(shell.pasted, shell.written.subtracting(shell.cancelled).sorted(), "seed \(seed)")
            XCTAssertEqual(shell.broken, [], "seed \(seed)")
        }
    }
}

/// What happens to the pill in the shell, outside the machine's events.
private enum ShellStep: CaseIterable {
    case changeHotkey, recordingEnds, downloadStarts, downloadProgresses, downloadEnds, messageEnds, clickExpires, lateClick
}

/// Follows the effects the way `Oro` performs them.
private struct FakeShell {
    var machine = DictationMachine(model: .ready)
    var kept: Set<TakeID> = []
    var newest = 0
    var microphone: TakeID?
    var muted = false
    var owed: [DictationMachine.Event] = []
    var broken: [String] = []
    var released: Set<TakeID> = []
    var cancelled: Set<TakeID> = []
    var transcribing: Set<TakeID> = []
    var transcribed: Set<TakeID> = []
    var closed: Set<TakeID> = []
    var written: Set<TakeID> = []
    var pasted: [TakeID] = []
    var waiting = false
    var recording = false
    var downloading = false
    var shown = PillContent.hidden
    /// The timer of the latest message is still to fire.
    var flashDue = false
    var latest = 0
    /// Takes that failed with no message covering them yet.
    var untold: Set<TakeID> = []
    var pasting = 0
    /// Whether a message was up before the call under way, how many it has put up, and what is still to be told.
    var messageBefore = false
    var messages = 0
    var untoldDownload = false
    var untoldKept = false

    private func isEarlier(_ notice: DictationMachine.Notice) -> Bool {
        if case .earlierWriteFailed = notice { return true }
        return false
    }

    mutating func send(_ event: DictationMachine.Event) {
        if case .microphoneClosed(let id) = event, owed.contains(event) { closed.insert(id) }
        owed.removeAll { $0 == event }
        let releasedBefore = released.count, modelBefore = machine.model
        // Escape passes over takes held with no model coming.
        let held = machine.model == .ready || machine.model == .loading ? [] : closed.subtracting(transcribed)
        if event == .escape, let newest = released.intersection(kept).subtracting(cancelled).subtracting(held).max() {
            cancelled.insert(newest)
        }
        if case let .transcribed(id, transcript) = event, transcribing.remove(id) != nil {
            if case .text(let text) = transcript, !text.isEmpty { written.insert(id) }
            if transcript == .failed, !cancelled.contains(id) { untold.insert(id) }
        }
        if case .microphoneFailed(let id) = event, microphone == id { microphone = nil }
        if case .pasteEnded = event { pasting -= 1 }
        if event == .downloadFailed { untoldDownload = true }
        messages = 0
        messageBefore = event != .pillFreed && shown == .message
        for effect in machine.handle(event, pillAsking: waiting || recording) {
            if case .model = event, case .showPill = effect, messageBefore { broken.append("\(event) wipes a message") }
            perform(effect)
        }
        if messages > 1 { broken.append("two messages at once after \(event)") }
        // A take released or a model lost with none coming leaves a notice to be told.
        if !(machine.model == .ready || machine.model == .loading), machine.hasWaiting {
            if machine.model != modelBefore { untoldKept = true }
            if released.count > releasedBefore { untoldKept = true }
        }
        if shown == .resting(.loading), machine.model != .loading { broken.append("the pill says loading after \(event)") }
        if machine.canCancel, shown == .hidden { broken.append("Escape would cancel with no pill after \(event)") }
        if shown == .resting(.writing) || shown == .resting(.loading), !machine.canCancel, !machine.isListening, pasting == 0 {
            broken.append("the pill says a take is being written after \(event)")
        }
        if muted, !machine.isListening { broken.append("muted while not listening after \(event)") }
        if let next = released.intersection(kept).subtracting(cancelled).min(), written.contains(next),
           !owed.contains(.targetWaitElapsed(next)) {
            broken.append("take \(next) held with nothing to wait for after \(event)")
        }
    }

    private mutating func checkPillIsFree(_ effect: DictationMachine.Effect) {
        if machine.isListening || machine.canCancel || waiting || recording || pasting > 0 { broken.append("\(effect) covers the pill") }
    }

    private mutating func flashed() {
        (shown, flashDue) = (.message, true)
        messages += 1
    }

    private mutating func rest(_ pill: DictationMachine.Pill) {
        shown = .freed(pill, clickWaiting: waiting, recordingHotkey: recording)
    }

    mutating func step(_ step: ShellStep, ok: Bool) {
        switch step {
        case .changeHotkey:
            guard !recording else { return self.step(.recordingEnds, ok: ok) }
            (recording, shown) = (true, .hotkeyPrompt)
        case .recordingEnds:
            guard recording else { return }
            recording = false
            switch shown.afterRecording(listening: machine.isListening) {
            case .leave: break
            case .showListening: shown = .listening
            case .free: send(.pillFreed)
            }
        case .downloadStarts: downloading = true
        case .downloadProgresses:
            let free = shown.yieldsToProgress(listening: machine.isListening, recordingHotkey: recording,
                                              ready: machine.model == .ready, busy: machine.isBusy)
            if downloading, free { shown = .downloading }
        case .downloadEnds:
            guard downloading else { return }
            downloading = false
            if shown == .downloading { send(.pillFreed) }
            if !ok { send(.downloadFailed) }
            if shown == .downloading { broken.append("progress stays up after its download ended") }
        case .messageEnds:
            guard flashDue else { return }
            flashDue = false
            if shown == .message, !machine.isListening { send(.pillFreed) }
        case .clickExpires:
            guard waiting else { return }
            waiting = false
            if shown == .clickRequest, !machine.isListening { send(.pillFreed) }
        case .lateClick:
            guard waiting else { return }
            waiting = false
            pasting += 1
            send(.lateClickPasting(requestShown: shown == .clickRequest && !machine.isListening))
            // Its paste ends before anything else does.
            send(.pasteEnded(ok ? (newest % 3 == 0 ? .sent("Sent") : .pasted) : .kept("No"), text: nil))
        }
    }

    private mutating func perform(_ effect: DictationMachine.Effect) {
        func need(_ id: TakeID) {
            if !kept.contains(id) { broken.append("\(effect) for a take that isn't kept") }
        }
        switch effect {
        case .create(let id):
            if id <= newest { broken.append("ID \(id) used twice") }
            newest = id
            kept.insert(id)
        case .drop(let id):
            need(id)
            kept.remove(id)
            owed.removeAll { $0 == .tailElapsed(id) || $0 == .microphoneClosed(id) || $0 == .targetWaitElapsed(id) }
        case .openMicrophone(let id):
            need(id)
            if microphone != nil { broken.append("microphone opened twice") }
            microphone = id
        case .closeMicrophone: microphone = nil
        case .startCues(let id):
            need(id)
            latest = id
            muted = true
        case .restoreSound: muted = false
        case .startTail(let id):
            need(id)
            owed.append(.tailElapsed(id))
        case .finishTail(let id):
            need(id)
            microphone = nil
            owed.removeAll { $0 == .tailElapsed(id) }
            owed.append(.microphoneClosed(id))
        case .transcribe(let id):
            need(id)
            if machine.model != .ready || !transcribed.insert(id).inserted { broken.append("\(effect) with no model, or again") }
            transcribing.insert(id)
            owed.append(.transcribed(id, .text("\(id)")))
        case .readTarget(let id):
            need(id)
            owed.append(.targetRead(id, editable: id % 2 == 0))
        case .retryTarget(let id):
            need(id)
            owed.append(.targetRetryDue(id))
        case .awaitTarget(let id):
            need(id)
            owed.append(.targetWaitElapsed(id))
        case .markReleased(let id):
            need(id)
            released.insert(id)
        case .paste(let id, _):
            need(id)
            pasted.append(id)
            pasting += 1
            owed.append(.pasteEnded(id % 3 == 0 ? .sent("Sent") : .pasted, text: "\(id)"))
        case .showListening: shown = .listening
        case .showWriting: rest(.writing)
        case .showLoading: rest(.loading)
        case .showKeeping: rest(.keeping)
        case .showPill(let pill): rest(pill)
        case .stopWaitingForClick:
            waiting = false
            if shown == .clickRequest { shown = .hidden }
        case .keepForClick:
            (waiting, shown) = (true, .clickRequest)
            messages += 1
        case .retryLoad: owed.append(.model(.ready))
        case .flash(let notice) where notice != .writeFailed && !isEarlier(notice):
            // The held messages wait for a free pill.
            switch notice {
            case .downloadFailed:
                checkPillIsFree(effect)
                if !untoldDownload || messageBefore { broken.append("\(effect) over a message, or with no failure") }
                untoldDownload = false
            case .keptWithoutModel:
                checkPillIsFree(effect)
                if messageBefore { broken.append("\(effect) covers a message") }
                untoldKept = false
            default: break
            }
            flashed()
        case .flash(.writeFailed):
            flashed()
            checkPillIsFree(effect)
            if untold.remove(latest) == nil { broken.append("\(effect), but take \(latest) has no untold failure") }
        case .flash(.earlierWriteFailed(let several)):
            flashed()
            checkPillIsFree(effect)
            if untold.isEmpty || untold.contains(latest) || several != (untold.count > 1) {
                broken.append("\(effect) for takes \(untold.sorted()), latest \(latest)")
            }
            untold = []
        default: break
        }
    }
}

/// SplitMix64, so a failing seed can be run again.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
