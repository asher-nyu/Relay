import AppKit
import Testing
@testable import Relay

@Suite("Live transcript presentation")
@MainActor
struct TranscriptPresentationTests {
    @Test("A late zero-time microphone hypothesis stays live at the tail until its word time is confirmed")
    func pendingMicrophoneUsesLiveTailThenConfirmedTime() {
        var transcript = SessionTranscript()
        let microphoneID = UUID()
        transcript.apply(TranscriptUpdate(segmentID: UUID(), source: .systemAudio,
            text: "The confirmed system phrase.", isFinal: true, timestamp: 120))
        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "A pending microphone phrase", isFinal: false, timestamp: 0))

        let view = RelayTranscriptTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
        view.autoCopySelection = false
        render(transcript, in: view)
        #expect(view.string == "Them · 02:00\nThe confirmed system phrase.\nMe · Live\nA pending microphone phrase")
        #expect(!view.string.contains("Me · 00:00"))

        // A later finalized result must still precede the pending live row;
        // the provisional numeric estimate cannot position that row.
        transcript.apply(TranscriptUpdate(segmentID: UUID(), source: .systemAudio,
            text: "A later system phrase.", isFinal: true, timestamp: 180))
        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "A pending microphone phrase with more words", isFinal: false, timestamp: 4))
        render(transcript, in: view)
        #expect(view.string == "Them · 02:00\nThe confirmed system phrase.\nThem · 03:00\nA later system phrase.\nMe · Live\nA pending microphone phrase with more words")

        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "A finalized microphone phrase with more words.", isFinal: true, timestamp: 165))
        render(transcript, in: view)
        #expect(view.string == "Them · 02:00\nThe confirmed system phrase.\nMe · 02:45\nA finalized microphone phrase with more words.\nThem · 03:00\nA later system phrase.")
        #expect(!view.string.contains("· Live"))
        #expect(transcript.segments.filter { $0.id == microphoneID }.count == 1)

        let headers = metadata(in: view)
        #expect(headers == ["Them · 02:00\n", "Me · 02:45\n", "Them · 03:00\n"])
    }

    @Test("Both live sources remain in arrival order while their timestamp estimates change")
    func pendingSourcesHaveStableArrivalOrder() {
        var transcript = SessionTranscript()
        let systemID = UUID()
        let microphoneID = UUID()
        transcript.apply(TranscriptUpdate(segmentID: systemID, source: .systemAudio,
            text: "System words", isFinal: false, timestamp: 70))
        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "Microphone words", isFinal: false, timestamp: 0))
        transcript.apply(TranscriptUpdate(segmentID: systemID, source: .systemAudio,
            text: "System words continue", isFinal: false, timestamp: 100))
        let view = RelayTranscriptTextView(frame: .zero)
        view.autoCopySelection = false
        render(transcript, in: view)
        #expect(view.string == "Them · Live\nSystem words continue\nMe · Live\nMicrophone words")
        #expect(metadata(in: view) == ["Them · Live\n", "Me · Live\n"])
    }

    @Test("A finalized phrase without confirmed word timing shows its source without an invented clock")
    func finalWithoutWordTimingHasNoDanglingSeparator() {
        let session = TranscriptSession(segments: [TranscriptSegment(source: .microphone,
            text: "Keep these finalized words.", isFinal: true, timestamp: 0,
            timingIsConfirmed: false)])
        let view = RelayTranscriptTextView(frame: .zero)
        view.autoCopySelection = false
        view.applyTranscript(TranscriptPresentation.attributedText(for: session), followsTail: false)
        #expect(view.string == "Me\nKeep these finalized words.")
        #expect(metadata(in: view) == ["Me\n"])
        #expect(!view.string.contains("Live"))
        #expect(!view.string.contains("00:00"))
        #expect(!view.string.contains("·"))
    }

    @Test("Selected live words follow their phrase through final timing and text revisions")
    func selectedPendingWordsSurviveConfirmedReorder() {
        let microphoneID = UUID()
        var transcript = transcriptWithPendingMicrophone(id: microphoneID)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let view = RelayTranscriptTextView(frame: .zero)
        view.selectionPasteboard = pasteboard
        render(transcript, in: view)
        let selected = (view.string as NSString).range(of: "selected microphone words")
        view.setSelectedRange(selected, affinity: .downstream, stillSelecting: false)
        #expect(pasteboard.string(forType: .string) == "selected microphone words")
        pasteboard.clearContents()
        pasteboard.setString("Copied elsewhere", forType: .string)

        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "Please keep selected microphone words today.", isFinal: true, timestamp: 165))
        render(transcript, in: view)
        #expect((view.string as NSString).substring(with: view.selectedRange()) == "selected microphone words")
        #expect(pasteboard.string(forType: .string) == "Copied elsewhere",
                "A streaming revision does not overwrite the clipboard.")
        view.copy(nil)
        #expect(pasteboard.string(forType: .string) == "selected microphone words")
        #expect(view.selectedRange().location < (view.string as NSString).range(of: "Later system words.").location)
    }

    @Test("Selecting a confirmed neighbor stays attached when a live row moves ahead of it")
    func selectedConfirmedNeighborSurvivesReorder() {
        let microphoneID = UUID()
        var transcript = transcriptWithPendingMicrophone(id: microphoneID)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let view = RelayTranscriptTextView(frame: .zero)
        view.selectionPasteboard = pasteboard
        render(transcript, in: view)
        view.setSelectedRange((view.string as NSString).range(of: "Later system words."),
                              affinity: .downstream, stillSelecting: false)
        transcript.apply(TranscriptUpdate(segmentID: microphoneID, source: .microphone,
            text: "Please keep selected microphone words today.", isFinal: true, timestamp: 165))
        render(transcript, in: view)
        #expect((view.string as NSString).substring(with: view.selectedRange()) == "Later system words.")
        view.copy(nil)
        #expect(pasteboard.string(forType: .string) == "Later system words.")
    }

    @Test("A passage across moved rows never expands to include an unselected neighbor")
    func movedPassagesRemainDiscontiguous() {
        let firstID = UUID(), neighborID = UUID(), movingID = UUID()
        let first = TranscriptSegment(id: firstID, source: .systemAudio, text: "First selected words.", timestamp: 120)
        let neighbor = TranscriptSegment(id: neighborID, source: .systemAudio, text: "Unselected neighbor.",
                                         isFinal: false, timestamp: 0)
        let moving = TranscriptSegment(id: movingID, source: .microphone, text: "Last selected words.",
                                       isFinal: false, timestamp: 0)
        var transcript = SessionTranscript(segments: [first, moving, neighbor])
        let before = TranscriptPresentation.attributedText(for: TranscriptSession(segments: transcript.segments))
        transcript.apply(TranscriptUpdate(segmentID: neighborID, source: .systemAudio,
            text: neighbor.text, isFinal: true, timestamp: 180))
        let after = TranscriptPresentation.attributedText(for: TranscriptSession(segments: transcript.segments))
        let lower = (before.string as NSString).range(of: first.text).location
        let upper = NSMaxRange((before.string as NSString).range(of: moving.text))
        let mapped = TranscriptSelectionPolicy.mapSelections([NSRange(location: lower, length: upper - lower)],
                                                             from: before, to: after)
        let selected = TranscriptSelectionPolicy.selectedText(in: after, ranges: mapped)
        #expect(selected?.contains(first.text) == true)
        #expect(selected?.contains(moving.text) == true)
        #expect(selected?.contains(neighbor.text) == false)
        #expect(mapped.count == 2)
    }

    @Test("Searching highlights every spoken match in saved and live transcripts without selecting or copying it")
    func searchDecoratesSpokenMatchesOnly() throws {
        let view = RelayTranscriptTextView(frame: .zero)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.selectionPasteboard = pasteboard
        let session = TranscriptSession(segments: [
            TranscriptSegment(source: .systemAudio, text: "👋 Café, CAFE and cafe\u{301}.", timestamp: 5),
            TranscriptSegment(source: .microphone, text: "Tell me what to keep.", timestamp: 8)
        ])
        let content = TranscriptPresentation.attributedText(for: session)
        let string = content.string as NSString
        view.applyTranscript(content, followsTail: false, sessionID: session.id)
        let selection = string.range(of: "keep")
        view.setSelectedRange(selection, affinity: .downstream, stillSelecting: false)
        let clipboardRevision = pasteboard.changeCount
        let layout = try #require(view.layoutManager)
        let storage = try #require(view.textStorage)
        let renderedBeforeSearch = NSAttributedString(attributedString: storage)
        let observation = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                object: storage, queue: nil) { _ in
            Issue.record("Changing search alone must leave the displayed text storage untouched.")
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        func markedText() -> String {
            (0..<content.length).filter {
                layout.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil
            }.map { string.substring(with: NSRange(location: $0, length: 1)) }.joined()
        }
        for followsTail in [false, true] {
            view.applyTranscript(content, followsTail: followsTail, sessionID: session.id, searchQuery: "caFÉ")
            #expect(markedText() == "CaféCAFEcafe\u{301}")
            let offset = string.range(of: "Café").location
            #expect(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: offset, effectiveRange: nil) as? NSColor == TranscriptSearch.foregroundColor)
            view.applyTranscript(content, followsTail: followsTail, sessionID: session.id, searchQuery: "ME")
            #expect(markedText() == "me", "The source label Me is context outside the spoken phrase.")
            view.applyTranscript(content, followsTail: followsTail, sessionID: session.id, searchQuery: "")
            #expect(markedText().isEmpty)
            #expect(view.selectedRange() == selection)
        }
        #expect(pasteboard.changeCount == clipboardRevision)
        #expect(storage.isEqual(to: renderedBeforeSearch))
        #expect(TranscriptSearch.matchRanges(in: "a.b and aXb", query: "a.b") == [NSRange(location: 0, length: 3)])
    }

    @Test("Search follows arriving and revised words while the query stays the same")
    func searchFollowsRecognitionRevisions() throws {
        let view = RelayTranscriptTextView(frame: .zero)
        let layout = try #require(view.layoutManager)
        let id = UUID()
        let phraseID = UUID()
        var transcript = SessionTranscript()
        func update(_ text: String, final: Bool) {
            transcript.apply(TranscriptUpdate(segmentID: phraseID, source: .microphone,
                text: text, isFinal: final, timestamp: 4))
            let session = TranscriptSession(segments: transcript.segments)
            view.applyTranscript(TranscriptPresentation.attributedText(for: session),
                                 followsTail: !final, sessionID: id, searchQuery: "note")
        }
        func isMarked(_ word: String) -> Bool {
            let offset = (view.string as NSString).range(of: word).location
            guard offset != NSNotFound else { return false }
            return layout.temporaryAttribute(.backgroundColor, atCharacterIndex: offset, effectiveRange: nil) != nil
        }
        update("Take a vote", final: false)
        #expect(!isMarked("vote"))
        update("Take a note", final: false)
        #expect(isMarked("note"))
        update("Take a vote. My note is ready.", final: true)
        #expect(!isMarked("vote"))
        #expect(isMarked("note"))
    }

    private func transcriptWithPendingMicrophone(id: UUID) -> SessionTranscript {
        SessionTranscript(segments: [
            TranscriptSegment(source: .systemAudio, text: "Earlier system words.", timestamp: 120),
            TranscriptSegment(source: .systemAudio, text: "Later system words.", timestamp: 180),
            TranscriptSegment(id: id, source: .microphone, text: "Please keep selected microphone words",
                              isFinal: false, timestamp: 0)
        ])
    }

    private func render(_ transcript: SessionTranscript, in view: RelayTranscriptTextView) {
        let session = TranscriptSession(segments: transcript.segments)
        view.applyTranscript(TranscriptPresentation.attributedText(for: session), followsTail: true)
    }

    private func metadata(in view: RelayTranscriptTextView) -> [String] {
        guard let storage = view.textStorage else { return [] }
        var headers: [String] = []
        storage.enumerateAttribute(.relayTranscriptMetadata, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value as? Bool == true { headers.append((storage.string as NSString).substring(with: range)) }
        }
        return headers
    }
}
