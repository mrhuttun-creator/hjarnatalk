import SwiftUI
import AppKit

struct PlaylistManagerView: View {
    @ObservedObject private var store = PhraseStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Manage Playlists")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .fontWeight(.semibold)
            }
            .padding(12)

            Divider()

            if store.playlists.isEmpty {
                Text("No playlists created")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
            } else {
                List {
                    ForEach(Array(store.playlists.enumerated()), id: \.element.id) { index, playlist in
                        HStack(spacing: 12) {
                            Text(verbatim: playlist.name)
                                .lineLimit(1)
                            
                            Spacer()

                            HStack(spacing: 4) {
                                Button {
                                    store.movePlaylist(id: playlist.id, offset: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .padding(4)
                                        .contentShape(Rectangle())
                                }
                                .disabled(index == 0)
                                .pointingHandCursor()
                                .help("Move up")

                                Button {
                                    store.movePlaylist(id: playlist.id, offset: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .padding(4)
                                        .contentShape(Rectangle())
                                }
                                .disabled(index == store.playlists.count - 1)
                                .pointingHandCursor()
                                .help("Move down")
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset)
                .frame(width: 260, height: 200)
            }
        }
    }
}

// MARK: - Chinese naturalness evaluation (browser + paste-back)

extension ChineseNaturalness {
    var pvTint: Color {
        switch self {
        case .natural: return .green
        case .plausible: return .orange
        case .questionable: return .pink
        case .gibberish: return .red
        }
    }
}

enum NaturalnessEvaluationContext: Identifiable {
    case single(SavedPhrase)
    case batch([SavedPhrase])

    var id: String {
        switch self {
        case .single(let phrase): return "single-\(phrase.id.uuidString)"
        case .batch(let phrases): return "batch-\(phrases.count)-\(phrases.first?.id.uuidString ?? "empty")"
        }
    }
}

/// Plain Google search, no API key: HT copies a question, the user pastes back
/// whatever Google said, and the question, answer and similar phrases are kept.
struct NaturalnessEvaluationSheet: View {
    let context: NaturalnessEvaluationContext
    static let batchSize = 25

    @ObservedObject private var store = PhraseStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var questionText = ""
    @State private var useAIMode = true
    @State private var pastedAnswer = ""
    @State private var alternativesText = ""
    @State private var selectedBadge: ChineseNaturalness?
    @State private var detectedSuggestion: ChineseNaturalness?
    @State private var note = ""
    @State private var statusMessage = ""

    private var phrases: [SavedPhrase] {
        switch context {
        case .single(let phrase): return [phrase]
        case .batch(let batch): return batch
        }
    }

    private var isBatch: Bool {
        if case .batch = context { return true }
        return false
    }

    private var prompt: String {
        guard let first = phrases.first else { return "" }
        if !isBatch {
            // Deliberately the same plain one-liner the user already types.
            return "is proper chinese \(first.hanzi)"
        }

        let lines = phrases.enumerated().map { index, phrase in
            "\(index + 1). \(phrase.hanzi) (\(phrase.pinyin)) — \(phrase.translation)"
        }
        return """
        Rate the Chinese in each numbered phrase. Reply with one line per phrase, using exactly this format:
        1 | Natural Chinese | short reason

        Use only these ratings: Natural Chinese / Plausible Chinese / Crap, maybe meaningful / Complete gibberish.
        Judge the Chinese itself; treat the translation only as a hint.

        \(lines.joined(separator: "\n"))
        """
    }

    private var parsedResults: [(UUID, ChineseNaturalness, String)] {
        guard isBatch else { return [] }
        var results: [(UUID, ChineseNaturalness, String)] = []
        var seen = Set<UUID>()
        for rawLine in pastedAnswer.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(separator: "|", maxSplits: 2)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 2,
                  let number = Int(parts[0]),
                  number >= 1, number <= phrases.count,
                  let badge = ChineseNaturalness.detect(in: parts[1]) else { continue }
            let phrase = phrases[number - 1]
            guard seen.insert(phrase.id).inserted else { continue }
            let reason = parts.count > 2 ? parts[2] : ""
            results.append((phrase.id, badge, reason))
        }
        return results
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isBatch ? "Check \(phrases.count) unchecked phrases" : "Check this phrase")
                .font(.headline)

            Text("Edit the question if you like, then choose AI Mode for a shorter answer or Web for the regular search. Paste what Google said; the question, mode, answer and similar phrases are kept for later.")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextEditor(text: $questionText)
                .font(.callout)
                .frame(height: 44)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                }
                .help("The exact text copied and searched")

            HStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(questionText, forType: .string)
                    statusMessage = "Question copied to clipboard"
                    if let url = googleURL(for: questionText, aiMode: useAIMode) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open Google", systemImage: "safari")
                }
                .buttonStyle(.borderedProminent)

                Picker("", selection: $useAIMode) {
                    Text("AI Mode").tag(true)
                    Text("Web").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .help("AI Mode gives a shorter answer; Web is the regular search")

                Text(statusMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            TextEditor(text: $pastedAnswer)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 100)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                }
                .help(isBatch
                      ? "Paste lines like: 1 | Natural Chinese | short reason"
                      : "Paste Google's whole answer here")
                .onChange(of: pastedAnswer) { _, newValue in
                    guard !isBatch else { return }
                    let suggestion = ChineseNaturalness.detect(in: newValue)
                    detectedSuggestion = suggestion
                    if let suggestion { selectedBadge = suggestion }
                    if alternativesText.isEmpty {
                        alternativesText = Self.extractAlternatives(
                            from: newValue,
                            excluding: phrases.first?.hanzi ?? ""
                        ).joined(separator: "\n")
                    }
                    if note.isEmpty {
                        note = Self.extractReason(from: newValue)
                    }
                }

            if isBatch {
                Text(parsedResults.isEmpty
                     ? "No rated lines recognised yet — expected: 1 | Natural Chinese | reason"
                     : "Recognised \(parsedResults.count) of \(phrases.count) ratings")
                    .font(.caption)
                    .foregroundStyle(parsedResults.isEmpty ? Color.secondary : Color.green)
            } else {
                Text("Similar phrases — one per line")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $alternativesText)
                    .font(.callout)
                    .frame(height: 64)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    }
                    .help("Google often lists variations with slightly different emphasis; edit this list freely")

                HStack {
                    Picker("Rating", selection: $selectedBadge) {
                        Text("Choose a rating").tag(nil as ChineseNaturalness?)
                        ForEach(ChineseNaturalness.allCases) { badge in
                            Text(badge.rawValue).tag(badge as ChineseNaturalness?)
                        }
                    }
                    TextField("Reason / note (auto-filled, editable)", text: $note)
                        .textFieldStyle(.roundedBorder)
                }
                if let detectedSuggestion {
                    Text("From the answer: \(detectedSuggestion.rawValue) — override if wrong")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                if case .single(let phrase) = context, phrase.naturalnessBadge != nil {
                    Button("Clear Badge", role: .destructive) {
                        store.setNaturalness(for: phrase.id, badge: nil, note: nil)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button(isBatch ? "Save \(parsedResults.count) Badges" : "Save Badge") {
                    apply()
                }
                .buttonStyle(.borderedProminent)
                .disabled((isBatch && parsedResults.isEmpty) || (!isBatch && selectedBadge == nil))
            }
        }
        .padding(16)
        .frame(width: 560, height: isBatch ? 520 : 560)
        .onAppear {
            questionText = prompt
            if case .single(let phrase) = context {
                if let raw = phrase.naturalnessBadge,
                   let badge = ChineseNaturalness(rawValue: raw) {
                    selectedBadge = badge
                    detectedSuggestion = badge
                }
                questionText = phrase.naturalnessQuery ?? prompt
                useAIMode = phrase.naturalnessSearchMode != "web"
                pastedAnswer = phrase.naturalnessAnswer ?? ""
                alternativesText = phrase.naturalnessAlternatives.joined(separator: "\n")
                note = phrase.naturalnessNote ?? ""
            }
        }
    }

    private func apply() {
        if isBatch {
            for (id, badge, reason) in parsedResults {
                store.setNaturalness(
                    for: id,
                    badge: badge,
                    note: reason.isEmpty ? nil : reason,
                    query: questionText,
                    answer: reason.isEmpty ? nil : reason,
                    searchMode: useAIMode ? "ai" : "web"
                )
            }
        } else if case .single(let phrase) = context, let selectedBadge {
            let alternatives = alternativesText
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            store.setNaturalness(
                for: phrase.id,
                badge: selectedBadge,
                note: note.isEmpty ? nil : note,
                query: questionText,
                answer: pastedAnswer.isEmpty ? nil : pastedAnswer,
                alternatives: alternatives,
                searchMode: useAIMode ? "ai" : "web"
            )
        }
        dismiss()
    }

    /// The verdict sentence from Google's answer, used as a starting point for
    /// the reason field. Never overwrites text the user has already typed.
    private static func extractReason(from answer: String) -> String {
        let flat = answer
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "" }
        let firstSentence: String
        if let period = flat.firstIndex(of: ".") {
            firstSentence = String(flat[...period])
        } else {
            firstSentence = flat
        }
        return String(firstSentence.prefix(160))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pull the short Chinese lines out of a Google answer — typically the
    /// "Common Variations" list. Editable in the sheet, so heuristics are fine.
    private static func extractAlternatives(from answer: String, excluding original: String) -> [String] {
        var result: [String] = []
        for rawLine in answer.split(whereSeparator: \.isNewline) {
            var line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            while let first = line.first, ["•", "-", "*", "·"].contains(first) {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            for delimiter in ["(", "（", " - ", "—", ":"] {
                if let range = line.range(of: delimiter) {
                    line = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”‘' "))
            guard !line.isEmpty, line != original, line.count <= 24 else { continue }
            let chineseCount = line.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
            guard chineseCount >= 3, !result.contains(line) else { continue }
            result.append(line)
            if result.count >= 8 { break }
        }
        return result
    }

    private func googleURL(for query: String, aiMode: Bool) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        var items = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "hl", value: "en")
        ]
        if aiMode {
            items.append(URLQueryItem(name: "udm", value: "50"))
        }
        components?.queryItems = items
        return components?.url
    }
}

