import SwiftUI
import AppKit
import AVFoundation
import Combine

private enum AreaCMode: Hashable {
    case breakdown
    case train
    case notes
}

private struct YouTubeClipMoment: Equatable {
    let seconds: Int
    let videoID: String

    var timestampedURL: URL? {
        SafariYouTubeTimestampService.timestampURL(videoID: videoID, seconds: seconds)
    }
}

struct ContentView: View {
    // Each window gets its own separate instance of HTModel
    @StateObject private var model = HTModel()
    @ObservedObject private var phraseStore = PhraseStore.shared
    @ObservedObject private var linkState = WindowLinkState.shared
    @ObservedObject private var inputManager = GlobalInputManager.shared
    @Environment(\.openWindow) private var openWindow

    // Per-window tracking for window level (Stay-On-Top)
    @State private var isShowingClearAllConfirmation = false
    @State private var isShowingYouTubeTimestampError = false
    @State private var youTubeTimestampErrorMessage = ""
    // Exact YouTube start captured when ⌘R begins a timestamped capture;
    // promoted to `pendingYouTubeClip` only if that capture stops with text.
    @State private var isYouTubeClipRecording = false
    @State private var capturedYouTubeStart: YouTubeClipMoment?
    @State private var pendingYouTubeClip: YouTubeClipMoment?
    @State private var isWindowVisible = false
    // Live Safari YouTube clock, polled every 1.5s while visible.
    @State private var liveVideoID: String?
    @State private var liveCurrentSeconds: Int?
    @State private var liveDurationSeconds: Int?
    @State private var liveYouTubePollFailures = 0
    /// Bumped on every user nudge so an in-flight older poll cannot overwrite
    /// the just-seeked time with a stale reading.
    @State private var youtubeStateRevision = 0
    @State private var newTargetPlaylistName = ""
    @State private var isCreatingTargetPlaylist = false
    // Dynamic height states for Area A and Area B
    @State private var areaAHeight: CGFloat = 28
    @State private var areaBHeight: CGFloat = 36
    @State private var areaAContentHeight: CGFloat = 28
    @State private var areaBContentHeight: CGFloat = 28
    @State private var areaCAutoContentHeight: CGFloat = 0
    @State private var areaCNotesContentHeight: CGFloat = 28
    // Approximate fixed controls (incl. the slim YouTube clip row above
    // Area A, now a single line with an inline Save pill) plus Area C's minimum footprint.
    private let fixedLayoutHeightReserve: CGFloat = 278
    private let minimumAreaCBodyHeight: CGFloat = 120

    private func editorHeightCaps(forAvailableHeight availableHeight: CGFloat) -> (areaA: CGFloat, areaB: CGFloat) {
        let minimumHeight: CGFloat = 28
        let demandA = max(minimumHeight, areaAContentHeight)
        let demandB = max(minimumHeight, areaBContentHeight)
        let totalDemand = demandA + demandB
        guard totalDemand > availableHeight else { return (demandA, demandB) }

        let extraDemandA = demandA - minimumHeight
        let extraDemandB = demandB - minimumHeight
        let totalExtraDemand = extraDemandA + extraDemandB
        guard totalExtraDemand > 0 else { return (minimumHeight, minimumHeight) }

        let extraHeightBudget = max(0, availableHeight - (minimumHeight * 2))
        let areaAShare = extraHeightBudget * (extraDemandA / totalExtraDemand)
        let areaBShare = extraHeightBudget - areaAShare
        return (minimumHeight + areaAShare, minimumHeight + areaBShare)
    }

    // Area C shows the automated breakdown, the character train, or the
    // user's own grammar notes.
    @State private var areaCMode: AreaCMode = .breakdown
    @State private var trainRefreshToken = 0
    @State private var showingHistoryPopover = false
    @State private var showingProcessPopover = false
    @State private var areaCVisible = true

    // MARK: - Extracted UI Helpers for Compiler Optimization
    
    @ViewBuilder
    private var waveformMenuLabel: some View {
        Image(systemName: model.isSystemAudioActive ? "waveform.circle.fill" : "waveform")
            .foregroundStyle(model.isSystemAudioActive ? Color.red : Color.primary)
            .symbolEffect(.variableColor, isActive: model.isSystemAudioActive)
            .frame(width: 20, alignment: .center)
            .padding(4)
            .contentShape(Rectangle())
    }

    /// Target-playlist selector, ⌘R YouTube-capture toggle pill, live Safari
    /// YouTube clock, and inline Save pill. Lives on a slim row in the main
    /// body directly above Area A — deliberately not in the window toolbar or
    /// the crowded Area A header, where titlebar overflow / header hit-testing
    /// could swallow clicks on the borderless Menu at narrow window widths.
    private var clipTogglePill: some View {
        let enabled = inputManager.isYouTubeCaptureHotKeyEnabled
        return Button {
            inputManager.isYouTubeCaptureHotKeyEnabled.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: enabled ? "bolt.circle.fill" : "bolt.circle")
                Text("⌘R")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(enabled ? Color.orange : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(enabled ? Color.orange.opacity(0.16) : Color.secondary.opacity(0.08)))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help(
            enabled
                ? "⌘R YouTube capture ON: outside HT Main, ⌘R starts/stops timestamped System Audio capture. Click to turn off."
                : "⌘R YouTube capture OFF: click to enable global ⌘R while outside HT Main."
        )
        .accessibilityLabel("Toggle global Command R YouTube capture")
    }

    private var youtubeClockLabel: some View {
        let label = liveTimestampLabel ?? "--:-- / --:--"
        return Text(label)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(liveTimestampLabel == nil ? Color.secondary.opacity(0.6) : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .help("Live Safari YouTube position; refreshes every 1.5 seconds while HT Main is visible")
            .accessibilityLabel("Safari YouTube timestamp \(liveTimestampLabel ?? "unavailable")")
    }

    private var canNudgeYouTube: Bool { liveDurationSeconds != nil }

    private func youtubeNudgeButton(label: String, delta: Double) -> some View {
        Button { nudgeYouTube(by: delta) } label: {
            Text(label)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(canNudgeYouTube ? Color.primary : Color.secondary.opacity(0.45))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.secondary.opacity(0.1)))
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(!canNudgeYouTube)
        .help("\(label) in Safari YouTube (⌥\(delta < 0 ? "←" : "→"))")
        .accessibilityLabel(delta < 0 ? "Nudge YouTube back 1 second" : "Nudge YouTube forward 1 second")
    }

