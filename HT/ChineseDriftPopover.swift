import SwiftUI
import AVFoundation
import Combine

extension Notification.Name {
    static let htExplorerArrowNavigation = Notification.Name("HTExplorerArrowNavigation")
}

@MainActor
enum HTExplorerKeyboardRouter {
    private(set) static var activeSessionID: UUID?

    static func activate(_ sessionID: UUID) {
        activeSessionID = sessionID
    }

    static func deactivate(_ sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        activeSessionID = nil
    }
}

private struct ExplorerPlaybackUtterance {
    let suggestionID: String
    let text: String
    let language: String
    let voiceIdentifier: String?
    let rate: Double
    let pauseAfter: TimeInterval
}

private struct ExplorerPlaybackTranslation {
    let text: String
    let language: String
}

struct ExplorerSelectableResult: Identifiable {
    let id: String
    let suggestionID: String
    let text: String
}

// MARK: - Hanzi Explorer persisted window size/frame + font sizes

/// Persists the Hanzi Explorer ("Explore <word>") size and last window frame in
/// `UserDefaults` so it reopens at the user's chosen dimensions, clamped safely
/// to the visible frame of the screen it opens on.
@MainActor
enum HanziExplorerWindowState {
    static let defaultSize = CGSize(width: 384, height: 488)

    private static let widthKey = "HT.hanziExplorer.width"
    private static let heightKey = "HT.hanziExplorer.height"
    private static let frameKey = "HT.hanziExplorer.frame"

    static func loadSize(visibleFrame: CGRect? = nil) -> CGSize {
        let defaults = UserDefaults.standard
        let savedWidth = defaults.object(forKey: widthKey) != nil
            ? CGFloat(defaults.double(forKey: widthKey))
            : defaultSize.width
        let savedHeight = defaults.object(forKey: heightKey) != nil
            ? CGFloat(defaults.double(forKey: heightKey))
            : defaultSize.height
        return clampedSize(
            CGSize(width: savedWidth, height: savedHeight),
            visibleFrame: visibleFrame
        )
    }

    static func loadFrame() -> CGRect? {
        guard let raw = UserDefaults.standard.string(forKey: frameKey) else { return nil }
        let rect = NSRectFromString(raw)
        guard !rect.isNull, rect.width > 0, rect.height > 0,
              rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }
        return rect
    }

    static func save(size: CGSize, frame: CGRect? = nil, visibleFrame: CGRect? = nil) {
        let resolvedVisible = visibleFrame
            ?? frame.flatMap { screenVisibleFrame(containing: $0) }
            ?? NSScreen.main?.visibleFrame
        let clamped = clampedSize(size, visibleFrame: resolvedVisible)
        guard clamped.width.isFinite, clamped.height.isFinite else { return }

        let defaults = UserDefaults.standard
        defaults.set(Double(clamped.width), forKey: widthKey)
        defaults.set(Double(clamped.height), forKey: heightKey)

        let resolvedOrigin: CGPoint
        if let frame, frame.origin.x.isFinite, frame.origin.y.isFinite {
            resolvedOrigin = frame.origin
        } else {
            resolvedOrigin = loadFrame()?.origin
                ?? CGPoint(x: resolvedVisible?.minX ?? 0, y: resolvedVisible?.minY ?? 0)
        }
        defaults.set(NSStringFromRect(CGRect(origin: resolvedOrigin, size: clamped)), forKey: frameKey)
    }

    static func clampedSize(_ size: CGSize, visibleFrame: CGRect? = nil) -> CGSize {
        let resolvedVisible = visibleFrame ?? NSScreen.main?.visibleFrame
        guard size.width.isFinite, size.height.isFinite else { return defaultSize }
        let vfWidth = resolvedVisible?.width ?? 940
        let vfHeight = resolvedVisible?.height ?? 980
        let minWidth = min(384, max(120, vfWidth - 20))
        let maxWidth = min(900, max(minWidth, vfWidth - 40))
        let minHeight = min(160, max(100, vfHeight - 20))
        let maxHeight = min(900, max(minHeight, vfHeight - 80))
        return CGSize(
            width: min(max(size.width, minWidth), maxWidth),
            height: min(max(size.height, minHeight), maxHeight)
        )
    }

    /// Clamps a frame's origin so the whole frame stays inside `visibleFrame`
    /// (used only to pull an off-screen popover back on-screen; AppKit keeps
    /// normal arrow-anchored positioning otherwise).
    static func clampedOrigin(for size: CGSize, proposedOrigin origin: CGPoint, visibleFrame: CGRect) -> CGPoint {
        let minX = visibleFrame.minX
        let maxX = max(minX, visibleFrame.maxX - size.width)
        let minY = visibleFrame.minY
        let maxY = max(minY, visibleFrame.maxY - size.height)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    private static func screenVisibleFrame(containing rect: CGRect) -> CGRect? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }?.visibleFrame
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }?.visibleFrame
    }
}

/// Live mirror of the `AA` popover's Hanzi Size and Area C Size settings.
/// Reads `UserDefaults` and refreshes on `HTFontSettingsDidChange`, so every
/// host (Area C text view popover or Chinese Train popover) scales live.
struct HanziExplorerFontSizes: Equatable {
    var hanzi: CGFloat
    var areaC: CGFloat

    static let didChangeNotification = Notification.Name("HTFontSettingsDidChange")

