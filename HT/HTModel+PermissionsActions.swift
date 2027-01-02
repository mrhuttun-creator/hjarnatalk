import Foundation
import AVFoundation
import ApplicationServices
import Combine
import Speech
import SwiftUI

// Focused extension split from HTModel.swift (mechanical, no behavior change).
extension HTModel {
    func refreshPermissions() {
        audioCapturePermission.refresh()
    }

    func ensureMicrophonePermissions() async -> Bool {
        let speechAuthorized = await requestSpeechRecognitionIfNeeded()
        refreshPermissions()
        guard speechAuthorized else {
            permissionErrorMessage = "Speech Recognition access is off for HT. Allow it in System Settings → Privacy & Security → Speech Recognition."
            return false
        }

        let microphoneAuthorized = await requestMicrophoneIfNeeded()
        refreshPermissions()
        guard microphoneAuthorized else {
            permissionErrorMessage = "Microphone access is off for HT. Allow it in System Settings → Privacy & Security → Microphone."
            return false
        }

        permissionErrorMessage = nil
        return true
    }

    func ensureSystemAudioPermissions() async -> Bool {
        let speechAuthorized = await requestSpeechRecognitionIfNeeded()
        _ = await requestSystemAudioCaptureIfNeeded()
        refreshPermissions()
        guard speechAuthorized else {
            permissionErrorMessage = "Speech Recognition access is off for HT. Allow it in System Settings → Privacy & Security → Speech Recognition."
            return false
        }
        guard audioCapturePermission.status != .denied else {
            permissionErrorMessage = "System audio capture access is off for HT. Check Screen & System Audio Recording in System Settings → Privacy & Security."
            return false
        }
        permissionErrorMessage = nil
        return true
    }

    func mapTokensToPinyin(_ tokens: [ChineseToken]) -> [ChineseToken] {
        tokens.map { token in
            var updated = token
            let pinyinValue = token.text.pinyin
            updated.translations["pinyin"] = pinyinValue
            updated.pinyin = pinyinValue
            if !token.children.isEmpty {
                updated.children = mapTokensToPinyin(token.children)
            }
            return updated
        }
    }

    func translate() async {
        analysisTranslationIssue = nil
        let revision = translationRevision
        analysisRevision &+= 1
        let analysisSnapshot = analysisRevision
        let text = areaA
        // The source picker is authoritative. areaA's observer keeps it in
        // sync by script dominance, so a Chinese quote inside Russian no
        // longer flips the whole phrase to Chinese.
        let source = sourceLanguage
        let target = targetLanguage
        let selectedLanguages = selectedAnalysisLanguages

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            if revision == translationRevision {
                areaB = ""
                areaC = []
                russianAreaC = []
                isAreaBTranslationInProgress = false
                isAreaCAnalysisInProgress = false
                analysisTranslationIssue = nil
            }
            return
        }

        let normalizedSource = source.split(separator: "-").first.map(String.init) ?? source
        let normalizedTarget = target.split(separator: "-").first.map(String.init) ?? target
        let isSameLanguage = normalizedSource.caseInsensitiveCompare(normalizedTarget) == .orderedSame

        if isSameLanguage {
            // Area B must always be in a different language from Area A. Pick
            // a sensible alternative and let the targetLanguage observer
            // schedule the translation with the updated selection.
            targetLanguage = normalizedSource.caseInsensitiveCompare("zh") == .orderedSame ? "en" : "zh"
            return
        }