// MARK: - Evaluation history

struct NaturalnessHistorySheet: View {
    @ObservedObject private var store = PhraseStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var selectedPhraseID: UUID?

    private static let historyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var evaluated: [SavedPhrase] {
        store.phrases
            .filter { $0.naturalnessEvaluatedAt != nil }
            .sorted { ($0.naturalnessEvaluatedAt ?? .distantPast) > ($1.naturalnessEvaluatedAt ?? .distantPast) }
    }

    private var filtered: [SavedPhrase] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return evaluated }
        return evaluated.filter { phrase in
            phrase.hanzi.localizedStandardContains(query)
                || phrase.pinyin.localizedStandardContains(query)
                || (phrase.naturalnessQuery?.localizedStandardContains(query) ?? false)
                || (phrase.naturalnessAnswer?.localizedStandardContains(query) ?? false)
                || (phrase.naturalnessNote?.localizedStandardContains(query) ?? false)
                || phrase.naturalnessAlternatives.contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Evaluation history (\(evaluated.count))")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }

            TextField("Search phrases, questions, answers, variations", text: $filter)
                .textFieldStyle(.roundedBorder)

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: evaluated.isEmpty ? "clock" : "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(evaluated.isEmpty
                         ? "No evaluations saved yet."
                         : "No evaluations match that search.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { phrase in
                    Button { selectedPhraseID = phrase.id } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(phrase.hanzi)
                                    .font(.headline)
                                if let raw = phrase.naturalnessBadge,
                                   let badge = ChineseNaturalness(rawValue: raw) {
                                    Text(badge.shortLabel)
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(badge.pvTint.opacity(0.15), in: Capsule())
                                        .foregroundStyle(badge.pvTint)
                                }
                                Spacer()
                                if let date = phrase.naturalnessEvaluatedAt {
                                    Text(Self.historyDateFormatter.string(from: date))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(phrase.naturalnessQuery ?? "")
                                .font(.caption)
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                            if !phrase.naturalnessAlternatives.isEmpty {
                                Text("Variations: \(phrase.naturalnessAlternatives.joined(separator: " · "))")
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
        }
        .padding(12)
        .frame(width: 640, height: 480)
        .sheet(isPresented: Binding(
            get: { selectedPhraseID != nil },
            set: { presented in
                if !presented { selectedPhraseID = nil }
            }
        )) {
            if let id = selectedPhraseID,
               let phrase = store.phrases.first(where: { $0.id == id }) {
                NaturalnessDetailSheet(phrase: phrase)
            }
        }
    }
}

