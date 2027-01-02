// SelectableAnalysisTextView.swift
import SwiftUI
import AppKit

struct SelectableAnalysisTextView: NSViewRepresentable {
    @ObservedObject var model: HTModel // Add this so the view tracks the per-window model
    @Binding var contentHeight: CGFloat
    
    func makeCoordinator() -> Coordinator {
        Coordinator(model: model) // Pass it into the coordinator
    }

    /// Report the proposed size, never the content size. The document view
    /// is sized to the widest measured line (inside the scroll view), and
    /// letting that feed SwiftUI fitting made the window's minimum size
    /// change with every token update — resizing the window and making
    /// all header rows jump on mic toggles, typing, and Cmd+Tab.
    func sizeThatFits(_ proposal: ProposedViewSize, in nsView: NSScrollView, context: Context) -> CGSize {
        CGSize(
            width: proposal.width ?? nsView.frame.width,
            height: proposal.height ?? nsView.frame.height
        )
    }
    
    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false

        // Trackpad pinch zooms the analysis view without touching the
        // configured font size. NSScrollView keeps the zoom level and adapts
        // the scrollbars, so the zoom sticks until it is pinched back.
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.5
        scrollView.maxMagnification = 4.0
        
        let textView = SelectableAnalysisNSTextView()
        textView.model = context.coordinator.model
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.delegate = context.coordinator
        
        if let textContainer = textView.textContainer {
            textContainer.lineFragmentPadding = 0
            textContainer.widthTracksTextView = false
            textContainer.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        
        scrollView.documentView = textView
        return scrollView
    }
    
    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.model = model // Keep it updated

        guard let textView = nsView.documentView as? SelectableAnalysisNSTextView,
              let textContainer = textView.textContainer,
              let layoutManager = textView.layoutManager,
              let textStorage = textView.textStorage else { return }

        textView.model = model

        let attributedString: NSAttributedString
        let highlightedChineseIndex: Int?
        let highlightedRussianIndex: Int?
        let includesRussian = !model.russianAreaC.isEmpty
        if includesRussian {
            highlightedRussianIndex = model.chunkStepRussianAreaCTokenIndex
            highlightedChineseIndex = nil
            attributedString = RussianAnalysisAttributedText.make(
                words: model.russianAreaC,
                fontSize: model.areaCFontSize,
                availableWidth: nsView.contentSize.width,
                highlightedWordIndex: highlightedRussianIndex
            )
        } else {
            highlightedChineseIndex = model.chunkStepAreaCTokenIndex
            highlightedRussianIndex = nil
            attributedString = ChineseAnalysisAttributedText.make(
                tokens: model.areaC,
                fontSize: model.areaCFontSize,
                selectedLanguages: model.selectedAnalysisLanguages,
                showRadicals: model.breakdownToCharacters,
                availableWidth: nsView.contentSize.width,
                highlightedTokenIndex: highlightedChineseIndex
            )
        }

        // Reapply when font size or display options change too. Comparing only
        // the plain string left old attributes in place when the size slider moved.
        let russianSignature = model.russianAreaC.map { word in
            let cases = word.guess?.cases.map(\.rawValue).joined(separator: "/") ?? "-"
            return "\(word.surface)|\(word.lemma ?? "-")|\(cases)"
        }.joined(separator: ";")
        let signature = [
            attributedString.string,
            "font=\(model.areaCFontSize)",
            "langs=\(model.selectedAnalysisLanguages.sorted().joined(separator: ","))",
            "radicals=\(model.breakdownToCharacters)",
            "russian=\(russianSignature)",
            // The highlighted row must reapply even when the text itself is
            // unchanged — only its background moved.
            "chunkStep=\(model.chunkStepIndex ?? -1)|\(highlightedChineseIndex ?? -1)|\(highlightedRussianIndex ?? -1)"
        ].joined(separator: "|")

        if context.coordinator.lastAppliedSignature != signature {
            textStorage.setAttributedString(attributedString)
            context.coordinator.lastAppliedSignature = signature
        }