        isAreaBTranslationInProgress = true
        do {
            let inputLines = text.components(separatedBy: "\n")
            var translatedLines: [String] = []

            for line in inputLines {
                try Task.checkCancellation()
                let trimmedLine = line.trimmingCharacters(in: .whitespaces)
                if trimmedLine.isEmpty {
                    translatedLines.append("")
                    continue
                }
                let rawTranslation = try await translator.translate(text: trimmedLine, from: source, to: target)
                try Task.checkCancellation()
                guard revision == translationRevision else { return }
                translatedLines.append(rawTranslation.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
            }

            guard revision == translationRevision else { return }
            areaB = text.hasSuffix("\n") ? translatedLines.joined(separator: "\n") + "\n" : translatedLines.joined(separator: "\n")
            isAreaBTranslationInProgress = false
            translationPackIssue = nil

            let isRussianSource = normalizedSource.caseInsensitiveCompare("ru") == .orderedSame
            let isChineseSource = normalizedSource.caseInsensitiveCompare("zh") == .orderedSame
            let chineseTargetText = isChineseSource
                ? (areaA.containsChineseCharacters ? areaA : (areaB.containsChineseCharacters ? areaB : nil))
                : nil
            if isRussianSource {
                if isAreaCVisible {
                    // Russian grammar is deterministic and local. NLTagger only
                    // supplies lemma/POS hints; the case tables own the decision.
                    isAreaCAnalysisInProgress = true
                    let hints = RussianNLHints.hints(for: text)
                    russianAreaC = RussianGrammarAnalyzer.analyze(text, hints: hints)
                    areaC = []
                    isAreaCAnalysisInProgress = false
                }
            } else if let chineseText = chineseTargetText, !selectedLanguages.isEmpty {
                russianAreaC = []
                if isAreaCVisible {
                    await analyseChinese(chineseText, revision: analysisSnapshot)
                }
            } else {
                areaC = []
                russianAreaC = []
                isAreaCAnalysisInProgress = false
            }
        } catch {
            guard revision == translationRevision else { return }
            areaB = "Translation failed: \(error.localizedDescription)"
            isAreaBTranslationInProgress = false
            areaC = []
            russianAreaC = []
            isAreaCAnalysisInProgress = false

            // Distinguish a missing on-device language pack (fixable locally)
            // from any other translation failure. The check is local metadata
            // only; it never contacts a server.
            let packStatus = await translator.packStatus(from: source, to: target)
            guard revision == translationRevision else { return }
            translationPackIssue = packStatus == .installed
                ? nil
                : TranslationPackIssue(source: source, target: target, status: packStatus)
        }
    }

    /// Tokenizes and glosses one side of the translator for Area C. The
    /// revision token is separate from `translationRevision` so a manual
    /// refresh can run without disturbing an in-flight translation.
    func analyseChinese(_ text: String, revision: Int) async {
        let selectedLanguages = selectedAnalysisLanguages
        let decomposeToChars = breakdownToCharacters

        // Area C chooses its renderer by which analysis is populated, and the
        // Russian one wins whenever it is non-empty. A refresh that switches
        // the source from Russian to Chinese must clear it, or the old case
        // table keeps shadowing the new Chinese tokens.
        russianAreaC = []
        isAreaCAnalysisInProgress = true
        defer {
            if revision == analysisRevision {
                isAreaCAnalysisInProgress = false
            }
        }

        let analysisText = text.convertingDigitsToHanzi
        let activeLanguages = selectedLanguages.filter { $0 != "pinyin" }
        var mergedTokens: [ChineseToken] = []

        for lang in activeLanguages {
            let tokens = await analyser.analyse(analysisText, targetLanguage: lang, breakdownToCharacters: decomposeToChars)
            guard revision == analysisRevision else { return }
            if let failure = analyser.lastFailureDescription {
                let message = "\(analysisLanguageName(for: lang)) glosses: \(failure)"
                analysisTranslationIssue = [analysisTranslationIssue, message]
                    .compactMap { $0 }
                    .joined(separator: " · ")
            }
            mergedTokens = mergedTokens.isEmpty ? tokens : mergeTokens(mergedTokens, with: tokens, language: lang)
        }

        if activeLanguages.isEmpty {
            mergedTokens = await analyser.analyse(analysisText, targetLanguage: "en", breakdownToCharacters: decomposeToChars)
            guard revision == analysisRevision else { return }
            if let failure = analyser.lastFailureDescription {
                analysisTranslationIssue = "English glosses: \(failure)"
            }
        }

        if selectedLanguages.contains("pinyin") {
            mergedTokens = mapTokensToPinyin(mergedTokens)
        }
        areaC = mergedTokens
    }

    func analysisLanguageName(for code: String) -> String {
        switch code {
        case "fi": return "Finnish"
        case "ru": return "Russian"
        case "sv": return "Swedish"
        case "en": return "English"
        default: return code.uppercased()
        }
    }

    func mergeTokens(_ base: [ChineseToken], with incoming: [ChineseToken], language: String) -> [ChineseToken] {
        guard base.count == incoming.count else { return base }
        var result: [ChineseToken] = []
        for (index, var baseToken) in base.enumerated() {
            let incomingToken = incoming[index]
            if let incomingTranslation = incomingToken.translations[language] {
                baseToken.translations[language] = incomingTranslation
            }
            if !baseToken.children.isEmpty && baseToken.children.count == incomingToken.children.count {
                baseToken.children = mergeTokens(baseToken.children, with: incomingToken.children, language: language)
            }
            result.append(baseToken)
        }
        return result
    }