    @ViewBuilder
    private var pendingSavePill: some View {
        if let pending = pendingYouTubeClip {
            Button { commitPendingYouTubeClip() } label: {
                Text("Save @ \(formattedClipTimestamp(pending.seconds)) (⌘↩)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.green.opacity(0.16)))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Save this phrase to \(recordTargetPlaylistName()) with the YouTube start timestamp")
            .accessibilityLabel("Save phrase with YouTube timestamp")
        }
    }

    @ViewBuilder
    private var recordToPlaylistControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Menu {
                    Button("Phrase Vault (General)") { phraseStore.activeTargetPlaylistID = nil }
                    Divider()
                    ForEach(phraseStore.playlists) { playlist in
                        Button(playlist.name) { phraseStore.activeTargetPlaylistID = playlist.id }
                    }
                    Divider()
                    Button("New Playlist…") { isCreatingTargetPlaylist.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text(recordTargetPlaylistName())
                            .lineLimit(1)
                            .frame(maxWidth: 110, alignment: .leading)
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .help("Target playlist for YouTube clip saves")

                clipTogglePill
                youtubeClockLabel
                youtubeNudgeButton(label: "-1s", delta: -1)
                youtubeNudgeButton(label: "+1s", delta: 1)
                pendingSavePill
                Spacer(minLength: 0)
            }

            if isCreatingTargetPlaylist {
                TextField("Playlist name", text: $newTargetPlaylistName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .onSubmit {
                        let name = newTargetPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        let pl = phraseStore.createPlaylist(name: name)
                        phraseStore.activeTargetPlaylistID = pl.id
                        newTargetPlaylistName = ""
                        isCreatingTargetPlaylist = false
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private var resetButtonLabel: some View {
        Image(systemName: "arrow.counterclockwise")
            .font(.caption)
            .foregroundStyle(.red.opacity(0.85))
            .padding(4)
            .background(Circle().fill(Color.red.opacity(0.1)))
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var microphoneButton: some View {
        Button(action: model.toggleMicrophone) {
            Image(systemName: model.isMicActive ? "mic.fill" : "mic")
                .foregroundStyle(model.isMicActive ? Color.red : Color.primary)
                // No symbolEffect here: effects can change the symbol's
                // measured size when active, shifting siblings on toggle.
                // Fixed slot: mic/mic.fill glyphs differ slightly in width,
                // and changing them must not re-measure the whole row.
                .frame(width: 18, alignment: .center)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.speechState == .processing)
        .help(microphoneHelp)
    }

    @ViewBuilder
    private var areaASpeakerButton: some View {
        Button(action: model.speakAreaA) {
            Image(systemName: "speaker.wave.2.fill")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Speak Area A")
    }

    @ViewBuilder
    private var googleExplanationButton: some View {
        Button(action: searchAreaAWithGoogleAI) {
            Image(systemName: "magnifyingglass")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Explain Area A with Google AI")
    }

    @ViewBuilder
    private var areaBGoogleExplanationButton: some View {
        Button(action: searchAreaBWithGoogleAI) {
            Image(systemName: "magnifyingglass")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.areaB.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Explain Area B with Google AI")
    }

    /// Opens YouTube's own results page for the area's text in the default
    /// browser — same zero-key pattern as the Google buttons (HT only
    /// builds the URL; native-language videos match the query language).
    /// Fixed icon slot so the narrow header rows don't shift.
    @ViewBuilder
    private var youtubeSearchButtonA: some View {
        Button(action: { HTGoogleAI.openYouTube(prompt: model.areaA) }) {
            Image(systemName: "play.rectangle")
                .frame(width: 18, alignment: .center)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Search Area A on YouTube")
    }

    @ViewBuilder
    private var areaBYouTubeSearchButton: some View {
        Button(action: { HTGoogleAI.openYouTube(prompt: model.areaB) }) {
            Image(systemName: "play.rectangle")
                .frame(width: 18, alignment: .center)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .disabled(model.areaB.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Search the Area B translation on YouTube")
    }

    @ToolbarContentBuilder
    private var windowToolbarControls: some ToolbarContent {
        // Pin lives in its own navigation item (not the trailing group,
        // which macOS collapses into the overflow menu at narrow widths):
        // pinned-vs-not is important behavioural state and must stay
        // visible. It occupies the slot formerly held by the decorative
        // brain logo, which did nothing. The title truncates before this
        // item drops.
        ToolbarItem(placement: .navigation) {
            PinToggleButton()
        }

        ToolbarItemGroup(placement: .primaryAction) {
            PopoverFontSizeButton(
                hanziFontSize: $model.hanziFontSize,
                latinFontSize: $model.latinFontSize,
                areaCFontSize: $model.areaCFontSize,
                areaCVisible: $areaCVisible,
                speechRate: $phraseStore.speechRate
            )

            Menu {
                Button {
                    openPhraseVaultFromThisWindow()
                } label: {
                    Label("Open Phrase Vault", systemImage: "books.vertical")
                }

                Divider()

                Button {
                    saveCurrentPhraseToVault()
                } label: {
                    Label("Save phrase (Area A) with notes", systemImage: "bookmark")
                }
                .disabled(model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Saves Area A and notes. Area B is a view of the phrase in a chosen language; use the Vault pencil when you want to store a specific translation.")
            } label: {
                Image(systemName: linkState.activeWindowID == model.windowID ? "books.vertical.fill" : "books.vertical")
                    .foregroundStyle(linkState.activeWindowID == model.windowID ? Color.accentColor : Color.primary)
            } primaryAction: {
                openPhraseVaultFromThisWindow()
            }
            .menuStyle(.borderlessButton)
            .pointingHandCursor()
            .accessibilityLabel("Open Phrase Vault")
            .help("Click to open Phrase Vault. Right-click for save actions.")

            Button {
                saveCurrentPhraseWithYouTubeTimestamp()
            } label: {
                Image(systemName: "link.badge.plus")
                    .foregroundStyle(Color.accentColor)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .disabled(model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Capture paused YouTube spot")
            .help("Capture the exact paused YouTube spot and save it with this phrase")

            Button {
                requestClearAll()
            } label: {
                Image(systemName: "bolt.fill")
                    .foregroundStyle(.orange)
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .help("Clear all current areas and notes (⌘X with no text selected to cut)")
        }
    }

    // Button + popover instead of Menu: NSMenuButton's intrinsic width
    // varies with window focus, which (via content-size window fitting)
    // made this row's spacing jump. Fixed icon slots keep it deterministic.
    private var soundSourceMenu: some View {
        HStack(spacing: 2) {
            Button(action: model.toggleSystemAudio) {
                waveformMenuLabel
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .disabled(model.speechState == .processing)
            .help(waveformHelpText)

            Button {
                showingProcessPopover = true
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .frame(width: 10, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .disabled(model.speechState == .processing)
            .help("Select sound source")
        }
        .popover(isPresented: $showingProcessPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Select Sound Source")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)

                Divider()

                let processes = model.processController.processes
                if processes.isEmpty {
                    Text("No active audio apps found")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                } else {
                    ForEach(processes, id: \.id) { process in
                        Button {
                            model.selectAndStartSystemAudio(process: process)
                            showingProcessPopover = false
                        } label: {
                            HStack(spacing: 6) {
                                Text(process.name)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                                if model.selectedProcess?.id == process.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                            .frame(width: 200, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }
            }
            .padding(6)
        }
    }

    // MARK: - Sub-View Builders for Body Breakdown

    @ViewBuilder
    private func areaAGroup(maxEditorHeight: CGFloat, availableWidth: CGFloat) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                if let stepIndex = model.chunkStepIndex {
                    Text("Chunk \(stepIndex + 1)/\(model.chunkStepTotal) · ←/→ step · Esc exit")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Chunk step mode: ←/→ speak one chunk at a time; Esc exits")
                }
                ScriptAwareTextEditor(
                    text: $model.areaA,
                    highlightedRange: model.areaASpeechHighlightRange,
                    pronunciationSegments: model.micPronunciationSegments,
                    hanziSize: model.hanziFontSize,
                    latinSize: model.latinFontSize,
                    placeholder: "Type or capture text here...",
                    windowID: model.windowID,
                    focusNotificationName: "MakeAreaATextViewFirstResponder",
                    onSelectionChange: { model.areaASelection = $0 },
                    onEditingEnded: { model.recordAreaAHistory() },
                    onEscapeToCommit: { handleEscapeKey() },
                    naturalHeight: $areaAContentHeight,
                    maxHeight: maxEditorHeight,
                    dynamicHeight: $areaAHeight
                )
                .frame(height: areaAHeight)
                .padding(.vertical, -2)

                if !model.micPronunciationSegments.isEmpty {
                    let low = model.micPronunciationSegments.filter { $0.isLowConfidence }
                    if low.isEmpty {
                        let confidences = model.micPronunciationSegments.map { $0.confidence }
                        let shownConfidence: String = {
                            let valid = confidences.filter { $0 > 0 }
                            if valid.isEmpty { return "confidence n/a" }
                            let lo = Int((valid.min()! * 100).rounded())
                            let hi = Int((valid.max()! * 100).rounded())
                            return lo == hi ? "confidence \(lo)%" : "confidence \(lo)–\(hi)%"
                        }()
                        Text("Mic recognition: \(model.micPronunciationSegments.count) segments · \(shownConfidence) · hover words for details")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .help("Pronunciation metadata is attached to mic-dictated words. Hover a word to see what was heard and confidence.")
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(low) { seg in
                                    MicPronunciationFeedbackItem(
                                        segment: seg,
                                        onSpeak: { text in
                                            model.previewPronunciationAlternative(text)
                                        },
                                        onApply: { alternative in
                                            model.applyPronunciationAlternative(alternative, for: seg)
                                        }
                                    )
                                }
                            }
                            .padding(.vertical, 1)
                        }
                        .help("Low-confidence mic segments. Click an alternative to replace the heard word in Area A; use the speaker to hear it. Text is selectable for copy.")
                    }
                }
            }
        } label: {
            HStack(spacing: availableWidth < 430 ? 4 : 8) {
                LanguagePickerMenu(
                    selection: $model.sourceLanguage,
                    languages: model.supportedLanguages,
                    help: "Source language",
                    availableWidth: availableWidth
                )

                googleExplanationButton
                youtubeSearchButtonA

                Button {
                    ScreenRegionOCRService.shared.startSelection()
                } label: {
                    Image(systemName: "viewfinder")
                        .frame(width: 18, alignment: .center)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Screen Region OCR (⌥⌘§): drag over a screen region to read Chinese/Russian text offline")
                .accessibilityLabel("Screen Region OCR")

                Button {
                    showingHistoryPopover = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .frame(width: 18, alignment: .center)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Recent Area A phrases (up to 5); use Up/Down to browse")
                .popover(isPresented: $showingHistoryPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if model.recentAreaAPhrases.isEmpty {
                            Text("No recent phrases")
                                .foregroundStyle(.secondary)
                                .padding(6)
                        } else {
                            ForEach(model.recentAreaAPhrases, id: \.self) { phrase in
                                Button {
                                    model.restoreAreaAHistoryPhrase(phrase)
                                    showingHistoryPopover = false
                                } label: {
                                    Text(historyMenuLabel(for: phrase))
                                        .lineLimit(1)
                                        .frame(width: 260, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .pointingHandCursor()
                                .help(phrase)
                            }
                        }
                    }
                    .padding(6)
                }
                
                Spacer()

                soundSourceMenu
                microphoneButton

                Button {
                    model.clear()
                } label: {
                    resetButtonLabel
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Stop listening and clear Area A")

                PopoverVoiceSelectorButton(
                    language: model.sourceLanguage,
                    selectedVoiceIdentifier: bindingForVoice(language: model.sourceLanguage)
                )
                areaASpeakerButton
            }
        }
    }

    @ViewBuilder
    private func areaBGroup(maxEditorHeight: CGFloat, availableWidth: CGFloat) -> some View {
        GroupBox {
          VStack(alignment: .leading, spacing: 2) {
            if let aiError = model.aiTranslationErrorMessage {
                Label(aiError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            if model.areaBIsAITranslation {
                Label("AI translation", systemImage: "sparkles")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }
            if let issue = model.translationPackIssue {
                VStack(alignment: .leading, spacing: 2) {
                    Label(packIssueMessage(issue), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("On-device translation is unavailable for this pair right now. Press ⌘⇧A for AI translation, or enable the required system language features and try again.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
            ScriptAwareTextEditor(
                text: $model.areaB,
                highlightedRange: model.areaBSpeechHighlightRange,
                hanziSize: model.hanziFontSize,
                latinSize: model.latinFontSize,
                placeholder: "Translation output...",
                windowID: model.windowID,
                focusNotificationName: nil,
                onEscapeToCommit: { handleEscapeKey() },
                naturalHeight: $areaBContentHeight,
                maxHeight: maxEditorHeight,
                dynamicHeight: $areaBHeight
            )
            .frame(height: areaBHeight)
            .padding(.vertical, -2)
            .overlay(alignment: .topTrailing) {
                if model.isAreaBTranslationInProgress {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .frame(width: 14, height: 14)
                        Text("Translating…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .padding(4)
                    .accessibilityElement(children: .combine)
                    .help("Translating the current Area A text into Area B")
                }
            }
          }
        } label: {
            HStack(spacing: availableWidth < 430 ? 4 : 8) {
                LanguagePickerMenu(
                    selection: $model.targetLanguage,
                    languages: model.supportedLanguages,
                    help: "Target language",
                    availableWidth: availableWidth
                )
                areaBGoogleExplanationButton
                areaBYouTubeSearchButton

                Button {
                    model.swapTranslationDirection()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Swap source and target")
                
                // One-time AI translation (manual press only; offline is default)
                Button {
                    model.aiTranslateAreaBOnce()
                } label: {
                    if model.isAITranslationInProgress {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 18, alignment: .center)
                    } else {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18, alignment: .center)
                    }
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .disabled(
                    model.isAITranslationInProgress
                        || model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .help("AI-translate Area A once with OpenRouter (free tier, Keychain key; cached per text) (⌘⇧A). Offline translation stays the default. Requests sent today: \(OpenRouterTranslationService.shared.todaysRequestCount) · tokens: \(OpenRouterTranslationService.shared.todaysTokenCount)\(model.openRouterQuotaSummary.map { " · \($0)" } ?? "")")

                // Broken Phone Mode Toggle
                Button {
                    model.enableBrokenPhoneSwap.toggle()
                } label: {
                    Image(systemName: model.enableBrokenPhoneSwap ? "waveform.path.badge.plus" : "waveform.path")
                        .foregroundStyle(model.enableBrokenPhoneSwap ? Color.accentColor : Color.secondary)
                        .frame(width: 20, alignment: .center)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help(model.enableBrokenPhoneSwap ? "Broken Phone Swap: ON" : "Broken Phone Swap: OFF")
                
                Spacer()
                
                HStack(spacing: 10) {
                    PopoverVoiceSelectorButton(
                        language: model.targetLanguage,
                        selectedVoiceIdentifier: bindingForVoice(language: model.targetLanguage)
                    )
                    Button {
                        model.stopListening()
                        model.speakAreaB()
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .disabled(model.areaB.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Speak Area B")
                }
            }
        }
    }

    @ViewBuilder
    private func areaCGroup(desiredBodyHeight: CGFloat, headerAvailableWidth: CGFloat) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                if let issue = model.analysisTranslationIssue, areaCMode != .notes {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }

                ZStack {
                    ScriptAwareTextEditor(
                        text: $model.notes,
                        hanziSize: model.hanziFontSize,
                        latinSize: model.latinFontSize,
                        respectsHanziSize: false,
                        placeholder: "Add grammar notes here...",
                        windowID: model.windowID,
                        focusNotificationName: nil,
                        onEscapeToCommit: { handleEscapeKey() },
                        naturalHeight: $areaCNotesContentHeight
                    )
                    .opacity(areaCMode == .notes ? 1 : 0)
                    .accessibilityHidden(areaCMode != .notes)

                    SelectableAnalysisTextView(model: model, contentHeight: $areaCAutoContentHeight)
                        .opacity(areaCMode == .breakdown ? 1 : 0)
                        .accessibilityHidden(areaCMode != .breakdown)

                    if areaCMode == .breakdown,
                       model.selectedAnalysisLanguages.isEmpty,
                       !model.sourceLanguage.hasPrefix("ru"),
                       model.canRefreshAreaCAnalysis {
                        Text("No breakdown language selected")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.top, 2)
                    }

                    if areaCMode == .train {
                        ChineseTrainView(model: model, refreshToken: trainRefreshToken)
                            .accessibilityHidden(false)
                    }
                }
                .frame(height: desiredBodyHeight)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } label: {
            areaCHeaderRow(availableWidth: headerAvailableWidth)
        }
    }

    /// One row of the Area C header. The analyzing indicator is always a
    /// zero-layout-effect overlay; below 560pt the mode picker has a fixed
    /// 168pt width and the language pills absorb compression, so the row
    /// (and window fitting) is identical on every Area C tab.
    private func areaCHeaderRow(availableWidth: CGFloat) -> some View {
            HStack(spacing: availableWidth < 430 ? 4 : 8) {
                if areaCMode == .notes {
                    Text("User Grammar & Notes")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                } else if model.sourceLanguage.hasPrefix("ru") {
                    Label("Russian grammar", systemImage: "text.book.closed")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .help("Case endings and preposition patterns for the Russian text in Area A")
                    if model.canRefreshAreaCAnalysis {
                        areaCRefreshButton
                    }
                } else {
                    AreaCLanguageSelectorView(selectedLanguages: $model.selectedAnalysisLanguages)
                        .layoutPriority(availableWidth < 560 ? -1 : 0)

                    if areaCMode == .breakdown {
                        Button {
                            model.breakdownToCharacters.toggle()
                        } label: {
                            Image(systemName: model.breakdownToCharacters ? "text.below.photo" : "square.grid.2x2")
                                .frame(width: 18, alignment: .center)
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .font(.caption)
                        .help(model.breakdownToCharacters ? "Full breakdown with radicals active" : "Compound-level breakdown active")
                    }

                    if model.canRefreshAreaCAnalysis {
                        areaCRefreshButton
                    }
                }

                Spacer()

                if availableWidth < 560 {
                    // Fixed width when narrow: a flexible picker fills
                    // whatever the (mode-dependent) left side leaves, so it
                    // displayed a different width on every Area C tab.
                    areaCModePicker(fixed: false)
                        .frame(width: 168)
                        .layoutPriority(2)
                } else {
                    areaCModePicker(fixed: true)
                }
            }
            .onChange(of: model.sourceLanguage) { _, newValue in
                if newValue.hasPrefix("ru"), areaCMode == .train {
                    areaCMode = .breakdown
                }
            }
            // The analyzing indicator is always a pure overlay (centered on
            // the row) with no layout effect, so starting/finishing an
            // analysis cannot change this row's fitting width, resize the
            // window, or make other rows jump.
            .overlay(alignment: .center) {
                if model.isAreaCAnalysisInProgress, areaCMode != .train {
                    if availableWidth >= 560 {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                                .frame(width: 14, height: 14)
                            Text("Analyzing…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule())
                        .accessibilityElement(children: .combine)
                        .help("Generating the Area C analysis for the current text")
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .frame(width: 14, height: 14)
                            .accessibilityElement(children: .combine)
                            .help("Generating the Area C analysis for the current text")
                    }
                }
            }
    }

    private func selectAreaCMode(_ mode: AreaCMode) {
        if mode == areaCMode, areaCVisible {
            areaCVisible = false
        } else {
            areaCMode = mode
            areaCVisible = true
        }
    }

    private func areaCModePicker(fixed: Bool = true) -> some View {
        let modes: [(AreaCMode, String)] = {
            var result: [(AreaCMode, String)] = [(.breakdown, "Breakdown")]
            if !model.sourceLanguage.hasPrefix("ru") {
                result.append((.train, "Train"))
            }
            result.append((.notes, "Notes"))
            return result
        }()

        return HStack(spacing: 0) {
            ForEach(Array(modes.enumerated()), id: \.element.0) { index, item in
                let selected = item.0 == areaCMode && areaCVisible
                Button {
                    selectAreaCMode(item.0)
                } label: {
                    Text(item.1)
                        .font(.caption)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 8)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .background(selected ? Color.accentColor.opacity(0.18) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < modes.count - 1 {
                    Divider().frame(height: 16)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .fixedSize(horizontal: fixed, vertical: false)
        .help("Switch Area C mode. Press the selected tab again to hide Area C.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Area C mode")
    }

    private var areaCRefreshButton: some View {
        Button {
            if areaCMode == .train {
                trainRefreshToken &+= 1
            } else {
                model.refreshAreaCAnalysis()
            }
        } label: {
            Image(systemName: "arrow.clockwise")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .font(.caption)
        .disabled(model.isAreaCAnalysisInProgress)
        .help(areaCMode == .train
              ? "Build another train from the same phrase"
              : "Re-run the Area C analysis for the Chinese or Russian text in Area A or B")
    }

    var body: some View {
        let mainContent = GeometryReader { geometry in
            let isBreakdownEmpty = model.areaC.isEmpty && model.russianAreaC.isEmpty
            let effectiveMinimumAreaCBodyHeight: CGFloat = {
                if !areaCVisible { return 0 }
                switch areaCMode {
                case .notes: return 28
                case .train: return minimumAreaCBodyHeight
                case .breakdown: return isBreakdownEmpty ? 36 : minimumAreaCBodyHeight
                }
            }()
            let visibleAreaCContentHeight: CGFloat = {
                if !areaCVisible { return 0 }
                switch areaCMode {
                case .notes: return areaCNotesContentHeight
                case .train: return 214
                case .breakdown: return isBreakdownEmpty ? effectiveMinimumAreaCBodyHeight : areaCAutoContentHeight
                }
            }()
            let totalReservedWhenVisible = fixedLayoutHeightReserve + max(0, visibleAreaCContentHeight - minimumAreaCBodyHeight)
            let totalReservedWhenHidden = fixedLayoutHeightReserve - minimumAreaCBodyHeight
            let reserved = areaCVisible ? totalReservedWhenVisible : totalReservedWhenHidden
            let availableForEditors = max(0, geometry.size.height - reserved)
            let expandedEditorCaps = editorHeightCaps(forAvailableHeight: availableForEditors)
            let plannedEditorHeight =
                min(max(28, areaAContentHeight), expandedEditorCaps.areaA) +
                min(max(28, areaBContentHeight), expandedEditorCaps.areaB)
            let maximumAreaCBodyHeight = areaCVisible ? max(
                effectiveMinimumAreaCBodyHeight,
                geometry.size.height - (fixedLayoutHeightReserve - minimumAreaCBodyHeight) - plannedEditorHeight
            ) : 0
            let desiredAreaCBodyHeight = areaCVisible ? min(
                max(visibleAreaCContentHeight, minimumAreaCBodyHeight),
                maximumAreaCBodyHeight
            ) : 0

            VStack(spacing: 4) {
                recordToPlaylistControls
                areaAGroup(maxEditorHeight: expandedEditorCaps.areaA, availableWidth: model.windowContentWidth)
                if let message = model.permissionErrorMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                }
                areaBGroup(maxEditorHeight: expandedEditorCaps.areaB, availableWidth: model.windowContentWidth)
                if areaCVisible {
                    areaCGroup(desiredBodyHeight: desiredAreaCBodyHeight, headerAvailableWidth: model.windowContentWidth)
                } else {
                    HStack {
                        Spacer()
                        areaCModePicker(fixed: true)
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .toolbar {
            windowToolbarControls
        }

        let withDialogs = mainContent
            .confirmationDialog(
                "Clear all current content?",
                isPresented: $isShowingClearAllConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear All", role: .destructive) {
                    model.clearAll()
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears Areas A, B, and C plus your notes. Saved phrases in Phrase Vault are not affected.")
            }
            .alert("Couldn’t save YouTube spot", isPresented: $isShowingYouTubeTimestampError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(youTubeTimestampErrorMessage)
            }

        let withLifecycleObservers = withDialogs
        .background(
            WindowAccessor(model: model) {
                linkState.activeWindowID = model.windowID
            }
            .frame(width: 0, height: 0)
        )
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("LoadPhraseToAreaA"))) { notification in
            handleLoadPhraseToAreaA(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTPlaybackRangeForAreaA"))) { notification in
            handlePlaybackRangeForAreaA(notification)
        }
        .onReceive(linkState.areaARequestSignal) { _ in
            consumePendingAreaARequest()
        }
        .onChange(of: linkState.activeWindowID) { _, _ in
            consumePendingAreaARequest()
        }
        .onChange(of: areaCVisible) { _, visible in
            model.isAreaCVisible = visible
            if visible {
                // Analyse the current text once on reveal; while hidden the
                // model skipped the analyser to save resources.
                model.refreshAreaCAnalysis()
            }
        }
        .onChange(of: model.captureMode) { oldMode, newMode in
            NotificationCenter.default.post(
                name: Notification.Name("HTCaptureStateChanged"),
                object: CaptureStateChange(windowID: model.windowID, isCapturing: newMode != .idle)
            )
            if oldMode != .idle && newMode == .idle {
                resolveStoppedYouTubeClip()
            } else if oldMode == .idle && newMode != .idle {
                // Any new capture (plain ⌘M, waveform, mic) invalidates an old pending save.
                clearPendingYouTubeClip()
            }
        }
        .onChange(of: pendingYouTubeClip) { _, pending in
            inputManager.setYouTubePendingCommitAvailable(
                pending != nil,
                windowID: model.windowID
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTAreaAExternallyReplaced"))) { notification in
            guard notification.object as? UUID == model.windowID else { return }
            clearPendingYouTubeClip()
        }
        // Live Safari clock: 1.5s poll while this HT Main is visible and Safari runs.
        .task(id: isWindowVisible) {
            guard isWindowVisible else {
                clearLiveYouTubeTimestamp()
                return
            }
            while !Task.isCancelled, isWindowVisible {
                await refreshLiveYouTubeTimestamp()
                guard !Task.isCancelled, isWindowVisible else { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        .onAppear {
            isWindowVisible = true
            model.isAreaCVisible = areaCVisible
            consumePendingAreaARequest(bypassWindowCheck: true)
        }
        .onDisappear {
            isWindowVisible = false
            clearPendingYouTubeClip()
            isYouTubeClipRecording = false
            capturedYouTubeStart = nil
            clearLiveYouTubeTimestamp()
            model.exitChunkStepMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            handleWindowResignKey(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTAreaAEditorFocused"))) { notification in
            handleAreaAEditorFocused(notification)
        }

        return withLifecycleObservers
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTYouTubeTimeNudged"))) { notification in
            handleYouTubeTimeNudged(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTWindowCommand"))) { notification in
            handleWindowCommand(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTRemoteCommand"))) { notification in
            handleRemoteCommand(notification)
        }
    }

    private func handleWindowResignKey(_ notification: Notification) {
        // Losing focus on this HT Main window ends chunk step mode.
        guard let window = notification.object as? NSWindow,
              MainActor.assumeIsolated({ HTWindowController.shared.modelID(for: window) }) == model.windowID
        else { return }
        model.exitChunkStepMode()
    }

    private func handleAreaAEditorFocused(_ notification: Notification) {
        // Entering Area A editing ends chunk step mode.
        guard let window = notification.object as? NSWindow,
              MainActor.assumeIsolated({ HTWindowController.shared.modelID(for: window) }) == model.windowID
        else { return }
        model.exitChunkStepMode()
    }

    private func handleWindowCommand(_ notification: Notification) {
        guard let command = notification.object as? HTWindowCommand,
              command.targetWindowID == model.windowID else { return }
        switch command.command {
        case "TOGGLE_MIC":
            model.toggleMicrophone()
        case "TOGGLE_GLOBAL_AUDIO":
            if model.captureMode != .idle {
                model.stopListening()
            } else {
                model.toggleSystemAudio()
            }
        case "TOGGLE_YOUTUBE_CLIP":
            toggleYouTubeClipCapture()
        case "COMMIT_YOUTUBE_CLIP":
            commitPendingYouTubeClip()
        case "SPEAK_AREA_A":
            model.speakAreaA()
        case "SPEAK_AREA_B":
            model.stopListening()
            model.speakAreaB()
        default:
            break
        }
    }

    private func handleRemoteCommand(_ notification: Notification) {
        guard let command = notification.object as? String else { return }
        if command == "AI_TRANSLATE_ONCE" {
            model.aiTranslateAreaBOnce()
            return
        }
        if command == "STOP_LISTENING" {
            if model.captureMode != .idle {
                model.stopListening()
            }
            return
        }
        guard linkState.activeWindowID == model.windowID else { return }
        switch command {
        case "STEP_CHUNK_PREV":
            model.stepChunk(direction: -1)
        case "STEP_CHUNK_NEXT":
            model.stepChunk(direction: 1)
        case "STEP_MODE_EXIT":
            model.exitChunkStepMode()
        case "PHRASE_PREV":
            // With a PV playlist session feeding this window, ↑/↓ walk
            // the playlist; the playlist itself is the phrase history
            // then. Without one they browse recent Area A phrases.
            if PhraseStore.shared.currentlyPlayingPhraseID != nil {
                NotificationCenter.default.post(
                    name: Notification.Name("HTRemoteCommand"), object: "PREV")
            } else {
                model.browseAreaAHistory(direction: 1)
            }
        case "PHRASE_NEXT":
            if PhraseStore.shared.currentlyPlayingPhraseID != nil {
                NotificationCenter.default.post(
                    name: Notification.Name("HTRemoteCommand"), object: "NEXT")
            } else {
                model.browseAreaAHistory(direction: -1)
            }
        case "CLEAR_ALL":
            requestClearAll()
        default:
            break
        }
    }

    private func consumePendingAreaARequest(bypassWindowCheck: Bool = false) {
        let targetWindowID: UUID? = bypassWindowCheck ? nil : model.windowID
        if let text = linkState.takeAreaAText(for: targetWindowID) {
            model.notes = ""
            model.loadCapturedPhraseIntoAreaA(text)
        }
        if linkState.takeAreaAFocus(for: targetWindowID) {
            focusAreaA()
        }
    }

    private func focusAreaA() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NotificationCenter.default.post(
                name: Notification.Name("MakeAreaATextViewFirstResponder"),
                object: model.windowID
            )
        }
    }

    private func historyMenuLabel(for phrase: String) -> String {
        let singleLine = phrase.replacingOccurrences(of: "\n", with: " ")
        guard singleLine.count > 56 else { return singleLine }
        return String(singleLine.prefix(55)) + "…"
    }

    private var microphoneHelp: String {
        model.isMicActive ? "Stop microphone listening (⌘M / ⌥M)" : "Start microphone listening (⌘M / ⌥M)"
    }

    private var waveformHelpText: String {
        if model.isSystemAudioActive {
            return "Stop listening to \(model.selectedProcess?.name ?? "system audio")"
        } else if let process = model.selectedProcess {
            return "Listen to \(process.name). Click arrow to switch app."
        }
        return "Select audio source to start listening"
    }

    private func packIssueMessage(_ issue: TranslationPackIssue) -> String {
        let pair = "\(languageDisplayName(issue.source)) → \(languageDisplayName(issue.target))"
        switch issue.status {
        case .needsDownload:
            return "On-device translation for \(pair) is not available yet (often after a macOS update)."
        case .unsupported:
            return "On-device translation for \(pair) is not supported on this macOS version."
        case .installed:
            return "On-device translation for \(pair) failed."
        }
    }

    private func languageDisplayName(_ code: String) -> String {
        switch code.lowercased().split(separator: "-").first.map(String.init) ?? code {
        case "zh": return "Chinese"
        case "en": return "English"
        case "fi": return "Finnish"
        case "ru": return "Russian"
        case "sv": return "Swedish"
        default: return code
        }
    }

    private func requestClearAll() {
        if model.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.clearAll()
        } else {
            isShowingClearAllConfirmation = true
        }
    }

    private func openPhraseVaultFromThisWindow() {
        linkState.activeWindowID = model.windowID
        openWindow(id: "phrase_vault")
    }

    private func handleLoadPhraseToAreaA(_ notification: Notification) {
        if let payload = notification.object as? [String: Any],
           let targetWindowID = payload["windowID"] as? UUID,
           let text = payload["text"] as? String {
            guard targetWindowID == model.windowID else { return }
            let playlistPhraseID = (payload["phraseID"] as? String).flatMap(UUID.init(uuidString:))
            let keepPlaylistSession = playlistPhraseID != nil
                && PhraseStore.shared.currentlyPlayingPhraseID == playlistPhraseID
            model.replaceAreaA(text)
            model.notes = payload["notes"] as? String ?? ""
            // Only a PV playback-controlled load keeps ↑/↓ routing to the
            // playlist. A manual Vault send / unrelated load clears the
            // stale session so arrows return to recent Area A history.
            // replaceAreaA() clears it by default; restore for the active
            // playlist phrase.
            PhraseStore.shared.currentlyPlayingPhraseID = keepPlaylistSession ? playlistPhraseID : nil
        } else if let text = notification.object as? String {
            guard linkState.activeWindowID == model.windowID else { return }
            model.replaceAreaA(text)
            PhraseStore.shared.currentlyPlayingPhraseID = nil
        }
    }

    private func handlePlaybackRangeForAreaA(_ notification: Notification) {
        // Mirror PV playlist word highlight into HT Main Area A.
        guard let payload = notification.object as? [String: Any],
              let targetWindowID = payload["windowID"] as? UUID,
              targetWindowID == model.windowID else { return }
        // Don't fight chunk step mode: it owns the exact chunk highlight.
        guard !model.isChunkStepModeActive else { return }
        guard let phraseIDString = payload["phraseID"] as? String,
              let phraseID = UUID(uuidString: phraseIDString),
              PhraseStore.shared.currentlyPlayingPhraseID == phraseID else {
            model.areaASpeechHighlightRange = nil
            return
        }
        if let rangeDict = payload["range"] as? [String: Int],
           let location = rangeDict["location"],
           let length = rangeDict["length"] {
            let nsRange = NSRange(location: location, length: length)
            let maxLocation = (model.areaA as NSString).length
            guard location <= maxLocation, location + length <= maxLocation else { return }
            model.areaASpeechHighlightRange = nsRange
        } else {
            model.areaASpeechHighlightRange = nil
        }
    }

    private func handleEscapeKey() {
        model.recordAreaAHistory()
    }

    private func handleYouTubeTimeNudged(_ notification: Notification) {
        guard isWindowVisible,
              let seconds = notification.userInfo?["seconds"] as? Int else { return }
        applyYouTubeNudgeResult(
            currentTime: Double(seconds),
            duration: notification.userInfo?["duration"] as? Double
        )
    }

    /// Shared state update for button nudges and ⌥←/⌥→ shortcuts so both
    /// display the same time and keep any pending clip timestamp in sync.
    private func applyYouTubeNudgeResult(currentTime: Double, duration: Double?) {
        youtubeStateRevision += 1
        liveYouTubePollFailures = 0
        if let duration, duration.isFinite, duration > 0 {
            liveDurationSeconds = max(0, Int(duration.rounded(.down)))
        }
        let seconds = max(0, Int(currentTime.rounded(.down)))
        liveCurrentSeconds = seconds
        if let pending = pendingYouTubeClip {
            pendingYouTubeClip = YouTubeClipMoment(seconds: seconds, videoID: pending.videoID)
        }
    }

    private func recordTargetPlaylistName() -> String {
        if let id = phraseStore.activeTargetPlaylistID,
           let playlist = phraseStore.playlists.first(where: { $0.id == id }) {
            return playlist.name
        }
        return "Phrase Vault (General)"
    }

    private func formattedClipTimestamp(_ seconds: Int) -> String {
        let total = max(0, seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// `04:12 / 18:45`, `1:02:03 / 1:45:00` when duration ≥ 1h, or just the
    /// current position when the page reports no usable duration.
    private var liveTimestampLabel: String? {
        guard let current = liveCurrentSeconds else { return nil }
        guard let duration = liveDurationSeconds, duration > 0 else {
            return formattedLiveTimestamp(current, useHours: current >= 3600)
        }
        let useHours = duration >= 3600
        return formattedLiveTimestamp(current, useHours: useHours)
            + " / "
            + formattedLiveTimestamp(duration, useHours: useHours)
    }

    private func formattedLiveTimestamp(_ totalSeconds: Int, useHours: Bool) -> String {
        let total = max(0, totalSeconds)
        let sec = total % 60
        if useHours {
            return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, sec)
        }
        return String(format: "%02d:%02d", total / 60, sec)
    }

    /// Assigns only on change so the 1.5s poll doesn't re-render while paused.
    private func applyLivePlaybackState(_ state: SafariYouTubePlaybackState) {
        liveYouTubePollFailures = 0
        let current = max(0, Int(state.currentTime.rounded(.down)))
        let duration = state.duration.map { max(0, Int($0.rounded(.down))) }
        if liveVideoID != state.videoID { liveVideoID = state.videoID }
        if liveCurrentSeconds != current { liveCurrentSeconds = current }
        if liveDurationSeconds != duration { liveDurationSeconds = duration }
    }

    private func clearLiveYouTubeTimestamp() {
        youtubeStateRevision += 1
        liveYouTubePollFailures = 0
        liveVideoID = nil
        liveCurrentSeconds = nil
        liveDurationSeconds = nil
    }

    private func nudgeYouTube(by delta: Double) {
        guard canNudgeYouTube else { return }
        Task { @MainActor in
            let revision = youtubeStateRevision
            guard let result = try? await SafariYouTubeTimestampService().nudgeYouTubeTime(by: delta),
                  revision == youtubeStateRevision else { return }
            applyYouTubeNudgeResult(currentTime: result.currentTime, duration: result.duration)
        }
    }

    /// Single poll tick. Transient AppleScript/JS failures keep the last good
    /// readout so the clock and -1s/+1s buttons don't flicker; repeated misses
    /// (or Safari not running) clear the readout cleanly.
    private func refreshLiveYouTubeTimestamp() async {
        guard isWindowVisible,
              !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty else {
            clearLiveYouTubeTimestamp()
            return
        }
        let revision = youtubeStateRevision
        do {
            let state = try await SafariYouTubeTimestampService()
                .readCurrentPlaybackState(requirePaused: false)
            guard isWindowVisible, revision == youtubeStateRevision else { return }
            applyLivePlaybackState(state)
        } catch {
            guard isWindowVisible else { return }
            if revision != youtubeStateRevision { return }
            liveYouTubePollFailures += 1
            if liveYouTubePollFailures >= 3 {
                clearLiveYouTubeTimestamp()
            }
        }
    }

    private func clearPendingYouTubeClip() {
        guard pendingYouTubeClip != nil || inputManager.pendingCommitWindowID == model.windowID else { return }
        pendingYouTubeClip = nil
        inputManager.setYouTubePendingCommitAvailable(false, windowID: model.windowID)
    }

    /// Called when any capture stops. Only a ⌘R capture with an exact start
    /// timestamp and freshly recognized text offers the inline Save pill.
    private func resolveStoppedYouTubeClip() {
        guard isYouTubeClipRecording else { return }
        isYouTubeClipRecording = false
        let start = capturedYouTubeStart
        capturedYouTubeStart = nil
        guard let start,
              model.permissionErrorMessage == nil,
              !model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearPendingYouTubeClip()
            return
        }
        pendingYouTubeClip = start
    }

    private func toggleYouTubeClipCapture() {
        if isYouTubeClipRecording || model.captureMode != .idle {
            // Stop normally; onChange(captureMode) resolves the pending clip when
            // capture becomes idle. Don't discard the captured start here.
            model.stopListening()
            if model.captureMode == .idle {
                resolveStoppedYouTubeClip()
            }
            return
        }

        clearPendingYouTubeClip()
        isYouTubeClipRecording = true
        capturedYouTubeStart = nil

        Task { @MainActor in
            // Snapshot Safari's exact current position before touching Areas A/B.
            var start: YouTubeClipMoment?
            if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
                let state = try? await SafariYouTubeTimestampService()
                    .readCurrentPlaybackState(requirePaused: false)
                if let state {
                    start = YouTubeClipMoment(
                        seconds: max(0, Int(state.currentTime.rounded(.down))),
                        videoID: state.videoID
                    )
                }
            }

            guard isYouTubeClipRecording, model.captureMode == .idle else { return }
            guard let process = model.defaultSystemAudioProcess() else {
                isYouTubeClipRecording = false
                capturedYouTubeStart = nil
                return
            }
            // Stop ongoing HT speech and pause a playing PV playlist in place.
            SpeechSynthesisService.shared.stopCurrentPlayback()
            NotificationCenter.default.post(
                name: Notification.Name("HTRemoteCommand"),
                object: "STOP_PLAYLIST_FOR_STEP"
            )
            if model.isMicActive { model.stopListening() }
            // Fresh phrase: clear Areas A & B, preserve notes.
            model.clear()
            model.areaB = ""
            model.isAreaBTranslationInProgress = false
            model.selectAndStartSystemAudio(process: process)
            // selectAndStartSystemAudio starts async (permissions + capture).
            for _ in 0..<20 {
                if model.isSystemAudioActive { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard isYouTubeClipRecording, model.isSystemAudioActive else {
                isYouTubeClipRecording = false
                capturedYouTubeStart = nil
                return
            }
            capturedYouTubeStart = start
        }
    }

    private func commitPendingYouTubeClip() {
        guard let clip = pendingYouTubeClip else { return }
        let trimmedSource = model.areaA.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else {
            clearPendingYouTubeClip()
            return
        }
        let phraseID = phraseStore.saveOrUpdatePhrase(
            hanzi: model.areaA,
            pinyin: model.areaA.pinyin,
            translation: model.areaB.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : model.areaB,
            targetLanguage: model.targetLanguage,
            sourceLanguage: model.sourceLanguage,
            notes: model.notes,
            sourceURL: clip.timestampedURL?.absoluteString,
            sourceTimestamp: Double(clip.seconds)
        )
        if let phraseID {
            phraseStore.appendPhrase(phraseID, to: phraseStore.activeTargetPlaylistID)
        }
        clearPendingYouTubeClip()
    }

    private func saveCurrentPhraseToVault() {
        clearPendingYouTubeClip()
        linkState.activeWindowID = model.windowID
        // Area A is the phrase. Area B is normally just an on-device view of it
        // in a chosen language, so new saves keep only Area A. A translation is
        // stored only when the user explicitly writes one with the Vault pencil.
        phraseStore.saveOrUpdatePhrase(
            hanzi: model.areaA,
            pinyin: model.areaA.pinyin,
            targetLanguage: model.targetLanguage,
            sourceLanguage: model.sourceLanguage,
            notes: model.notes
        )
    }

    @MainActor
    private func saveCurrentPhraseWithYouTubeTimestamp() {
        guard !model.areaA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        Task {
            do {
                let moment = try await SafariYouTubeTimestampService().capturePausedVideo()
                let link = moment.timestampedURL.absoluteString

                if let savedPhrase = phraseStore.phrases.first(where: {
                    $0.hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
                        .precomposedStringWithCanonicalMapping
                        == model.areaA.trimmingCharacters(in: .whitespacesAndNewlines)
                            .precomposedStringWithCanonicalMapping
                        && $0.targetLanguage == model.targetLanguage
                        && $0.playbackSourceLanguage == String(model.sourceLanguage.lowercased().prefix(2))
                }) {
                    model.notes = mergingNotes(savedPhrase.notes ?? "", model.notes)
                }

                if !model.notes.contains(link) {
                    if model.notes.isEmpty || model.notes.hasSuffix("\n") {
                        model.notes += link
                    } else {
                        model.notes += "\n\(link)"
                    }
                }

                areaCMode = .notes
                saveCurrentPhraseToVault()
            } catch {
                youTubeTimestampErrorMessage = error.localizedDescription
                isShowingYouTubeTimestampError = true
            }
        }
    }

    private func mergingNotes(_ savedNotes: String, _ currentNotes: String) -> String {
        let savedTrimmed = savedNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentTrimmed = currentNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savedTrimmed.isEmpty else { return currentNotes }
        guard !currentTrimmed.isEmpty, !savedNotes.contains(currentTrimmed) else { return savedNotes }
        let separator = savedNotes.hasSuffix("\n") ? "" : "\n"
        return savedNotes + separator + currentNotes
    }

    private func searchAreaAWithGoogleAI() {
        searchWithGoogleAI(
            model.areaA,
            language: model.sourceLanguage,
            answerLanguage: model.targetLanguage
        )
    }

    private func searchAreaBWithGoogleAI() {
        searchWithGoogleAI(
            model.areaB,
            language: model.targetLanguage,
            answerLanguage: model.sourceLanguage
        )
    }

    /// Explain a piece of text in the language it is written in, answering in
    /// the other Area's language. This is what the Area B button needs; after a
    /// manual A/B swap the old Area A button asked the same question.
    private func searchWithGoogleAI(
        _ text: String,
        language: String,
        answerLanguage: String
    ) {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }

        let prompt = language.lowercased().hasPrefix("zh")
            ? HTGoogleAI.explainChineseExpression(phrase, targetLanguageCode: answerLanguage)
            : HTGoogleAI.explain(phrase, targetLanguageCode: answerLanguage)
        HTGoogleAI.open(prompt: prompt)
    }
    
    private func bindingForVoice(language: String) -> Binding<String?> {
        switch language.lowercased().prefix(2) {
        case "zh":
            return Binding(
                get: { PhraseStore.shared.chineseVoiceIdentifier },
                set: { PhraseStore.shared.chineseVoiceIdentifier = $0 }
            )
        case "en": return $model.englishVoiceIdentifier
        case "ru": return $model.russianVoiceIdentifier
        case "fi": return $model.finnishVoiceIdentifier
        case "sv": return $model.swedishVoiceIdentifier
        default:   return $model.englishVoiceIdentifier
        }
    }
}

// MARK: - Native Script-Aware Text Editor
struct ScriptAwareTextEditor: NSViewRepresentable {
    @Binding var text: String
    var highlightedRange: NSRange?
    var pronunciationSegments: [HTModel.MicPronunciationSegment] = []
    var hanziSize: CGFloat
    var latinSize: CGFloat
    /// Notes deliberately opt out: a huge Hanzi size makes the whole notes
    /// area unusable when someone pastes a Chinese phrase into their notes.
    var respectsHanziSize: Bool = true
    var placeholder: String
    var windowID: UUID
    var focusNotificationName: String?
    var onSelectionChange: ((NSRange) -> Void)? = nil
    var onEditingEnded: (() -> Void)? = nil
    var onEscapeToCommit: (() -> Void)? = nil
    var naturalHeight: Binding<CGFloat>? = nil
    var minHeight: CGFloat = 24
    var maxHeight: CGFloat = 84
    var dynamicHeight: Binding<CGFloat>? = nil

    private var containsHanzi: Bool {
        text.contains(where: { character in
            guard let scalar = character.unicodeScalars.first else { return false }
            return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        })
    }

    private var resolvedFontSize: CGFloat {
        respectsHanziSize && containsHanzi ? hanziSize : latinSize
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Report the proposed size, never the content size, for the same
    /// reason as SelectableAnalysisTextView: content-based fitting sizes
    /// resized the window on mic toggles/typing and made rows jump.
    func sizeThatFits(_ proposal: ProposedViewSize, in nsView: NSScrollView, context: Context) -> CGSize {
        CGSize(
            width: proposal.width ?? nsView.frame.width,
            height: proposal.height ?? nsView.frame.height
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let textView = HTScriptTextView()
        textView.isAreaAEditor = (focusNotificationName == "MakeAreaATextViewFirstResponder")
        context.coordinator.startFocusObservation(
            named: focusNotificationName,
            textView: textView,
            windowID: windowID
        )
        
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.isEditable = true
        textView.allowsUndo = true
        textView.isSelectable = true
        textView.drawsBackground = false
        
        textView.font = .systemFont(ofSize: resolvedFontSize)
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        
        return scrollView
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.stopFocusObservation()
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = nsView.documentView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let scrollView = textView.enclosingScrollView else { return }
        (textView as? HTScriptTextView)?.onEscapeToCommit = onEscapeToCommit
        
        let textChanged = textView.string != text
        if textChanged {
            textView.string = text
            (textView as? HTScriptTextView)?.clearPlaybackHighlight()
        }

        (textView as? HTScriptTextView)?.updatePlaybackHighlight(highlightedRange)
        (textView as? HTScriptTextView)?.updatePronunciationHighlights(pronunciationSegments)
        
        let targetFontSize = resolvedFontSize
        if textView.font?.pointSize != targetFontSize {
            textView.font = .systemFont(ofSize: targetFontSize)
        }
        
        // Measure at the scroll view's *current* width. Without this sync,
        // an activation re-render (Cmd+Tab) can measure at a stale container
        // width and publish a 1-line height for wrapped text (or vice versa),
        // leaving the editor clipped until the next trigger.
        guard scrollView.contentSize.width > 20 else { return }
        syncTextContainerWidth(textView: textView, scrollView: scrollView)
        layoutManager.ensureLayout(for: textContainer)
        let contentHeight = layoutManager.usedRect(for: textContainer).height
        updateHeightMeasurements(contentHeight: contentHeight, scrollView: scrollView)
    }

    fileprivate func syncTextContainerWidth(textView: NSTextView, scrollView: NSScrollView) {
        guard let container = textView.textContainer,
              let layoutManager = textView.layoutManager else { return }
        let inset = textView.textContainerInset
        let width = max(0, scrollView.contentSize.width - inset.width * 2 - container.lineFragmentPadding * 2)
        guard abs(container.containerSize.width - width) > 0.5 else { return }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.invalidateLayout(
            forCharacterRange: NSRange(location: 0, length: (textView.string as NSString).length),
            actualCharacterRange: nil
        )
    }

    fileprivate func updateHeightMeasurements(contentHeight: CGFloat, scrollView: NSScrollView) {
        let targetHeight = max(minHeight, contentHeight + 4)

        if let naturalHeightBinding = naturalHeight,
           naturalHeightBinding.wrappedValue != targetHeight {
            DispatchQueue.main.async {
                naturalHeightBinding.wrappedValue = targetHeight
            }
        }

        if let dynamicHeightBinding = dynamicHeight {
            let finalHeight = min(targetHeight, maxHeight)
            let needsScroller = targetHeight > maxHeight

            if dynamicHeightBinding.wrappedValue != finalHeight || scrollView.hasVerticalScroller != needsScroller {
                DispatchQueue.main.async {
                    scrollView.hasVerticalScroller = needsScroller
                    dynamicHeightBinding.wrappedValue = finalHeight
                }
            }
        }
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ScriptAwareTextEditor
        private var focusObserver: NSObjectProtocol?
        private weak var focusTextView: NSTextView?
        private var focusWindowID: UUID?

        init(_ parent: ScriptAwareTextEditor) { self.parent = parent }

        deinit {
            stopFocusObservation()
        }

        func startFocusObservation(named name: String?, textView: NSTextView, windowID: UUID) {
            guard let name else { return }
            focusTextView = textView
            focusWindowID = windowID
            guard focusObserver == nil else { return }

            focusObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self,
                      let targetWindowID = notification.object as? UUID,
                      targetWindowID == self.focusWindowID else { return }
                self.attemptFocus(retries: 4)
            }
        }

        func stopFocusObservation() {
            if let focusObserver {
                NotificationCenter.default.removeObserver(focusObserver)
            }
            focusObserver = nil
            focusTextView = nil
            focusWindowID = nil
        }

        private func attemptFocus(retries: Int) {
            guard let textView = focusTextView else { return }
            if let window = textView.window {
                window.makeFirstResponder(textView)
            } else if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.attemptFocus(retries: retries - 1)
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer,
                  let scrollView = textView.enclosingScrollView else { return }

            parent.text = textView.string

            parent.syncTextContainerWidth(textView: textView, scrollView: scrollView)
            layoutManager.ensureLayout(for: textContainer)
            let contentHeight = layoutManager.usedRect(for: textContainer).height
            parent.updateHeightMeasurements(contentHeight: contentHeight, scrollView: scrollView)
        }

        /// Only record the caret while the user is actually editing this text
        /// view. Programmatic string swaps (dictation updates) also move the
        /// selection; those should not overwrite the insertion point the user
        /// chose before pressing the microphone button.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView,
                  textView.window?.firstResponder === textView else { return }
            parent.onSelectionChange?(textView.selectedRange())
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onEditingEnded?()
        }
    }
}

/// NSTextView variant that makes Escape an explicit Area A history checkpoint.
/// Marked text is left to the input method so Escape can first dismiss an IME
/// candidate/composition instead of committing a partial phrase.
final class HTScriptTextView: NSTextView {
    var onEscapeToCommit: (() -> Void)?
    var isAreaAEditor = false
    private var playbackHighlightRange: NSRange?
    private var pronunciationRanges: [NSRange] = []
    private var pronunciationSegmentsByRange: [String: HTModel.MicPronunciationSegment] = [:]

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, isAreaAEditor, let window {
            // Gaining Area A edit focus ends chunk step mode in that window.
            NotificationCenter.default.post(
                name: Notification.Name("HTAreaAEditorFocused"),
                object: window
            )
        }
        return became
    }

    func updatePlaybackHighlight(_ range: NSRange?) {
        guard playbackHighlightRange != range else { return }

        if let playbackHighlightRange {
            layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: playbackHighlightRange)
        }

        playbackHighlightRange = range.flatMap { range in
            guard range.location != NSNotFound,
                  NSMaxRange(range) <= (string as NSString).length else { return nil }
            return range
        }

        if let playbackHighlightRange {
            // Slightly warmer/brighter than the default selection tint so the
            // moving speech highlight is easy to track on long phrases.
            let highlightColor = (NSColor.systemOrange.blended(withFraction: 0.35, of: .selectedTextBackgroundColor)
                ?? NSColor.selectedTextBackgroundColor)
                .withAlphaComponent(0.38)
            layoutManager?.addTemporaryAttribute(
                .backgroundColor,
                value: highlightColor,
                forCharacterRange: playbackHighlightRange
            )
        }
    }

    func clearPlaybackHighlight() {
        updatePlaybackHighlight(nil)
    }

    func updatePronunciationHighlights(_ segments: [HTModel.MicPronunciationSegment]) {
        let fullLength = (string as NSString).length
        guard let layoutManager else { return }

        for range in pronunciationRanges where range.location != NSNotFound && NSMaxRange(range) <= fullLength {
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: range)
            layoutManager.removeTemporaryAttribute(.toolTip, forCharacterRange: range)
        }
        pronunciationRanges = []
        pronunciationSegmentsByRange = [:]

        for segment in segments {
            let range = segment.range
            guard range.location != NSNotFound,
                  range.length > 0,
                  NSMaxRange(range) <= fullLength else { continue }

            let alternates = segment.alternatives.filter { $0 != segment.substring }
            let heard: String
            if segment.confidence > 0 {
                let pct = Int((segment.confidence * 100).rounded())
                heard = "Heard: \(segment.substring) · \(pct)%"
            } else {
                heard = "Heard: \(segment.substring) · confidence n/a"
            }
            let alsoClose = alternates.isEmpty ? "" : " · Also close: \(alternates.prefix(2).joined(separator: ", "))"
            let tip = heard + alsoClose

            // Tooltip on every mic segment so the indicator is verifiably alive
            // even when nothing crosses the low-confidence threshold.
            layoutManager.addTemporaryAttribute(.toolTip, value: tip, forCharacterRange: range)

            if segment.isLowConfidence {
                layoutManager.addTemporaryAttribute(
                    .underlineStyle,
                    value: (NSUnderlineStyle.patternDot.rawValue | NSUnderlineStyle.single.rawValue),
                    forCharacterRange: range
                )
                layoutManager.addTemporaryAttribute(
                    .underlineColor,
                    value: NSColor.systemOrange.withAlphaComponent(0.9),
                    forCharacterRange: range
                )
            }

            pronunciationRanges.append(range)
            pronunciationSegmentsByRange["\(range.location):\(range.length)"] = segment
        }
    }

    override func keyDown(with event: NSEvent) {
        // Command+Return: let SwiftUI command shortcut handle pending save.
        if event.keyCode == 36 && event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        guard event.keyCode == 53, let onEscapeToCommit else {
            super.keyDown(with: event)
            return
        }

        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        onEscapeToCommit()
        window?.makeFirstResponder(nil)
    }
}

// MARK: - Compact Popover Controls
struct PopoverFontSizeButton: View {
    @Binding var hanziFontSize: CGFloat
    @Binding var latinFontSize: CGFloat
    @Binding var areaCFontSize: CGFloat
    @Binding var areaCVisible: Bool
    @Binding var speechRate: Double
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Image(systemName: "textformat.size")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Adjust Font Sizes & Settings")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("字 Hanzi Size")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Text("\(Int(hanziFontSize)) pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $hanziFontSize, in: 14...48, step: 1)
                        .frame(width: 150)
                }
                
                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Aa Latin Size")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Text("\(Int(latinFontSize)) pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $latinFontSize, in: 9...24, step: 1)
                        .frame(width: 150)
                    Text("Notes use this size, even for Hanzi")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("析 Area C Size")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Text("\(Int(areaCFontSize)) pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $areaCFontSize, in: 10...32, step: 1)
                        .frame(width: 150)
                        .disabled(!areaCVisible)
                    Text("Analysis and radical breakdown size")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Speech Rate")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Text(String(format: "%.2fx", speechRate))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $speechRate, in: 0.25...1.75, step: 0.05)
                        .frame(width: 150)
                }

                Divider()

                Toggle("Show Area C", isOn: $areaCVisible)
                    .font(.caption)
                    .help("Hide Area C to give Areas A and B more vertical space")
            }
            .padding(12)
        }
    }
}

/// Pin-to-front toggle for the titlebar.
///
/// Owns its state privately so toggling (⌘P or click) re-renders only this
/// button — not the whole window — avoiding editor re-measure jumps.
struct PinToggleButton: View {
    @State private var isPinned = false

    var body: some View {
        Button {
            isPinned.toggle()
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                window.level = isPinned ? .floating : .normal
            }
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
        }
        .help(isPinned ? "Unpin window (⌘P)" : "Keep window on top (⌘P)")
        .keyboardShortcut("p", modifiers: .command)
    }
}

/// Language menu for the Area A/B header rows.
///
/// Deliberately a plain Button + popover, not a `Picker`/`Menu`: both of
/// those are AppKit-backed (NSPopUpButton/NSMenuButton) whose intrinsic
/// width varies with window focus and sibling re-layouts (mic toggle),
/// which — with the window's content-size resizability — made the whole
/// window and header rows jump. This label is pure SwiftUI with a
/// deterministic ideal width and truncates predictably under pressure.
struct LanguagePickerMenu: View {
    @Binding var selection: String
    let languages: [(name: String, code: String)]
    var help: String = "Language"
    /// Window width decides the fixed pill width (64pt narrow / 112pt wide).
    /// A fixed width — rather than min/ideal/max negotiation with siblings —
    /// keeps the row's layout identical on every pass, so mic toggles and
    /// focus changes cannot make the picker (and the right-hand cluster)
    /// drift between compressed and full widths.
    var availableWidth: CGFloat = .infinity
    @State private var showingMenu = false

    var body: some View {
        Button {
            showingMenu = true
        } label: {
            HStack(spacing: 4) {
                if let current = languages.first(where: { $0.code == selection }) {
                    Text(current.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: availableWidth < 430 ? 64 : 112)
        // Absorb any residual overflow here (the label is already truncated
        // when narrow) so icon siblings never move between layout passes.
        .layoutPriority(-1)
        .help(help)
        .popover(isPresented: $showingMenu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(languages, id: \.code) { language in
                    Button {
                        selection = language.code
                        showingMenu = false
                    } label: {
                        HStack(spacing: 6) {
                            Text(language.name)
                                .lineLimit(1)
                            Spacer(minLength: 12)
                            if selection == language.code {
                                Image(systemName: "checkmark")
                            }
                        }
                        .frame(width: 160, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
    }
}

struct AreaCLanguageSelectorView: View {
    @Binding var selectedLanguages: Set<String>
    
    let availableLanguages: [(name: String, code: String, icon: String)] = [
        ("English", "en", "🇬🇧"),
        ("Russian", "ru", "🇷🇺"),
        ("Finnish", "fi", "🇫🇮"),
        ("Pinyin", "pinyin", "🏓")
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(availableLanguages, id: \.code) { lang in
                let isSelected = selectedLanguages.contains(lang.code)

                Button(action: {
                    if isSelected {
                        selectedLanguages.remove(lang.code)
                    } else {
                        selectedLanguages.insert(lang.code)
                    }
                }) {
                    HStack(spacing: 3) {
                        Text(lang.icon)
                        Text(lang.name)
                            .lineLimit(1)
                    }
                    .font(.caption2)
                    .fontWeight(.medium)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15))
                    .foregroundColor(isSelected ? .white : .primary)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
        }
    }
}

private struct MicPronunciationFeedbackItem: View {
    let segment: HTModel.MicPronunciationSegment
    let onSpeak: (String) -> Void
    let onApply: (String) -> Void

    var body: some View {
        let alts = segment.alternatives.filter { $0 != segment.substring }
        let heard: String = {
            if segment.confidence > 0 {
                let pct = Int((segment.confidence * 100).rounded())
                return "Heard: \(segment.substring) (\(pct)%)"
            }
            return "Heard: \(segment.substring)"
        }()
        VStack(alignment: .leading, spacing: 2) {
            Text(heard)
                .font(.caption2)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
            if !alts.isEmpty {
                HStack(spacing: 4) {
                    Text("Also close:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(Array(alts.prefix(3)), id: \.self) { alt in
                        Text(alt)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .underline()
                            .textSelection(.enabled)
                            .onTapGesture { onApply(alt) }
                            .help("Click to replace \"\(segment.substring)\" with \"\(alt)\" in Area A; drag to select/copy")
                        Button {
                            onSpeak(alt)
                        } label: {
                            Image(systemName: "speaker.wave.1")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Hear \"\(alt)\"")
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct PopoverVoiceSelectorButton: View {
    let language: String
    @Binding var selectedVoiceIdentifier: String?
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Image(systemName: "waveform.badge.mic")
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Select Voice")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            let langCode = language.lowercased().prefix(2)
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { voice in
                let vLang = voice.language.lowercased()
                return vLang.hasPrefix(String(langCode)) || vLang.contains(langCode) || (langCode == "zh" && vLang.hasPrefix("zh"))
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("Select Voice (\(language))")
                    .font(.caption)
                    .fontWeight(.semibold)
                
                if voices.isEmpty {
                    Text("No voices found for \(language)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    List(voices, id: \.identifier, selection: $selectedVoiceIdentifier) { voice in
                        Button(voice.name) {
                            selectedVoiceIdentifier = voice.identifier
                            showPopover = false
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    .frame(width: 200, height: 140)
                }
            }
            .padding(10)
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(HTModel())
}