struct NaturalnessDetailSheet: View {
    let phrase: SavedPhrase
    @ObservedObject private var store = PhraseStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showingEvaluation = false
    @State private var copyStatus = ""

    private var badge: ChineseNaturalness? {
        guard let raw = phrase.naturalnessBadge else { return nil }
        return ChineseNaturalness(rawValue: raw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Evaluation detail")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(phrase.hanzi).font(.title3).fontWeight(.semibold)
                Text(phrase.pinyin).font(.subheadline).foregroundStyle(.secondary)
                if let badge {
                    Text(badge.rawValue)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badge.pvTint.opacity(0.15), in: Capsule())
                        .foregroundStyle(badge.pvTint)
                }
                if let mode = phrase.naturalnessSearchMode {
                    Text(mode == "ai" ? "AI Mode" : "Web")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(phrase.translation).font(.callout)

            if let query = phrase.naturalnessQuery, !query.isEmpty {
                detailHeading("Question asked")
                Text(query)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if let answer = phrase.naturalnessAnswer, !answer.isEmpty {
                detailHeading("Google's answer")
                ScrollView {
                    Text(answer)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if !phrase.naturalnessAlternatives.isEmpty {
                detailHeading("Similar phrases")
                ForEach(phrase.naturalnessAlternatives, id: \.self) { alternative in
                    HStack(spacing: 8) {
                        Text(alternative).textSelection(.enabled)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(alternative, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .padding(3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Copy this variation")
                    }
                }
            }

            if let note = phrase.naturalnessNote, !note.isEmpty {
                detailHeading("Reason")
                Text(note).font(.caption).foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            HStack {
                Button {
                    var components = URLComponents(string: "https://www.google.com/search")
                    var items = [
                        URLQueryItem(name: "q", value: phrase.naturalnessQuery ?? "is proper chinese \(phrase.hanzi)"),
                        URLQueryItem(name: "hl", value: "en")
                    ]
                    if phrase.naturalnessSearchMode != "web" {
                        items.append(URLQueryItem(name: "udm", value: "50"))
                    }
                    components?.queryItems = items
                    if let url = components?.url { NSWorkspace.shared.open(url) }
                } label: {
                    Label("Search Again", systemImage: "safari")
                }
                Button("Edit Badge") { showingEvaluation = true }
                Button("Save copy in Notes") {
                    store.copyEvaluationIntoNotes(for: phrase.id)
                    copyStatus = "Saved in this phrase's Notes — also included when loading into HT Main"
                }
                Spacer()
            }
            if !copyStatus.isEmpty {
                Text(copyStatus)
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
        .padding(16)
        .frame(width: 600, height: 600)
        .sheet(isPresented: $showingEvaluation) {
            NaturalnessEvaluationSheet(context: .single(phrase))
        }
    }

    @ViewBuilder
    private func detailHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}