        let horizontalInset: CGFloat = 16
        let verticalInset: CGFloat = 16
        textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = false

        // Measure at a deliberately wide size first. Area C uses .byClipping,
        // so a narrow container cuts long lines instead of letting the
        // horizontal scroller reveal them.
        func invalidateLayout() {
            layoutManager.invalidateLayout(
                forCharacterRange: NSRange(location: 0, length: textStorage.length),
                actualCharacterRange: nil
            )
        }

        textContainer.containerSize = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude)
        invalidateLayout()
        layoutManager.ensureLayout(for: textContainer)

        let widestLineWidth = ceil(layoutManager.usedRect(for: textContainer).width)
        let textWidth = max(1, widestLineWidth + 8)

        textContainer.containerSize = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        invalidateLayout()
        layoutManager.ensureLayout(for: textContainer)

        let documentSize = NSSize(
            width: textWidth + (horizontalInset * 2),
            height: ceil(layoutManager.usedRect(for: textContainer).height + (verticalInset * 2))
        )

        if abs(textView.frame.size.width - documentSize.width) > 0.5 ||
           abs(textView.frame.size.height - documentSize.height) > 0.5 {
            textView.setFrameSize(documentSize)
        }

        if abs(contentHeight - documentSize.height) > 0.5 {
            let newHeight = documentSize.height
            DispatchQueue.main.async {
                if abs(contentHeight - newHeight) > 0.5 {
                    contentHeight = newHeight
                }
            }
        }

        // Chunk step mode: keep the highlighted Area C row on screen. Only
        // scroll on a new step press or when the highlighted range itself
        // changed (e.g. analysis landed after the press), never on unrelated
        // re-renders — manual scrolling is not fought.
        if let highlight = textView.chunkStepHighlightRangeAndRect() {
            let pulseChanged = context.coordinator.lastChunkStepScrollPulse != model.chunkStepPulse
            let rangeChanged = context.coordinator.lastChunkStepScrolledCharacterRange != highlight.characterRange
            if pulseChanged || rangeChanged {
                textView.scrollToVisible(highlight.viewRect)
                context.coordinator.lastChunkStepScrollPulse = model.chunkStepPulse
                context.coordinator.lastChunkStepScrolledCharacterRange = highlight.characterRange
            }
        } else {
            context.coordinator.lastChunkStepScrolledCharacterRange = nil
        }

        textView.window?.invalidateCursorRects(for: textView)
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var model: HTModel // Store the model reference here
        var lastAppliedSignature: String?
        var lastChunkStepScrollPulse: Int?
        var lastChunkStepScrolledCharacterRange: NSRange?
        
        init(model: HTModel) {
            self.model = model
        }
        
    }
}

class SelectableAnalysisNSTextView: NSTextView, NSPopoverDelegate {
    var model: HTModel?
    private var driftPopover: NSPopover?
    private var driftPopoverHostingController: NSHostingController<ChineseDriftPopover>?
    private var driftPlaybackSession: ExplorerPlaybackSession?
    private var driftPopoverResizeObserver: NSObjectProtocol?
    private var driftResizeSaveTask: Task<Void, Never>?
    private var driftPopoverGroupsEmpty = false
    private var russianPopover: NSPopover?
    private var russianPopoverHostingController: NSHostingController<RussianWordExplorerPopover>?
    private var russianPlaybackSession: ExplorerPlaybackSession?
    private var explorerClickWorkItem: DispatchWorkItem?
    private var activeExplorerClick: (payload: ExplorerAnchorPayload, point: NSPoint)?
    private var activeExplorerClickWasDragged = false
    private var cursorTrackingArea: NSTrackingArea?

    /// What a click on a highlighted token should open. The script decides:
    /// Cyrillic opens the Russian Word Explorer, Han opens the Hanzi Explorer.
    private enum ExplorerAnchorPayload {
        case chinese(anchor: String, pinyin: String?)
        case russian(surface: String, lemma: String?, wordClass: String, caseName: String?)
    }

