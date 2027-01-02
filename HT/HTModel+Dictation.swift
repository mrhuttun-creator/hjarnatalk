import Foundation
import AVFoundation
import ApplicationServices
import Combine
import Speech
import SwiftUI

// Focused extension split from HTModel.swift (mechanical, no behavior change).
extension HTModel {
    // MARK: - Dictation insertion

    /// Wire live recognition for one dictation session. Results are applied on
    /// the main queue only while `sessionID` is still the active session, so a
    /// stopped or cleared session cannot repopulate Area A with older speech.
    func installDictationCallbacks(
        sessionID: UUID,
        context: (prefix: String, suffix: String),
        usesSpaces: Bool,
        sourceName: String,
        capturesPronunciation: Bool
    ) {
        let service = SpeechRecognitionService.shared
        service.onTranscriptUpdated = nil
        final class ObservationBox { var observations: [MicPronunciationObservation] = [] }
        let box = ObservationBox()
        service.onPronunciationUpdated = capturesPronunciation ? { observations, _ in
            box.observations = observations
        } : nil
        service.onTranscript = { [weak self] transcript, _ in
            DispatchQueue.main.async {
                guard let self, self.dictationSessionID == sessionID else { return }
                let composed = self.composeDictation(
                    transcript,
                    prefix: context.prefix,
                    suffix: context.suffix,
                    usesSpaces: usesSpaces
                )
                self.areaA = composed.text
                self.areaASelection = NSRange(location: composed.caret, length: 0)

                if capturesPronunciation {
                    var actualPrefix = context.prefix
                    if usesSpaces, let last = actualPrefix.last, !last.isWhitespace, !actualPrefix.isEmpty {
                        actualPrefix += " "
                    }
                    let prefixUTF16 = (actualPrefix as NSString).length
                    self.micPronunciationSegments = box.observations.compactMap { observation in
                        let range = self.shiftedPronunciationRange(
                            observation.range,
                            prefixUTF16: prefixUTF16,
                            transcriptUTF16: Int.max,
                            composedText: self.areaA
                        )
                        guard let range else { return nil }
                        return MicPronunciationSegment(
                            substring: observation.substring,
                            range: range,
                            confidence: observation.confidence,
                            alternatives: observation.alternatives,
                            isFinal: observation.isFinal
                        )
                    }
                } else {
                    self.micPronunciationSegments = []
                }
            }
        }
        service.onError = { [weak self] error in
            Task { @MainActor in
                guard let self, self.dictationSessionID == sessionID else { return }
                self.permissionErrorMessage = "\(sourceName) listening stopped: \(error.localizedDescription)"
                self.stopListening()
            }
        }
    }

    /// Maps a segment range from the recognized transcript into Area A after
    /// dictation inserts the transcript at the captured caret.
    private func shiftedPronunciationRange(
        _ range: NSRange,
        prefixUTF16: Int,
        transcriptUTF16: Int,
        composedText: String
    ) -> NSRange? {
        guard range.location != NSNotFound,
              range.location + range.length <= transcriptUTF16 else { return nil }
        let shifted = NSRange(location: prefixUTF16 + range.location, length: range.length)
        let textLength = (composedText as NSString).length
        guard shifted.location + shifted.length <= textLength else { return nil }
        return shifted
    }

    /// Split Area A around the caret (or replace the selection). If the user
    /// never placed a caret, treat the end of the text as the insertion point
    /// so dictation still behaves like before.
    func dictationContext() -> (prefix: String, suffix: String) {
        let text = areaA as NSString
        guard areaASelection.location != NSNotFound else { return (areaA, "") }

        let location = min(max(0, areaASelection.location), text.length)
        let length = min(max(0, areaASelection.length), text.length - location)
        return (
            text.substring(to: location),
            text.substring(from: location + length)
        )
    }

    /// Put the recognized transcript back at the captured caret. Latin/Cyrillic
    /// text gets a separating space at word boundaries; Chinese does not. The
    /// returned caret sits immediately after the transcript so a follow-up
    /// recording continues from there even if the first one started mid-text.
    func composeDictation(
        _ transcript: String,
        prefix: String,
        suffix: String,
        usesSpaces: Bool
    ) -> (text: String, caret: Int) {
        guard usesSpaces else {
            let text = prefix + transcript + suffix
            return (text, ((prefix + transcript) as NSString).length)
        }

        var text = prefix
        var caret = (prefix as NSString).length
        if let last = text.last, !last.isWhitespace {
            text += " "
            caret += 1
        }
        text += transcript
        caret += (transcript as NSString).length

        if let first = suffix.first, !first.isWhitespace {
            let closingPunctuation = CharacterSet(charactersIn: ".,!?;:)]}»”’，。！？；：、")
            if let scalar = first.unicodeScalars.first, !closingPunctuation.contains(scalar) {
                text += " "
            }
        }
        text += suffix

        return (text, caret)
    }

}