    func requestSpeechRecognitionIfNeeded() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SpeechRecognitionService.shared.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    func requestMicrophoneIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }
    func requestSystemAudioCaptureIfNeeded() async -> Bool {
        audioCapturePermission.refresh()
        return audioCapturePermission.status != .denied
    }

    func swapTranslationDirection() {
        invalidateCurrentTranslationRequest()
        // A swap is an explicit history checkpoint: preserve the phrase that
        // leaves Area A and the phrase that becomes the new Area A.
        recordAreaAHistory()
        isSwapping = true
        defer { isSwapping = false }
        let tempLang = sourceLanguage
        sourceLanguage = targetLanguage
        targetLanguage = tempLang

        let tempText = areaA.trimmingCharacters(in: .newlines)
        replaceAreaA(areaB.trimmingCharacters(in: .newlines))
        areaB = tempText
        recordAreaAHistory()

        if enableBrokenPhoneSwap {
            scheduleTranslation()
        } else {
            isAreaBTranslationInProgress = false
        }
    }
        
    func voiceIdentifier(for language: String) -> String? {
        switch language.lowercased().prefix(2) {
        case "zh": return chineseVoiceIdentifier
        case "en": return englishVoiceIdentifier
        case "ru": return russianVoiceIdentifier
        case "fi": return finnishVoiceIdentifier
        case "sv": return swedishVoiceIdentifier
        default:   return nil
        }
    }
    
    /// Load Area A from outside the editor (history, playlist, selected
    /// analysis text, A/B swap). The old caret no longer refers to this text,
    /// so reset it: dictation then starts at the end rather than inserting at a
    /// stale offset that may land in the middle of the new phrase.
    func replaceAreaA(_ text: String) {
        areaA = text
        micPronunciationSegments = []
        areaASelection = NSRange(location: NSNotFound, length: 0)
        // Any non-playlist load breaks the PV playlist session ownership so
        // HT Main ↑/↓ returns to recent-phrase history. Playlist-driven loads
        // restore ownership in the LoadPhraseToAreaA handler.
        PhraseStore.shared.currentlyPlayingPhraseID = nil
        notifyAreaAExternallyReplaced()
    }

    func previewPronunciationAlternative(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rate = PhraseStore.shared.speechRate
        let voice = voiceIdentifier(for: sourceLanguage)
        SpeechSynthesisService.shared.speak(
            text: trimmed,
            language: sourceLanguage,
            rate: rate,
            voiceIdentifier: voice
        )
    }

    /// Replace the heard segment in Area A with the selected alternative.
    /// Uses the stored range when it still points to the same heard text;
    /// otherwise falls back to the first matching occurrence of the heard text.
    func applyPronunciationAlternative(_ alternative: String, for segment: MicPronunciationSegment) {
        let replacement = alternative.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty else { return }
        let ns = areaA as NSString
        let fullLen = ns.length
        let range: NSRange?
        if segment.range.location != NSNotFound,
           NSMaxRange(segment.range) <= fullLen,
           ns.substring(with: segment.range) == segment.substring {
            range = segment.range
        } else {
            let found = ns.range(of: segment.substring)
            range = found.location == NSNotFound ? nil : found
        }
        guard let range else { return }
        let before = ns.substring(to: range.location)
        let after = ns.substring(from: NSMaxRange(range))
        let newText = before + replacement + after
        let caret = (before as NSString).length + (replacement as NSString).length
        areaA = newText
        micPronunciationSegments = []
        areaASelection = NSRange(location: caret, length: 0)
        recordAreaAHistory()
    }

    func clear() {
        stopListening()
        isClearingRecording = true
        areaA = ""
        micPronunciationSegments = []
        isClearingRecording = false
        areaASelection = NSRange(location: NSNotFound, length: 0)
        notifyAreaAExternallyReplaced()
    }

    func clearAll() {
        stopListening()
        isClearingRecording = true
        areaA = ""
        micPronunciationSegments = []
        isClearingRecording = false
        areaASelection = NSRange(location: NSNotFound, length: 0)
        areaB = ""
        isAreaBTranslationInProgress = false
        notes = ""
        areaC = []
        russianAreaC = []
        analysisTranslationIssue = nil
        permissionErrorMessage = nil
        notifyAreaAExternallyReplaced()
    }

    /// In-place typing/dictation keeps a pending YouTube clip valid, while any
    /// whole-phrase replacement (history, PV load, Clear, selected text) does not.
    private func notifyAreaAExternallyReplaced() {
        NotificationCenter.default.post(
            name: Notification.Name("HTAreaAExternallyReplaced"),
            object: windowID
        )
    }
}