    override func updateTrackingAreas() {
        if let cursorTrackingArea {
            removeTrackingArea(cursorTrackingArea)
        }

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        cursorTrackingArea = trackingArea
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addInteractiveCursorRects(for: .speechPayload)
        addInteractiveCursorRects(for: .hanziDriftAnchor)
        addInteractiveCursorRects(for: .googleSearchPayload)
        addInteractiveCursorRects(for: .youtubeSearchPayload)
        addInteractiveCursorRects(for: .russianGooglePayload)
        addInteractiveCursorRects(for: .russianExplorerAnchor)
        addInteractiveCursorRects(for: .structureComponentPayload)
    }

    private func addInteractiveCursorRects(for key: NSAttributedString.Key) {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return }
        layoutManager.ensureLayout(for: textContainer)
        let fullRange = NSRange(location: 0, length: textStorage.length)
        textStorage.enumerateAttribute(key, in: fullRange) { value, range, _ in
            guard value != nil, range.length > 0 else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let containerRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            let viewRect = containerRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            addCursorRect(viewRect.insetBy(dx: -1, dy: -1), cursor: .pointingHand)
        }
    }

    private func attributeValue(_ key: NSAttributedString.Key, at point: NSPoint) -> Any? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let fullRange = NSRange(location: 0, length: textStorage.length)
        var result: Any?
        textStorage.enumerateAttribute(key, in: fullRange) { value, range, stop in
            guard let value, range.length > 0 else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let containerRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            let viewRect = containerRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            guard viewRect.insetBy(dx: -2, dy: -2).contains(point) else { return }
            result = value
            stop.pointee = true
        }
        return result
    }

    /// Character range and view rect of the Area C row marked for the chunk
    /// currently being stepped in HT Main, if any. Rect conversion mirrors
    /// `addInteractiveCursorRects`.
    func chunkStepHighlightRangeAndRect() -> (characterRange: NSRange, viewRect: NSRect)? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let fullRange = NSRange(location: 0, length: textStorage.length)
        var foundRange: NSRange?
        textStorage.enumerateAttribute(.chunkStepHighlight, in: fullRange) { value, range, stop in
            guard value != nil, range.length > 0 else { return }
            foundRange = range
            stop.pointee = true
        }
        guard let foundRange else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: foundRange, actualCharacterRange: nil)
        let containerRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        let viewRect = containerRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        return (foundRange, viewRect)
    }

    private func speechPayload(at point: NSPoint) -> (text: String, lang: String)? {
        attributeValue(.speechPayload, at: point) as? (text: String, lang: String)
    }

    private func driftPayload(at point: NSPoint) -> (anchor: String, pinyin: String?)? {
        guard let anchor = attributeValue(.hanziDriftAnchor, at: point) as? String else { return nil }
        let pinyin = attributeValue(.hanziDriftPinyin, at: point) as? String
        return (anchor, pinyin)
    }

    private func googleSearchPayload(at point: NSPoint) -> (word: String, pinyin: String?)? {
        attributeValue(.googleSearchPayload, at: point) as? (word: String, pinyin: String?)
    }

    private func youtubeSearchPayload(at point: NSPoint) -> String? {
        attributeValue(.youtubeSearchPayload, at: point) as? String
    }

    private func structureComponentPayload(at point: NSPoint) -> (glyph: String, spoken: String)? {
        attributeValue(.structureComponentPayload, at: point) as? (glyph: String, spoken: String)
    }

    private func russianGooglePayload(at point: NSPoint) -> (word: String, lemma: String?, caseName: String?)? {
        attributeValue(.russianGooglePayload, at: point) as? (word: String, lemma: String?, caseName: String?)
    }

    private func russianExplorerPayload(
        at point: NSPoint
    ) -> (surface: String, lemma: String?, wordClass: String, caseName: String?)? {
        attributeValue(.russianExplorerAnchor, at: point)
            as? (surface: String, lemma: String?, wordClass: String, caseName: String?)
    }

    private func updateHoverCursor(at point: NSPoint) {
        if speechPayload(at: point) != nil ||
            driftPayload(at: point) != nil ||
            googleSearchPayload(at: point) != nil ||
            youtubeSearchPayload(at: point) != nil ||
            russianGooglePayload(at: point) != nil ||
            russianExplorerPayload(at: point) != nil ||
            structureComponentPayload(at: point) != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updateHoverCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    private func showDriftPopover(for payload: (anchor: String, pinyin: String?), at point: NSPoint) {
        closeRussianPopover()

        if let existingPopover = driftPopover {
            persistDriftPopoverState(popover: existingPopover, session: driftPlaybackSession)
            driftPlaybackSession?.stop()
            teardownDriftPopoverResizeObserver()
            existingPopover.delegate = nil
            existingPopover.performClose(nil)
            driftPopover = nil
            driftPopoverHostingController = nil
            driftPlaybackSession = nil
        }

        let initialSize = HanziExplorerWindowState.loadSize(
            visibleFrame: (window?.screen ?? NSScreen.main)?.visibleFrame
        )
        let playbackSession = ExplorerPlaybackSession(initialSize: initialSize) { ownerID in
            SpeechSynthesisService.shared.stopCurrentPlayback(ifOwnedBy: ownerID)
        }
        driftPlaybackSession = playbackSession
        driftPopoverGroupsEmpty = false

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hostingController = NSHostingController(
            rootView: driftPopoverContent(
                for: payload,
                groups: [],
                isLoading: true,
                playbackSession: playbackSession,
                popover: popover
            )
        )
        popover.contentViewController = hostingController
        popover.contentSize = NSSize(
            width: playbackSession.popoverSize.width,
            height: playbackSession.popoverSize.height
        )
        driftPopover = popover
        driftPopoverHostingController = hostingController
        popover.show(
            relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1),
            of: self,
            preferredEdge: .maxY
        )
        ensureDriftPopoverWithinVisibleScreen(popover)
        observeDriftPopoverWindowResize(popover: popover, session: playbackSession)

        Task { @MainActor [weak self, weak popover] in
            let groups = await ChineseDriftService.shared.groups(for: payload.anchor, pinyin: payload.pinyin)
            guard let self,
                  let popover,
                  popover.isShown,
                  self.driftPopover === popover,
                  let hostingController = self.driftPopoverHostingController else { return }

            self.driftPopoverGroupsEmpty = groups.isEmpty
            hostingController.rootView = self.driftPopoverContent(
                for: payload,
                groups: groups,
                isLoading: false,
                playbackSession: playbackSession,
                popover: popover
            )
            if groups.isEmpty {
                // Compact height only for an empty result, without overwriting
                // the user's saved explorer dimensions in UserDefaults.
                self.resizeDriftPopover(
                    to: CGSize(width: playbackSession.popoverSize.width, height: 160),
                    popover: popover,
                    session: playbackSession,
                    persist: false
                )
                self.ensureDriftPopoverWithinVisibleScreen(popover)
            } else {
                popover.contentSize = NSSize(
                    width: playbackSession.popoverSize.width,
                    height: playbackSession.popoverSize.height
                )
                self.ensureDriftPopoverWithinVisibleScreen(popover)
                self.persistDriftPopoverState(popover: popover, session: playbackSession)
            }
        }
    }

    private func teardownDriftPopoverResizeObserver() {
        if let token = driftPopoverResizeObserver {
            NotificationCenter.default.removeObserver(token)
            driftPopoverResizeObserver = nil
        }
        driftResizeSaveTask?.cancel()
        driftResizeSaveTask = nil
    }

    private func observeDriftPopoverWindowResize(popover: NSPopover, session: ExplorerPlaybackSession) {
        teardownDriftPopoverResizeObserver()
        guard let popoverWindow = popover.contentViewController?.view.window else { return }
        driftPopoverResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: popoverWindow,
            queue: .main
        ) { [weak self, weak popover, weak session] _ in
            Task { @MainActor [weak self, weak popover, weak session] in
                guard let self, let popover, let session else { return }
                // Debounce so AppKit's popover open/close animation frames are
                // not persisted as the user's preferred explorer size.
                self.driftResizeSaveTask?.cancel()
                self.driftResizeSaveTask = Task { @MainActor [weak self, weak popover, weak session] in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard !Task.isCancelled, let self, let popover, let session else { return }
                    self.persistDriftPopoverState(popover: popover, session: session)
                }
            }
        }
    }

    private func persistDriftPopoverState(popover: NSPopover, session: ExplorerPlaybackSession?) {
        guard popover.isShown, !driftPopoverGroupsEmpty, let session else { return }
        var size = popover.contentSize
        if size.width <= 0 || size.height <= 0 {
            size = NSSize(width: session.popoverSize.width, height: session.popoverSize.height)
        }
        HanziExplorerWindowState.save(
            size: size,
            frame: popover.contentViewController?.view.window?.frame
        )
    }

    private func ensureDriftPopoverWithinVisibleScreen(_ popover: NSPopover) {
        guard let popoverWindow = popover.contentViewController?.view.window else { return }
        let visibleFrame = popoverWindow.screen?.visibleFrame ?? (window?.screen ?? NSScreen.main)?.visibleFrame
        guard let visibleFrame else { return }
        let frame = popoverWindow.frame
        let clampedOrigin = HanziExplorerWindowState.clampedOrigin(
            for: frame.size,
            proposedOrigin: frame.origin,
            visibleFrame: visibleFrame
        )
        if clampedOrigin != frame.origin {
            popoverWindow.setFrameOrigin(clampedOrigin)
        }
    }

    deinit {
        if let token = driftPopoverResizeObserver {
            NotificationCenter.default.removeObserver(token)
        }
        driftResizeSaveTask?.cancel()
    }

    private func showRussianExplorerPopover(
        for payload: (surface: String, lemma: String?, wordClass: String, caseName: String?),
        at point: NSPoint
    ) {
        closeDriftPopover()
        closeRussianPopover()

        let wordClass = RussianWordClass(rawValue: payload.wordClass) ?? .unknown
        let morphology = RussianMorphologyAnalyzer.describe(
            surface: payload.surface,
            lemma: payload.lemma,
            wordClass: wordClass,
            caseName: payload.caseName
        )
        let groups = RussianDriftService.shared.groups(for: morphology)

        let playbackSession = ExplorerPlaybackSession { ownerID in
            SpeechSynthesisService.shared.stopCurrentPlayback(ifOwnedBy: ownerID)
        }
        russianPlaybackSession = playbackSession

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hostingController = NSHostingController(
            rootView: russianPopoverContent(
                surface: payload.surface,
                morphology: morphology,
                groups: groups,
                isLoading: false,
                playbackSession: playbackSession,
                popover: popover
            )
        )
        popover.contentViewController = hostingController
        popover.contentSize = NSSize(
            width: playbackSession.popoverSize.width,
            height: playbackSession.popoverSize.height
        )
        russianPopover = popover
        russianPopoverHostingController = hostingController
        popover.show(
            relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1),
            of: self,
            preferredEdge: .maxY
        )
    }

    private func closeDriftPopover() {
        guard let popover = driftPopover else { return }
        persistDriftPopoverState(popover: popover, session: driftPlaybackSession)
        driftPlaybackSession?.stop()
        teardownDriftPopoverResizeObserver()
        popover.delegate = nil
        popover.performClose(nil)
        driftPopover = nil
        driftPopoverHostingController = nil
        driftPlaybackSession = nil
        driftPopoverGroupsEmpty = false
    }

    private func closeRussianPopover() {
        guard let popover = russianPopover else { return }
        russianPlaybackSession?.stop()
        popover.delegate = nil
        popover.performClose(nil)
        russianPopover = nil
        russianPopoverHostingController = nil
        russianPlaybackSession = nil
    }

    private func russianPopoverContent(
        surface: String,
        morphology: RussianWordMorphology,
        groups: [RussianDriftGroup],
        isLoading: Bool,
        playbackSession: ExplorerPlaybackSession,
        popover: NSPopover
    ) -> RussianWordExplorerPopover {
        RussianWordExplorerPopover(
            surface: surface,
            morphology: morphology,
            areaBLanguage: model?.targetLanguage ?? "en",
            sourceContext: model?.areaA ?? "",
            groups: groups,
            isLoading: isLoading,
            playbackSession: playbackSession,
            onSpeak: { [weak self] text, language, voiceIdentifier, rate, playbackOwnerID, onComplete in
                guard self != nil else {
                    onComplete()
                    return
                }
                SpeechSynthesisService.shared.speak(
                    text: text,
                    language: language,
                    rate: rate,
                    voiceIdentifier: voiceIdentifier,
                    playbackOwnerID: playbackOwnerID,
                    onComplete: onComplete
                )
            },
            voiceIdentifierForLanguage: { [weak self] language in
                self?.model?.voiceIdentifier(for: language)
            },
            onChoose: { [weak self] selectedText in
                self?.model?.replaceAreaA(selectedText)
                self?.russianPopover?.performClose(nil)
            },
            onResize: { [weak self, weak popover] size in
                guard let self, let popover else { return }
                self.resizeRussianPopover(to: size, popover: popover, session: playbackSession)
            }
        )
    }

    @MainActor
    func popoverDidClose(_ notification: Notification) {
        guard let closedPopover = notification.object as? NSPopover else { return }

        if closedPopover === driftPopover {
            persistDriftPopoverState(popover: closedPopover, session: driftPlaybackSession)
            if let playbackSession = driftPlaybackSession {
                HTExplorerKeyboardRouter.deactivate(playbackSession.id)
                playbackSession.stop()
            }
            teardownDriftPopoverResizeObserver()
            driftPlaybackSession = nil
            driftPopover = nil
            driftPopoverHostingController = nil
            driftPopoverGroupsEmpty = false
            return
        }

        if closedPopover === russianPopover {
            if let playbackSession = russianPlaybackSession {
                HTExplorerKeyboardRouter.deactivate(playbackSession.id)
                playbackSession.stop()
            }
            russianPlaybackSession = nil
            russianPopover = nil
            russianPopoverHostingController = nil
        }
    }

    private func resizeDriftPopover(
        to proposedSize: CGSize,
        popover: NSPopover,
        session: ExplorerPlaybackSession,
        persist: Bool = true
    ) {
        let visibleFrame = (window?.screen ?? NSScreen.main)?.visibleFrame
        let size = HanziExplorerWindowState.clampedSize(proposedSize, visibleFrame: visibleFrame)

        session.resizePopover(to: size)
        popover.contentSize = NSSize(width: size.width, height: size.height)
        if persist {
            persistDriftPopoverState(popover: popover, session: session)
        }
    }

    private func resizeRussianPopover(
        to proposedSize: CGSize,
        popover: NSPopover,
        session: ExplorerPlaybackSession
    ) {
        let visibleFrame = (window?.screen ?? NSScreen.main)?.visibleFrame
        let availableWidth = max(384, (visibleFrame?.width ?? 940) - 40)
        let availableHeight = max(488, (visibleFrame?.height ?? 980) - 80)
        let size = CGSize(
            width: min(max(proposedSize.width, 384), min(900, availableWidth)),
            height: min(max(proposedSize.height, 160), min(900, availableHeight))
        )

        session.resizePopover(to: size)
        popover.contentSize = NSSize(width: size.width, height: size.height)
    }

    private func driftPopoverContent(
        for payload: (anchor: String, pinyin: String?),
        groups: [ChineseDriftGroup],
        isLoading: Bool,
        playbackSession: ExplorerPlaybackSession,
        popover: NSPopover
    ) -> ChineseDriftPopover {
        ChineseDriftPopover(
            anchor: payload.anchor,
            pinyin: payload.pinyin,
            areaBLanguage: model?.targetLanguage ?? "en",
            sourceContext: model?.areaA ?? "",
            selectedAnalysisLanguages: model?.selectedAnalysisLanguages ?? [],
            groups: groups,
            isLoading: isLoading,
            playbackSession: playbackSession,
            onSpeak: { [weak self] text, language, voiceIdentifier, rate, playbackOwnerID, onComplete in
                guard self != nil else {
                    onComplete()
                    return
                }
                SpeechSynthesisService.shared.speak(
                    text: text,
                    language: language,
                    rate: rate,
                    voiceIdentifier: voiceIdentifier,
                    playbackOwnerID: playbackOwnerID,
                    onComplete: onComplete
                )
            },
            voiceIdentifierForLanguage: { [weak self] language in
                self?.model?.voiceIdentifier(for: language)
            },
            onChoose: { [weak self] selectedText in
                self?.model?.replaceAreaA(selectedText)
                self?.driftPopover?.performClose(nil)
            },
            onResize: { [weak self, weak popover] size in
                guard let self, let popover else { return }
                self.resizeDriftPopover(to: size, popover: popover, session: playbackSession)
            }
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        explorerClickWorkItem?.cancel()
        explorerClickWorkItem = nil

        // Structure-line chips: primary click speaks the component's real
        // parent character for bound radical forms (灬 -> 火 huǒ, 忄 -> 心 xīn).
        if let component = structureComponentPayload(at: point) {
            let rate = model?.speechRate ?? 0.5
            SpeechSynthesisService.shared.speak(text: component.spoken, language: "zh", rate: rate)
            return
        }

        let speech = speechPayload(at: point)
        let russianGoogle = russianGooglePayload(at: point)
        let google = googleSearchPayload(at: point)
        let drift = driftPayload(at: point)
        let russianExplorer = russianExplorerPayload(at: point)
        if let payload = speech {
            let rate = model?.speechRate ?? 0.5
            SpeechSynthesisService.shared.speak(text: payload.text, language: payload.lang, rate: rate)
            return
        }

        if let payload = russianGoogle {
            let prompt = HTGoogleAI.explainRussianWord(
                payload.word,
                lemma: payload.lemma,
                caseName: payload.caseName,
                context: model?.areaA,
                targetLanguageCode: model?.targetLanguage ?? "en"
            )
            HTGoogleAI.open(prompt: prompt)
            return
        }

        if let payload = google {
            let prompt = HTGoogleAI.explainChineseWord(
                payload.word,
                pinyin: payload.pinyin,
                context: model?.areaA,
                targetLanguageCode: model?.targetLanguage ?? "en"
            )
            HTGoogleAI.open(prompt: prompt)
            return
        }

        // ▶ right of the magnifier: search this exact token (the meaningful
        // chunk, e.g. 什么) on YouTube — native videos about the word itself.
        if let word = youtubeSearchPayload(at: point) {
            HTGoogleAI.openYouTube(prompt: word)
            return
        }

        // Script decides which explorer opens: Han tokens open the Hanzi
        // Explorer, Cyrillic tokens open the Russian Word Explorer. Both
        // anchors are read at click time, so a mixed sentence routes per word.
        let payload: ExplorerAnchorPayload?
        if let drift {
            payload = .chinese(anchor: drift.anchor, pinyin: drift.pinyin)
        } else if let russianExplorer {
            payload = .russian(
                surface: russianExplorer.surface,
                lemma: russianExplorer.lemma,
                wordClass: russianExplorer.wordClass,
                caseName: russianExplorer.caseName
            )
        } else {
            payload = nil
        }

        activeExplorerClickWasDragged = false
        activeExplorerClick = event.clickCount == 1
            ? payload.map { (payload: $0, point: point) }
            : nil
        super.mouseDown(with: event)

        let completedClick = activeExplorerClick
        activeExplorerClick = nil
        guard let completedClick, !activeExplorerClickWasDragged else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.window?.isKeyWindow == true else { return }
            switch completedClick.payload {
            case .chinese(let anchor, let pinyin):
                self.showDriftPopover(for: (anchor: anchor, pinyin: pinyin), at: completedClick.point)
            case .russian(let surface, let lemma, let wordClass, let caseName):
                self.showRussianExplorerPopover(
                    for: (surface: surface, lemma: lemma, wordClass: wordClass, caseName: caseName),
                    at: completedClick.point
                )
            }
        }
        explorerClickWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: workItem)
    }

    override func mouseDragged(with event: NSEvent) {
        if activeExplorerClick != nil {
            activeExplorerClickWasDragged = true
        }
        super.mouseDragged(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)

        // Right-click on a Structure-line chip: browser lookups + speak.
        if let component = structureComponentPayload(at: point) {
            return makeStructureComponentMenu(for: component)
        }

        let selected = (string as NSString).substring(with: selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if !selected.isEmpty {
            candidate = selected
        } else if let drift = driftPayload(at: point)?.anchor, !drift.isEmpty {
            candidate = drift
        } else if let google = googleSearchPayload(at: point)?.word, !google.isEmpty {
            candidate = google
        } else {
            return super.menu(for: event)
        }

        guard candidate.contains(where: { ChineseDriftService.isHanzi($0) }) else {
            return super.menu(for: event)
        }

        let menu = NSMenu()
        let item = NSMenuItem(title: "Open in HanziCraft", action: #selector(openHanziCraftFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = candidate
        menu.addItem(item)
        menu.addItem(.separator())
        if let defaultMenu = super.menu(for: event) {
            for item in defaultMenu.items {
                if let copy = item.copy() as? NSMenuItem {
                    menu.addItem(copy)
                }
            }
        }
        return menu
    }

    @objc private func openHanziCraftFromMenu(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        HTGoogleAI.openHanziCraft(text)
    }

    // MARK: - Structure-line component chips

    private func makeStructureComponentMenu(for component: (glyph: String, spoken: String)) -> NSMenu {
        let menu = NSMenu()

        let hanziCraft = NSMenuItem(title: "Open in HanziCraft", action: #selector(openStructureComponentHanziCraft(_:)), keyEquivalent: "")
        hanziCraft.target = self
        hanziCraft.representedObject = component.glyph
        menu.addItem(hanziCraft)

        let google = NSMenuItem(title: "Search on Google", action: #selector(openStructureComponentGoogle(_:)), keyEquivalent: "")
        google.target = self
        google.representedObject = component.glyph
        menu.addItem(google)

        let youtube = NSMenuItem(title: "Search on YouTube", action: #selector(openStructureComponentYouTube(_:)), keyEquivalent: "")
        youtube.target = self
        youtube.representedObject = component.glyph
        menu.addItem(youtube)

        menu.addItem(.separator())

        let speak = NSMenuItem(title: "Speak Component", action: #selector(speakStructureComponent(_:)), keyEquivalent: "")
        speak.target = self
        speak.representedObject = component.spoken
        menu.addItem(speak)

        return menu
    }

    @objc private func openStructureComponentHanziCraft(_ sender: NSMenuItem) {
        guard let glyph = sender.representedObject as? String else { return }
        HTGoogleAI.openHanziCraft(glyph)
    }

    @objc private func openStructureComponentGoogle(_ sender: NSMenuItem) {
        guard let glyph = sender.representedObject as? String else { return }
        HTGoogleAI.openGoogleSearch("\(glyph) chinese character meaning")
    }

    @objc private func openStructureComponentYouTube(_ sender: NSMenuItem) {
        guard let glyph = sender.representedObject as? String else { return }
        HTGoogleAI.openYouTube(prompt: "\(glyph) chinese radical")
    }

    @objc private func speakStructureComponent(_ sender: NSMenuItem) {
        guard let spoken = sender.representedObject as? String else { return }
        let rate = model?.speechRate ?? 0.5
        SpeechSynthesisService.shared.speak(text: spoken, language: "zh", rate: rate)
    }
}
