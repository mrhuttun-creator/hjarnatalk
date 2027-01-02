//
//  TVDisplayView.swift
//  HT
//
//  Created by Mikko Huttunen on 11.10.2026.
//

import SwiftUI

struct TVDisplayView: View {
    @ObservedObject private var store = PhraseStore.shared
    
    // Local state for font scaling, initialized from saved settings or default to 1.0
    @State private var fontScale: Double = 1.0
    
    private var activePhrases: [SavedPhrase] {
        guard let activeID = store.activePlaylistID else { return store.phrases }
        return store.resolvedPhrasesForPlaylist(activeID)
    }

    private static let tvDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack {
                HStack(alignment: .top) {
                    // Active playlist name & Current phrase date — top left
                    VStack(alignment: .leading, spacing: 3) {
                        if let playlistName = store.activePlaylist?.name {
                            Text(playlistName)
                                .font(.system(size: 18 * fontScale, weight: .medium))
                                .foregroundColor(.gray.opacity(0.7))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        let playlist = activePhrases
                        let currentIndex = playlist.firstIndex(where: {
                            $0.id == store.currentlyPlayingPhraseID
                        }) ?? 0

                        if playlist.indices.contains(currentIndex) {
                            let currentPhrase = playlist[currentIndex]
                            Text(Self.tvDateFormatter.string(from: currentPhrase.dateAdded))
                                .font(.system(size: 16 * fontScale, weight: .medium))
                                .foregroundColor(.gray.opacity(0.6))
                        }
                    }

                    Spacer()
                    let playlist = activePhrases
                    let currentIndex = playlist.firstIndex(where: {
                        $0.id == store.currentlyPlayingPhraseID
                    }) ?? 0

                    if playlist.indices.contains(currentIndex) {
                        let currentPhrase = playlist[currentIndex]
                        if store.currentlyPlayingPhraseID == currentPhrase.id {
                            if store.isCurrentPlaybackTranslationsLoading {
                                Text("Translating…")
                                    .font(.system(size: 22 * fontScale, weight: .medium))
                                    .foregroundColor(.gray)
                            } else if store.currentPlaybackTranslations.count == 1,
                                      let translation = store.currentPlaybackTranslations.first {
                                Text(translation.text.isEmpty ? "Translation unavailable" : translation.text)
                                    .font(.system(size: 22 * fontScale, weight: .medium))
                                    .foregroundColor(.gray)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.6)
                            } else if !store.currentPlaybackTranslations.isEmpty {
                                VStack(alignment: .trailing, spacing: 3) {
                                    ForEach(Array(store.currentPlaybackTranslations.enumerated()), id: \.element.id) { index, translation in
                                        let text = translation.text.isEmpty ? "Translation unavailable" : translation.text
                                        Text("\(index + 1). \(translation.label): \(text)")
                                            .font(.system(size: 18 * fontScale, weight: .medium))
                                            .foregroundColor(.gray)
                                            .lineLimit(2)
                                            .minimumScaleFactor(0.6)
                                    }
                                }
                            }
                        } else {
                            Text(currentPhrase.translation)
                                .font(.system(size: 22 * fontScale, weight: .medium))
                                .foregroundColor(.gray)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                        }
                    }
                }
                .padding([.top, .trailing], 40)

                Spacer()

                // Running Stream Stack derived from active playlist phrases
                VStack(spacing: 24) {
                    let playlist = activePhrases
                    let currentIndex = playlist.firstIndex(where: { $0.id == store.currentlyPlayingPhraseID }) ?? 0

                    // Previous #2
                    if currentIndex >= 2 {
                        Text(playlist[currentIndex - 2].hanzi)
                            .font(.system(size: 28 * fontScale, weight: .regular))
                            .foregroundColor(.white.opacity(0.3))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }

                    // Previous #1
                    if currentIndex >= 1 {
                        Text(playlist[currentIndex - 1].hanzi)
                            .font(.system(size: 38 * fontScale, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }

                    // Current Active Target Phrase with Pimsleur Suffix Highlighting
                    if playlist.indices.contains(currentIndex) {
                        let currentPhrase = playlist[currentIndex]
                        let hanziText = currentPhrase.hanzi
                        let suffixOffset = store.pimsleurSuffixStartOffset

                        if let suffixOffset = suffixOffset, suffixOffset > 0, suffixOffset <= hanziText.count {
                            let splitIndex = hanziText.index(hanziText.startIndex, offsetBy: suffixOffset)
                            let basePart = String(hanziText[..<splitIndex])
                            let suffixPart = String(hanziText[splitIndex...])

                            HStack(spacing: 0) {
                                Text(basePart)
                                Text(suffixPart)
                                    .foregroundColor(.cyan) // Highlight active Pimsleur back-chaining chunk
                            }
                            .font(.system(size: 80 * fontScale, weight: .bold, design: .serif))
                            .padding(.vertical, 12)
                            .shadow(color: .yellow.opacity(0.3), radius: 10)
                            .lineLimit(3)
                            .minimumScaleFactor(0.5)
                        } else {
                            Text(hanziText)
                                .font(.system(size: 80 * fontScale, weight: .bold, design: .serif))
                                .foregroundColor(.yellow)
                                .padding(.vertical, 12)
                                .shadow(color: .yellow.opacity(0.3), radius: 10)
                                .lineLimit(3)
                                .minimumScaleFactor(0.5)
                        }
                    } else {
                        Text("Ready")
                            .font(.system(size: 80 * fontScale, weight: .bold, design: .serif))
                            .foregroundColor(.yellow)
                    }

                    // Next #1
                    if currentIndex + 1 < playlist.count {
                        Text(playlist[currentIndex + 1].hanzi)
                            .font(.system(size: 38 * fontScale, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }

                    // Next #2
                    if currentIndex + 2 < playlist.count {
                        Text(playlist[currentIndex + 2].hanzi)
                            .font(.system(size: 28 * fontScale, weight: .regular))
                            .foregroundColor(.white.opacity(0.3))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: store.currentlyPlayingPhraseID)

                Spacer()

                // Footer Info
                HStack {
                    Spacer()
                    HStack(spacing: 22) {
                        teleprompterControl("backward.fill", command: "PREV", description: "Previous phrase")

                        Button {
                            sendRemoteCommand("TOGGLE")
                        } label: {
                            Image(systemName: store.isPlaylistPlaybackPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 34))
                                .foregroundColor(store.isPlaylistPlaybackPlaying ? .orange : .white.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                        .help(store.isPlaylistPlaybackPlaying ? "Pause playlist (Space)" : "Play playlist (Space)")

                        teleprompterControl("forward.fill", command: "NEXT", description: "Next phrase")

                        // Font Size Adjusters (A- / A+)
                        HStack(spacing: 4) {
                            Button {
                                fontScale = max(0.8, fontScale - 0.15)
                                persistFontScale()
                            } label: {
                                Text("A-")
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Decrease TV display font size")

                            Button {
                                fontScale = min(2.5, fontScale + 0.15)
                                persistFontScale()
                            } label: {
                                Text("A+")
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Increase TV display font size")
                        }

                        Label("\(store.phraseRepeatCount)×", systemImage: "repeat")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Capsule())
                            .help("Phrase repeats: \(store.phraseRepeatCount); choose 1–10 in PV or press 1, 2, or 3")

                        Button {
                            sendRemoteCommand("TOGGLE_RANDOM_VOICE")
                        } label: {
                            Label("Random", systemImage: "shuffle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(store.voiceMode == "Random" ? .yellow.opacity(0.95) : .white.opacity(0.45))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(store.voiceMode == "Random" ? Color.yellow.opacity(0.13) : Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isPlaylistPlaybackPlaying)
                        .help(store.voiceMode == "Random"
                            ? "Random Chinese voice on; avoids the immediately previous voice when possible"
                            : "Random Chinese voice off; use the selected voice")

                        Label(translationModeLabel, systemImage: "character.bubble")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(translationModeLabel == "Off" ? .white.opacity(0.5) : .yellow.opacity(0.9))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(translationModeLabel == "Off" ? Color.white.opacity(0.08) : Color.yellow.opacity(0.13))
                            .clipShape(Capsule())
                            .help("Translation timing")

                        Label("Pimsleur", systemImage: "tortoise.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(store.pimsleurModeEnabled ? .cyan : .white.opacity(0.45))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(store.pimsleurModeEnabled ? Color.cyan.opacity(0.16) : Color.white.opacity(0.08))
                            .clipShape(Capsule())
                            .help(store.pimsleurModeEnabled ? "Pimsleur mode on (P)" : "Pimsleur mode off (P)")
                    }

                    Spacer()
                    let playlist = activePhrases
                    let currentIndex = playlist.firstIndex(where: { $0.id == store.currentlyPlayingPhraseID }) ?? 0
                    Text("Phrase \(playlist.isEmpty ? 0 : currentIndex + 1) / \(playlist.count)")
                        .font(.system(size: 20, weight: .medium, design: .monospaced))
                        .foregroundColor(.gray.opacity(0.7))
                }
                .padding([.bottom, .trailing], 40)
            }
        }
        .onAppear {
            if let settings = store.loadPVSettings() {
                fontScale = settings.tvFontScale
            }
        }
    }

    private func persistFontScale() {
        var settings = store.loadPVSettings() ?? PVSettings()
        settings.tvFontScale = fontScale
        store.savePVSettings(settings)
    }

    private func teleprompterControl(_ symbol: String, command: String, description: String) -> some View {
        Button {
            sendRemoteCommand(command)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 27, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .frame(width: 42, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(description) (\(command == "PREV" ? "←" : "→"))")
    }

    private func sendRemoteCommand(_ command: String) {
        NotificationCenter.default.post(
            name: Notification.Name("HTRemoteCommand"),
            object: command
        )
    }

    private var translationModeLabel: String {
        switch (store.translationBeforeEnabled, store.translationAfterEnabled) {
        case (true, true): return "Before + After"
        case (true, false): return "Before"
        case (false, true): return "After"
        case (false, false): return "Off"
        }
    }
}