    static func load() -> HanziExplorerFontSizes {
        let defaults = UserDefaults.standard
        let hanzi: CGFloat = defaults.object(forKey: "HT.hanziFontSize") != nil
            ? CGFloat(defaults.double(forKey: "HT.hanziFontSize"))
            : 26
        let areaC: CGFloat = defaults.object(forKey: "HT.areaCFontSize") != nil
            ? CGFloat(defaults.double(forKey: "HT.areaCFontSize"))
            : 15
        return HanziExplorerFontSizes(
            hanzi: min(max(hanzi, 14), 48),
            areaC: min(max(areaC, 10), 32)
        )
    }
}

/// Reports the hosting `NSWindow` frame on attach/resize so popover-based
/// explorers can persist their real AppKit window frame without touching SwiftUI
/// view state during updates.
struct ExplorerWindowFrameReporter: NSViewRepresentable {
    let onFrameChange: (CGRect) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view, onFrameChange: onFrameChange)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onFrameChange = onFrameChange
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var onFrameChange: ((CGRect) -> Void)?
        private weak var view: NSView?
        private var observer: NSObjectProtocol?
        private var lastReportedFrame: CGRect?

        init() {}

        func attach(to view: NSView, onFrameChange: @escaping (CGRect) -> Void) {
            self.view = view
            self.onFrameChange = onFrameChange
            DispatchQueue.main.async { [weak self] in
                self?.startObservingWindow()
            }
        }

        func startObservingWindow() {
            guard observer == nil, let window = view?.window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reportCurrentWindow()
                }
            }
            reportCurrentWindow()
        }

        func stopObserving() {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observer = nil
        }

        func reportCurrentWindow() {
            guard let window = view?.window, window.isVisible else { return }
            let frame = window.frame
            guard lastReportedFrame != frame else { return }
            lastReportedFrame = frame
            onFrameChange?(frame)
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

@MainActor
final class ExplorerPlaybackSession: ObservableObject {
    let id = UUID()
    private(set) var isActive = false
    @Published private(set) var popoverSize: CGSize
    private let stopOwnedSpeech: (UUID) -> Void

    init(
        initialSize: CGSize = CGSize(width: 384, height: 488),
        stopOwnedSpeech: @escaping (UUID) -> Void
    ) {
        self.popoverSize = initialSize
        self.stopOwnedSpeech = stopOwnedSpeech
    }

    func begin() {
        isActive = true
    }

    func finish() {
        isActive = false
    }

    func resizePopover(to size: CGSize) {
        popoverSize = size
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        stopOwnedSpeech(id)
    }
}

struct ChineseDriftPopover: View {
    let anchor: String
    let pinyin: String?
    let areaBLanguage: String
    let sourceContext: String
    let selectedAnalysisLanguages: Set<String>
    let groups: [ChineseDriftGroup]
    let isLoading: Bool
    @ObservedObject var playbackSession: ExplorerPlaybackSession
    let onSpeak: (String, String, String?, Double, UUID?, @escaping () -> Void) -> Void
    let voiceIdentifierForLanguage: (String) -> String?
    let onChoose: (String) -> Void
    let onResize: (CGSize) -> Void

    @ObservedObject private var store = PhraseStore.shared
    @State private var selectedGroupIDs = Set<String>()
    @State private var selectionInitialized = false
    @State private var isPlaying = false
    @State private var isPaused = false
    @State private var isPreparingTranslations = false
    @State private var playbackQueue: [ChineseDriftSuggestion] = []
    @State private var playbackSequence: [ExplorerPlaybackUtterance] = []
    @State private var playbackPreparationTask: Task<Void, Never>?
    @State private var playbackIndex = 0
    @State private var playbackRunID = UUID()
    @State private var activeSuggestionID: String?
    @State private var selectedResultID: String?
    @State private var translatedGlosses: [String: [String: String]] = [:]
    @State private var resizeStartSize: CGSize?
    @State private var isRadicalSectionExpanded = true
    @State private var isDataSourceExpanded = false
    @State private var magnifyScale: CGFloat = 1
    @State private var magnifyAnchor: UnitPoint = .center
    @State private var isMagnifying = false
    @State private var fontSizes = HanziExplorerFontSizes.load()
    @FocusState private var hasKeyboardFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Explore")
                    .font(.system(size: max(11, fontSizes.areaC * 0.88)))
                    .foregroundStyle(.secondary)
                Text(anchor)
                    .font(.system(size: fontSizes.hanzi, weight: .semibold))
                if selectedAnalysisLanguages.contains("pinyin"), let pinyin, !pinyin.isEmpty {
                    Text(pinyin)
                        .font(.system(size: max(10, fontSizes.areaC * 0.9)))
                        .foregroundStyle(.secondary)
                }
            }

            radicalSection
            dataSourceSection

            if !groups.isEmpty {
                HStack(spacing: 10) {
                    Button(action: toggleAllSections) {
                        Label {
                            Text("All sections")
                        } icon: {
                            Image(systemName: allSectionsSelectionSymbol)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(allSectionsHelp)
                    .accessibilityLabel(allSectionsHelp)
                    .disabled(isPlaying || isPaused)

                    Spacer(minLength: 0)

                    if isPlaying {
                        Button(action: pausePlayback) {
                            Label("Pause", systemImage: "pause.fill")
                        }
                        .buttonStyle(.bordered)
                        Button(action: stopPlayback) {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .help("Stop playback")
                    } else if isPaused {
                        Button(action: resumePlayback) {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        Button(action: stopPlayback) {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .help("Stop playback")
                    } else {
                        Button(action: { play(selectedSuggestions) }) {
                            Label("Play selected · \(selectedSuggestions.count)", systemImage: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedSuggestions.isEmpty)
                    }
                }
                .font(.system(size: max(10, fontSizes.areaC * 0.85)))

                if isPreparingTranslations {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Preparing selected translations…")
                    }
                    .font(.system(size: max(9, fontSizes.areaC * 0.8)))
                    .foregroundStyle(.secondary)
                }

            }

            if isLoading {
                ProgressView("Looking for related words…")
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if groups.isEmpty {
                Text("No local matches for this word yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(groups) { group in
                                LazyVStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Toggle(group.title, isOn: selectionBinding(for: group))
                                            .toggleStyle(.checkbox)
                                            .font(.system(size: max(10, fontSizes.areaC * 0.85), weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .disabled(isPlaying || isPaused)

                                        Spacer(minLength: 0)

                                        Button {
                                            let isThisSectionPlaying = isPlaying && playbackQueue.map(\.id) == group.suggestions.map(\.id)
                                            if isThisSectionPlaying {
                                                stopPlayback()
                                            } else {
                                                play(group.suggestions)
                                            }
                                        } label: {
                                            Image(systemName: isPlaying && playbackQueue.map(\.id) == group.suggestions.map(\.id)
                                                  ? "stop.fill" : "play.fill")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 22, height: 22)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help(isPlaying && playbackQueue.map(\.id) == group.suggestions.map(\.id)
                                              ? "Stop this section" : "Play this section")
                                    }
                                    .padding(.top, 2)

                                    ForEach(group.suggestions) { suggestion in
                                        let wordResultID = resultID(for: group, suggestion: suggestion, kind: "word")
                                        let exampleResultID = resultID(for: group, suggestion: suggestion, kind: "example")

                                                VStack(alignment: .leading, spacing: 2) {
                                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                                Button {
                                                    onChoose(suggestion.word)
                                                } label: {
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                                            Text(suggestion.word)
                                                                .font(.system(size: fontSizes.hanzi, weight: .medium))
                                                            if selectedAnalysisLanguages.contains("pinyin") {
                                                                Text(suggestion.pinyin)
                                                                    .font(.system(size: max(10, fontSizes.areaC * 0.9)))
                                                                    .foregroundStyle(.secondary)
                                                            }
                                                        }

                                                        ForEach(selectedGlossLanguages, id: \.self) { language in
                                                            if let gloss = displayedGloss(for: suggestion, language: language) {
                                                                Text("\(language.uppercased()) · \(gloss)")
                                                                    .font(.system(size: fontSizes.areaC))
                                                                    .foregroundStyle(.primary.opacity(0.8))
                                                                    .fixedSize(horizontal: false, vertical: true)
                                                            }
                                                        }
                                                    }
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .id(wordResultID)
                                                .background {
                                                    if selectedResultID == wordResultID {
                                                        RoundedRectangle(cornerRadius: 5)
                                                            .fill(Color.accentColor.opacity(0.12))
                                                    }
                                                }
                                                .task(id: resultTranslationTaskKey(for: suggestion)) {
                                                    await loadSelectedGlosses(for: suggestion)
                                                }

                                                Button {
                                                    stopPlayback()
                                                    onSpeak(
                                                        suggestion.word,
                                                        "zh",
                                                        voiceIdentifierForLanguage("zh"),
                                                        store.speechRate,
                                                        nil,
                                                        {}
                                                    )
                                                } label: {
                                                    Image(systemName: "speaker.wave.2.fill")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .frame(width: 22, height: 22)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .help("Speak \(suggestion.word)")
                                                .accessibilityLabel("Speak \(suggestion.word)")

                                                Button {
                                                    openGoogleExplanation(for: suggestion)
                                                } label: {
                                                    Image(systemName: "magnifyingglass")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .frame(width: 22, height: 22)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .help("Explain \(suggestion.word) with Google AI")
                                                .accessibilityLabel("Explain \(suggestion.word) with Google AI")
                                            }

                                            if let example = suggestion.example {
                                                Button {
                                                    onChoose(example)
                                                } label: {
                                                    Text("↳ Example: \(example)")
                                                        .font(.system(size: max(10, fontSizes.areaC * 0.9)))
                                                        .foregroundStyle(.secondary)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                        .contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .padding(.leading, 2)
                                                .id(exampleResultID)
                                                .background {
                                                    if selectedResultID == exampleResultID {
                                                        RoundedRectangle(cornerRadius: 5)
                                                            .fill(Color.accentColor.opacity(0.12))
                                                    }
                                                }
                                            }
                                        }
                                        .padding(.vertical, 2)
                                        .padding(.horizontal, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background {
                                            if activeSuggestionID == suggestion.id {
                                                RoundedRectangle(cornerRadius: 6)
                                                    .fill(Color.accentColor.opacity(0.18))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                    // Keep the suggestion list readable: if total heights
                    // still overflow (e.g. wrapped footer text), compress
                    // the scrolling radicals section first.
                    .layoutPriority(1)
                    .focusable()
                    .focused($hasKeyboardFocus)
                    .focusEffectDisabled()
                    .onKeyPress(.return) { chooseKeyboardSelection() }
                    .onAppear { hasKeyboardFocus = true }
                    .onChange(of: selectedResultID) { _, resultID in
                        guard let resultID else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            scrollProxy.scrollTo(resultID, anchor: .center)
                        }
                    }
                }
            }

        }
        .padding(12)
        .frame(
            width: max(320, playbackSession.popoverSize.width - 24),
            height: max(136, playbackSession.popoverSize.height - 24),
            alignment: .topLeading
        )
        .overlay(alignment: .bottomTrailing) {
            resizeHandle
                .padding(.trailing, 3)
                .padding(.bottom, 2)
        }
        // Temporary magnifier: pinch out to enlarge the explorer around the
        // pinch point, release to spring back. Nothing is stored, so the
        // popover keeps its normal size once the fingers lift.
        .scaleEffect(magnifyScale, anchor: magnifyAnchor)
        .clipped()
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.01)
                .onChanged { value in
                    if !isMagnifying {
                        isMagnifying = true
                        magnifyAnchor = value.startAnchor
                    }
                    magnifyScale = min(max(value.magnification, 1), 2.5)
                }
                .onEnded { _ in
                    isMagnifying = false
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.8)) {
                        magnifyScale = 1
                    }
                }
        )
        .help("Use Up and Down to browse results. Press Return or click to select one.")
        .onAppear {
            fontSizes = HanziExplorerFontSizes.load()
            selectAllSectionsIfNeeded()
            selectFirstResultIfNeeded()
            HTExplorerKeyboardRouter.activate(playbackSession.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: HanziExplorerFontSizes.didChangeNotification)) { _ in
            fontSizes = HanziExplorerFontSizes.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .htExplorerArrowNavigation)) { notification in
            guard let sessionID = notification.object as? UUID,
                  sessionID == playbackSession.id,
                  let offset = notification.userInfo?["offset"] as? Int else { return }
            _ = moveKeyboardSelection(by: offset)
        }
        .onChange(of: groupSelectionKey) { _, _ in
            selectedGroupIDs = Set(groups.map(\.id))
            selectionInitialized = true
        }
        .onChange(of: selectableResultKey) { _, resultIDs in
            if let selectedResultID, resultIDs.contains(selectedResultID) { return }
            selectedResultID = resultIDs.first
        }
        .onDisappear {
            HTExplorerKeyboardRouter.deactivate(playbackSession.id)
            stopPlayback()
        }
    }

    private var dataSourceSection: some View {
        DisclosureGroup(isExpanded: $isDataSourceExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                Text("CC-CEDICT — words, pinyin, English glosses")
                Text("Unihan 18.0.0 — radicals, strokes, Mandarin, variants")
                Text("IDS (MIT) — component layout")
                Text("Local overrides → curated table → generated data")
                Text("Saved phrases — examples; Apple on-device translation cache")
                Text("All local. No runtime fetch.")
            }
            .font(.system(size: max(9, fontSizes.areaC * 0.78)))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Data sources", systemImage: "books.vertical")
                .font(.system(size: max(10, fontSizes.areaC * 0.85), weight: .semibold))
        }
    }

    /// Flexible height budget for the Structure/Radicals scroll area.
    ///
    /// The popover has a fixed height (persisted/resized by the user), so an
    /// unconditional `maxHeight` for the upper (radicals) scroll view starves
    /// the lower suggestion scroll view when the window is short: the upper
    /// section's ideal height is reserved first and the suggestions are
    /// clipped at the bottom. Both areas scroll, so instead share the height
    /// left after the fixed header/labels/controls between them — radicals
    /// get at most ~48% of that shared budget (capped at the historical
    /// `max(150, hanzi * 5)` for tall windows), leaving the rest below.
    private var radicalScrollMaxHeight: CGFloat {
        let preferredMaxHeight = max(150, fontSizes.hanzi * 5)
        // Content height inside the `.padding(12)` + fixed outer frame.
        let contentHeight = max(112, playbackSession.popoverSize.height - 48)

        // Fixed (non-scrolling) chrome: header row, radicals disclosure
        // label + footer, data-sources label, inter-section spacing, and
        // the All sections / Play controls row when suggestions are present.
        var fixedHeight: CGFloat = 0
        fixedHeight += max(fontSizes.hanzi, 18) * 1.35 // Explore header
        fixedHeight += 10 // spacing
        fixedHeight += 24 // Structure / Radicals label
        if !radicalEntries.isEmpty {
            fixedHeight += 8 // DisclosureGroup internal spacing
            fixedHeight += 34 // "Local data only ..." footer (often 2 lines)
        }
        fixedHeight += 10 + 24 // spacing + Data sources label
        if !groups.isEmpty {
            fixedHeight += 10 + 30 // spacing + All sections / Play row
            if isPreparingTranslations { fixedHeight += 22 }
        } else {
            fixedHeight += 90 // spacing + minHeight-80 loading/empty placeholder
        }

        let scrollBudget = max(0, contentHeight - fixedHeight)

        // Without a suggestion list below (loading/empty), the radicals are
        // the only scrolling area and may use the whole budget.
        guard !groups.isEmpty, !isLoading else {
            return min(preferredMaxHeight, max(60, scrollBudget))
        }
        return min(preferredMaxHeight, max(60, scrollBudget * 0.48))
    }

    private var radicalSection: some View {
        DisclosureGroup(isExpanded: $isRadicalSectionExpanded) {
            if radicalEntries.isEmpty {
                Text("No local structure data for “\(anchor)” yet.")
                    .font(.system(size: max(10, fontSizes.areaC * 0.85)))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(radicalEntries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(entry.character)
                                        .font(.system(size: fontSizes.hanzi, weight: .semibold))
                                    if selectedAnalysisLanguages.contains("pinyin") {
                                        Text(entry.pinyin)
                                            .font(.system(size: max(10, fontSizes.areaC * 0.9)))
                                            .foregroundStyle(.secondary)
                                    }

                                    Button {
                                        HTGoogleAI.openHanziCraft(entry.character)
                                    } label: {
                                        Text("HC")
                                            .font(.system(size: max(9, fontSizes.areaC * 0.72), weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: max(22, fontSizes.areaC * 1.5), height: max(22, fontSizes.areaC * 1.5))
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Open \(entry.character) in HanziCraft")
                                    .accessibilityLabel("Open \(entry.character) in HanziCraft")

                                    Button {
                                        openGoogleExplanation(for: entry)
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22, height: 22)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Explain \(entry.character) with Google AI")
                                    .accessibilityLabel("Explain \(entry.character) with Google AI")
                                }

                                radicalText(entry)

                                if !entry.components.isEmpty {
                                    partsText(entry)
                                }

                                if let layout = entry.layout, !layout.isEmpty {
                                    Text("Layout: \(layout)")
                                        .font(.system(size: max(10, fontSizes.areaC * 0.88)))
                                        .foregroundStyle(.secondary)
                                }

                                if !entry.variants.isEmpty {
                                    Text("Variants: \(entry.variants.joined(separator: " · "))")
                                        .font(.system(size: max(10, fontSizes.areaC * 0.88)))
                                        .foregroundStyle(.secondary)
                                }

                                if let phonetic = entry.phonetic, !phonetic.isEmpty {
                                    Text("Sound hint: \(phonetic)")
                                        .font(.system(size: max(10, fontSizes.areaC * 0.88)))
                                        .foregroundStyle(.secondary)
                                }

                                if let note = entry.note, !note.isEmpty {
                                    Text(note)
                                        .font(.system(size: max(10, fontSizes.areaC * 0.88)))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                let examples = savedExamples(for: entry.character)
                                if !examples.isEmpty {
                                    Text("In saved phrases: \(examples.joined(separator: " · "))")
                                        .font(.system(size: max(10, fontSizes.areaC * 0.88)))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: radicalScrollMaxHeight)

                Text("Local data only · CC-CEDICT / Unihan / IDS · examples from saved phrases")
                    .font(.system(size: max(9, fontSizes.areaC * 0.8)))
                    .foregroundStyle(.tertiary)
            }
        } label: {
            Label("Structure / Radicals", systemImage: "square.grid.3x3")
                .font(.system(size: max(10, fontSizes.areaC * 0.85), weight: .semibold))
        }
    }

    // Radical glyphs bright, names/meanings dim — mirrors Area C's
    // colour-coded Structure line so `目 · 目 — eye` and
    // `Parts: 手 + 目` parse at a glance. Hanzi glyphs scale with Hanzi Size;
    // pinyin, meanings and labels scale with Area C Size.
    private func radicalText(_ entry: ChineseRadicalEntry) -> Text {
        Text(entry.radical)
            .font(.system(size: fontSizes.hanzi, weight: .semibold))
            .foregroundColor(.primary)
            + Text(" · \(entry.radicalName) — \(entry.radicalMeaning)")
            .font(.system(size: fontSizes.areaC))
            .foregroundColor(.secondary)
    }

    private func partsText(_ entry: ChineseRadicalEntry) -> Text {
        var result = Text("Parts: ")
            .font(.system(size: fontSizes.areaC))
            .foregroundColor(.secondary)
        for (index, component) in entry.components.enumerated() {
            if index > 0 {
                result = result + Text(" + ")
                    .font(.system(size: fontSizes.areaC))
                    .foregroundColor(.secondary)
            }
            result = result + Text(component)
                .font(.system(size: fontSizes.hanzi, weight: .medium))
                .foregroundColor(.primary)
        }
        return result
    }

    private var radicalEntries: [ChineseRadicalEntry] {
        anchor.compactMap { character in
            guard character.unicodeScalars.contains(where: {
                (0x3400...0x4DBF).contains($0.value) ||
                (0x4E00...0x9FFF).contains($0.value) ||
                (0x20000...0x2A6DF).contains($0.value)
            }) else { return nil }
            return ChineseRadicalService.entry(for: String(character))
        }
    }

    private func savedExamples(for character: String) -> [String] {
        var seen = Set<String>()
        return store.phrases.compactMap { phrase -> String? in
            guard phrase.playbackSourceLanguage == "zh",
                  phrase.hanzi.contains(character),
                  phrase.hanzi != character else { return nil }

            if let badge = phrase.naturalnessBadge,
               badge.localizedCaseInsensitiveContains("Gibberish") ||
               badge.localizedCaseInsensitiveContains("Crap") {
                return nil
            }

            guard seen.insert(phrase.hanzi).inserted else { return nil }
            return phrase.hanzi
        }
        .sorted { $0.count < $1.count }
        .prefix(3)
        .map { $0 }
    }

    private func openGoogleExplanation(for suggestion: ChineseDriftSuggestion) {
        let prompt = HTGoogleAI.explainChineseWord(
            suggestion.word,
            pinyin: suggestion.pinyin,
            context: sourceContext,
            targetLanguageCode: areaBLanguage
        )
        HTGoogleAI.open(prompt: prompt)
    }

    private func openGoogleExplanation(for entry: ChineseRadicalEntry) {
        let prompt = HTGoogleAI.explainChineseCharacter(
            entry.character,
            pinyin: entry.pinyin,
            targetLanguageCode: areaBLanguage
        )
        HTGoogleAI.open(prompt: prompt)
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(5)
            .contentShape(Rectangle())
            .help("Drag to resize Explore")
            .accessibilityLabel("Resize Explore panel")
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let startSize = resizeStartSize ?? playbackSession.popoverSize
                        if resizeStartSize == nil {
                            resizeStartSize = startSize
                        }
                        onResize(CGSize(
                            width: startSize.width + value.translation.width,
                            height: startSize.height + value.translation.height
                        ))
                    }
                    .onEnded { _ in
                        resizeStartSize = nil
                    }
            )
    }

    private var groupSelectionKey: [String] {
        groups.map { group in
            "\(group.id)|\(group.suggestions.map(\.id).joined(separator: ";"))"
        }
    }

    private var selectableResults: [ExplorerSelectableResult] {
        groups.flatMap { group in
            group.suggestions.flatMap { suggestion in
                var results = [ExplorerSelectableResult(
                    id: resultID(for: group, suggestion: suggestion, kind: "word"),
                    suggestionID: suggestion.id,
                    text: suggestion.word
                )]
                if let example = suggestion.example {
                    results.append(ExplorerSelectableResult(
                        id: resultID(for: group, suggestion: suggestion, kind: "example"),
                        suggestionID: suggestion.id,
                        text: example
                    ))
                }
                return results
            }
        }
    }

    private var selectableResultKey: [String] {
        selectableResults.map(\.id)
    }

    private var selectedGlossLanguages: [String] {
        ["en", "ru", "fi"].filter { selectedAnalysisLanguages.contains($0) }
    }

    private var selectedTranslatedGlossLanguages: [String] {
        selectedGlossLanguages.filter { $0 != "en" }
    }

    private func displayedGloss(for suggestion: ChineseDriftSuggestion, language: String) -> String? {
        if language == "en" { return suggestion.definition }
        return translatedGlosses[suggestion.id]?[language]
    }

    private func resultTranslationTaskKey(for suggestion: ChineseDriftSuggestion) -> String {
        "\(suggestion.id)|\(selectedTranslatedGlossLanguages.joined(separator: ","))"
    }

    private func loadSelectedGlosses(for suggestion: ChineseDriftSuggestion) async {
        for language in selectedTranslatedGlossLanguages {
            guard !Task.isCancelled else { return }
            if let cached = store.explorerPlaybackTranslation(
                for: suggestion.word,
                sourceLanguage: "zh",
                targetLanguage: language
            ) {
                setTranslatedGloss(cached, for: suggestion, language: language)
                continue
            }

            do {
                let translation = try await TranslatorService.shared.translate(
                    text: suggestion.word,
                    from: "zh",
                    to: language
                )
                guard !Task.isCancelled else { return }
                store.saveExplorerPlaybackTranslation(
                    translation,
                    for: suggestion.word,
                    sourceLanguage: "zh",
                    targetLanguage: language
                )
                setTranslatedGloss(translation, for: suggestion, language: language)
            } catch {
                continue
            }
        }
    }

    private func setTranslatedGloss(
        _ gloss: String,
        for suggestion: ChineseDriftSuggestion,
        language: String
    ) {
        let trimmed = gloss.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var translations = translatedGlosses[suggestion.id] ?? [:]
        translations[language] = trimmed
        translatedGlosses[suggestion.id] = translations
    }

    private func resultID(
        for group: ChineseDriftGroup,
        suggestion: ChineseDriftSuggestion,
        kind: String
    ) -> String {
        "\(group.id)|\(suggestion.id)|\(kind)"
    }

    private func selectFirstResultIfNeeded() {
        guard selectedResultID == nil else { return }
        selectedResultID = selectableResults.first?.id
    }

    private func moveKeyboardSelection(by offset: Int) -> Bool {
        guard !isPlaying, !selectableResults.isEmpty else { return false }

        let currentIndex = selectableResults.firstIndex { $0.id == selectedResultID }
        let startIndex = currentIndex ?? (offset > 0 ? -1 : selectableResults.count)
        let nextIndex = min(max(startIndex + offset, 0), selectableResults.count - 1)
        let result = selectableResults[nextIndex]
        selectedResultID = result.id
        activeSuggestionID = result.suggestionID
        return true
    }

    private func chooseKeyboardSelection() -> KeyPress.Result {
        guard let result = selectableResults.first(where: { $0.id == selectedResultID }) else {
            return .ignored
        }
        onChoose(result.text)
        return .handled
    }

    private func selectAllSectionsIfNeeded() {
        guard !selectionInitialized, !groups.isEmpty else { return }
        selectedGroupIDs = Set(groups.map(\.id))
        selectionInitialized = true
    }

    private var selectedGroupCount: Int {
        groups.filter { selectedGroupIDs.contains($0.id) }.count
    }

    private var allSectionsSelectionSymbol: String {
        if !groups.isEmpty && selectedGroupCount == groups.count { return "checkmark.square.fill" }
        if selectedGroupCount > 0 { return "minus.square.fill" }
        return "square"
    }

    private var allSectionsHelp: String {
        if !groups.isEmpty && selectedGroupCount == groups.count {
            return "All sections selected. Click to clear the selection."
        }
        if selectedGroupCount > 0 {
            return "Some sections selected. Click to select all sections."
        }
        return "No sections selected. Click to select all sections."
    }

    private func toggleAllSections() {
        if !groups.isEmpty && selectedGroupCount == groups.count {
            selectedGroupIDs = []
        } else {
            selectedGroupIDs = Set(groups.map(\.id))
        }
    }

    private var selectedSuggestions: [ChineseDriftSuggestion] {
        uniqueSuggestions(from: groups.filter { selectedGroupIDs.contains($0.id) }.flatMap(\.suggestions))
    }

    private func selectionBinding(for group: ChineseDriftGroup) -> Binding<Bool> {
        Binding(
            get: { selectedGroupIDs.contains(group.id) },
            set: { isSelected in
                if isSelected {
                    selectedGroupIDs.insert(group.id)
                } else {
                    selectedGroupIDs.remove(group.id)
                }
            }
        )
    }

    private func uniqueSuggestions(from suggestions: [ChineseDriftSuggestion]) -> [ChineseDriftSuggestion] {
        var seen = Set<String>()
        return suggestions.filter { seen.insert($0.word).inserted }
    }

    private func play(_ suggestions: [ChineseDriftSuggestion]) {
        stopPlayback()
        let queue = uniqueSuggestions(from: suggestions)
        guard !queue.isEmpty else { return }
        playbackQueue = queue
        playbackSequence = []
        playbackIndex = 0
        isPaused = false
        isPreparingTranslations = true
        playbackSession.begin()
        isPlaying = true
        playbackRunID = UUID()
        preparePlaybackSequence(for: queue, runID: playbackRunID)
    }

    private func preparePlaybackSequence(for queue: [ChineseDriftSuggestion], runID: UUID) {
        let selectedLanguages = selectedGlossLanguages
        let selectedAreaBLanguage = areaBLanguage
        playbackPreparationTask?.cancel()
        playbackPreparationTask = Task { @MainActor in
            let sequence = await makePlaybackSequence(
                from: queue,
                selectedLanguages: selectedLanguages,
                areaBLanguage: selectedAreaBLanguage
            )
            guard !Task.isCancelled, isPlaying, playbackRunID == runID else { return }
            playbackSequence = sequence
            isPreparingTranslations = false
            playbackPreparationTask = nil
            guard !playbackSequence.isEmpty else {
                stopPlayback()
                return
            }
            speakNext(in: runID)
        }
    }

    private func pausePlayback() {
        guard isPlaying else { return }
        playbackRunID = UUID()
        isPlaying = false
        isPaused = true
        isPreparingTranslations = false
        playbackPreparationTask?.cancel()
        playbackPreparationTask = nil
        playbackSession.stop()
        hasKeyboardFocus = true
    }

    private func resumePlayback() {
        guard isPaused, !playbackQueue.isEmpty else { return }
        isPaused = false
        isPlaying = true
        playbackSession.begin()
        playbackRunID = UUID()
        if playbackSequence.isEmpty {
            isPreparingTranslations = true
            preparePlaybackSequence(for: playbackQueue, runID: playbackRunID)
        } else {
            speakNext(in: playbackRunID)
        }
    }

    private func speakNext(in runID: UUID) {
        guard isPlaying, playbackSession.isActive, playbackRunID == runID else { return }
        guard !playbackSequence.isEmpty else {
            stopPlayback()
            return
        }

        // Explorer playback behaves like the PV playlist: cycle through the
        // selected words until the user pauses or stops it.
        if playbackIndex >= playbackSequence.count { playbackIndex = 0 }

        let utterance = playbackSequence[playbackIndex]
        activeSuggestionID = utterance.suggestionID
        if let result = selectableResults.first(where: { $0.suggestionID == utterance.suggestionID }) {
            selectedResultID = result.id
        }
        onSpeak(
            utterance.text,
            utterance.language,
            utterance.voiceIdentifier,
            utterance.rate,
            playbackSession.id
        ) {
            DispatchQueue.main.async {
                guard isPlaying, playbackSession.isActive, playbackRunID == runID else { return }
                playbackIndex += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + utterance.pauseAfter) {
                    speakNext(in: runID)
                }
            }
        }
    }

    private func makePlaybackSequence(
        from suggestions: [ChineseDriftSuggestion],
        selectedLanguages: [String],
        areaBLanguage: String
    ) async -> [ExplorerPlaybackUtterance] {
        let repeatCount = max(1, min(store.phraseRepeatCount, 3))
        let rate = store.speechRate
        let playBefore = store.translationBeforeEnabled
        let playAfter = store.translationAfterEnabled
        let usePimsleur = store.pimsleurModeEnabled
        let randomizeChineseVoice = store.voiceMode == "Random"
        var sequence: [ExplorerPlaybackUtterance] = []

        for suggestion in suggestions {
            guard !Task.isCancelled else { break }
            let translations: [ExplorerPlaybackTranslation]
            if playBefore || playAfter {
                translations = await resolvePlaybackTranslations(
                    for: suggestion,
                    selectedLanguages: selectedLanguages,
                    areaBLanguage: areaBLanguage
                )
            } else {
                translations = []
            }
            let chineseVoice = chineseVoiceIdentifier(randomized: randomizeChineseVoice)

            if playBefore && !translations.isEmpty {
                for (index, translation) in translations.enumerated() {
                    sequence.append(ExplorerPlaybackUtterance(
                        suggestionID: suggestion.id,
                        text: translation.text,
                        language: translation.language,
                        voiceIdentifier: voiceIdentifier(for: translation.language, randomizedChinese: randomizeChineseVoice),
                        rate: rate,
                        pauseAfter: index == translations.count - 1 ? 1.5 : 0.4
                    ))
                }
            }

            if usePimsleur {
                sequence.append(ExplorerPlaybackUtterance(
                    suggestionID: suggestion.id,
                    text: suggestion.word,
                    language: "zh",
                    voiceIdentifier: chineseVoice,
                    rate: rate,
                    pauseAfter: 0.5
                ))

                let chunks = AppleChineseTokenizer.shared.tokenize(suggestion.word).filter { chunk in
                    chunk.unicodeScalars.contains {
                        CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                    }
                }
                if chunks.count > 1 {
                    var accumulated = ""
                    for chunk in chunks.reversed() {
                        accumulated = chunk + accumulated
                        sequence.append(ExplorerPlaybackUtterance(
                            suggestionID: suggestion.id,
                            text: accumulated,
                            language: "zh",
                            voiceIdentifier: chineseVoice,
                            rate: rate,
                            pauseAfter: 0.4
                        ))
                    }
                }
            }

            for repetition in 0..<repeatCount {
                let isLastRepetition = repetition == repeatCount - 1
                let pauseAfter = isLastRepetition && playAfter && !translations.isEmpty ? 1.5 : 0.4
                sequence.append(ExplorerPlaybackUtterance(
                    suggestionID: suggestion.id,
                    text: suggestion.word,
                    language: "zh",
                    voiceIdentifier: chineseVoice,
                    rate: rate,
                    pauseAfter: pauseAfter
                ))
            }

            if playAfter {
                for translation in translations {
                    sequence.append(ExplorerPlaybackUtterance(
                        suggestionID: suggestion.id,
                        text: translation.text,
                        language: translation.language,
                        voiceIdentifier: voiceIdentifier(for: translation.language, randomizedChinese: randomizeChineseVoice),
                        rate: rate,
                        pauseAfter: 0.4
                    ))
                }
            }
        }

        return sequence
    }

    private func resolvePlaybackTranslations(
        for suggestion: ChineseDriftSuggestion,
        selectedLanguages: [String],
        areaBLanguage: String
    ) async -> [ExplorerPlaybackTranslation] {
        var translations: [ExplorerPlaybackTranslation] = []

        for selectedLanguage in selectedLanguages {
            guard !Task.isCancelled else { break }
            let requestedLanguage = selectedLanguage == "areaB" ? areaBLanguage : selectedLanguage
            let targetLanguage = String(requestedLanguage.lowercased().prefix(2))
            let text: String

            if targetLanguage == "en" {
                text = suggestion.definition
            } else if targetLanguage == "zh" {
                text = suggestion.word
            } else if let cached = store.explorerPlaybackTranslation(
                for: suggestion.word,
                sourceLanguage: "zh",
                targetLanguage: targetLanguage
            ) {
                text = cached
            } else {
                do {
                    let translated = try await TranslatorService.shared.translate(
                        text: suggestion.word,
                        from: "zh",
                        to: targetLanguage
                    )
                    guard !Task.isCancelled else { break }
                    text = translated
                    store.saveExplorerPlaybackTranslation(
                        translated,
                        for: suggestion.word,
                        sourceLanguage: "zh",
                        targetLanguage: targetLanguage
                    )
                } catch {
                    continue
                }
            }

            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                translations.append(ExplorerPlaybackTranslation(text: trimmed, language: targetLanguage))
            }
        }

        return translations
    }

    private func voiceIdentifier(for language: String, randomizedChinese: Bool) -> String? {
        if language.lowercased().hasPrefix("zh") {
            return chineseVoiceIdentifier(randomized: randomizedChinese)
        }
        return voiceIdentifierForLanguage(language)
    }

    private func chineseVoiceIdentifier(randomized: Bool) -> String? {
        guard randomized else { return voiceIdentifierForLanguage("zh") }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language.lowercased().hasPrefix("zh")
                && !$0.identifier.contains("com.apple.eloquence")
            }
            .randomElement()?.identifier ?? voiceIdentifierForLanguage("zh")
    }

    private func stopPlayback() {
        playbackRunID = UUID()
        playbackPreparationTask?.cancel()
        playbackPreparationTask = nil
        isPlaying = false
        isPaused = false
        isPreparingTranslations = false
        playbackQueue = []
        playbackSequence = []
        playbackIndex = 0
        activeSuggestionID = nil
        playbackSession.stop()
        hasKeyboardFocus = true
    }
}
