import SwiftUI
import BetterVoiceCore

/// Vocabulary editor root, shown by the `Window(id: WindowID.vocabulary)` scene.
struct VocabularyRootView: View {
    var body: some View { VocabularyFormView() }
}

// MARK: - Structured vocabulary form

/// Structured editor for `vocabulary.md`, so a non-technical user can't produce an unparseable file. Two plain-language sections
/// mirror `Vocabulary`'s two entry kinds (`terms` / `replacements`); every add, remove, or
/// committed edit persists immediately via `Vocabulary.shared.update(terms:replacements:)`,
/// which itself no-ops (and never rewrites the file) when nothing actually changed.
struct VocabularyFormView: View {
    /// `id` lets `ForEach` track a row across edits/deletes even though `TextField` bindings
    /// mutate the row's text in place — without a stable identity, deleting a middle row would
    /// let SwiftUI reuse/reshuffle the wrong `TextField`'s editing state.
    private struct TermRow: Identifiable {
        let id = UUID()
        var text: String
    }

    private struct FixRow: Identifiable {
        let id = UUID()
        var from: String
        var to: String
    }

    @State private var termRows: [TermRow] = []
    @State private var fixRows: [FixRow] = []

    /// Focus identity for blur-saving. Rows are dynamic, so focus is keyed by row `id` +
    /// which of a fix row's two fields — letting `.onChange(of: focusedField)` fire `save()`
    /// on every focus transition (tab/click-away), not per keystroke.
    private enum Field: Hashable {
        case term(UUID)
        case fixFrom(UUID)
        case fixTo(UUID)
    }
    @FocusState private var focusedField: Field?

    var body: some View {
        Form {
            Section {
                ForEach($termRows) { $row in
                    HStack {
                        TextField(t("Spelling"), text: $row.text)
                            .focused($focusedField, equals: .term(row.id))
                            .onSubmit { save() }
                        removeButton { removeTerm(row.id) }
                    }
                }
                Button(t("Add spelling")) { addTerm() }
            } header: {
                Text(t("Preferred spellings"))
            } footer: {
                Text(t("Names, products, or acronyms you want spelled a certain way."))
            }

            Section {
                ForEach($fixRows) { $row in
                    HStack {
                        TextField(t("When you hear…"), text: $row.from)
                            .focused($focusedField, equals: .fixFrom(row.id))
                            .onSubmit { save() }
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField(t("Write…"), text: $row.to)
                            .focused($focusedField, equals: .fixTo(row.id))
                            .onSubmit { save() }
                        removeButton { removeFix(row.id) }
                    }
                }
                Button(t("Add fix")) { addFix() }
            } header: {
                Text(t("Sound-alike fixes"))
            } footer: {
                Text(t("When speech-to-text mishears a word, always swap it."))
            }
        }
        .formStyle(.grouped)
        .tint(Color.brandAccent)
        .frame(width: 640, height: 560)
        .onAppear {
            Vocabulary.shared.ensureCreated()
            termRows = Vocabulary.shared.terms.map { TermRow(text: $0) }
            fixRows = Vocabulary.shared.replacements.map { FixRow(from: $0.from, to: $0.to) }
        }
        // Blur-save: fires only when focus moves between fields or leaves entirely, flushing
        // the field the user just left. `save()` reads the live `@State` (bindings updated on
        // keystroke) so it persists exactly what was typed, without churning the file watcher
        // on every character (each atomic write re-arms it).
        .onChange(of: focusedField) { save() }
        // Save-on-close safety net, catches an edit in the
        // still-focused field when the window closes without a prior focus change or Return.
        .onDisappear { save() }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t("Remove"))
    }

    private func addTerm() {
        termRows.append(TermRow(text: ""))
        save()
    }

    private func removeTerm(_ id: UUID) {
        termRows.removeAll { $0.id == id }
        save()
    }

    private func addFix() {
        fixRows.append(FixRow(from: "", to: ""))
        save()
    }

    private func removeFix(_ id: UUID) {
        fixRows.removeAll { $0.id == id }
        save()
    }

    /// Guard the markdown round-trip: newlines would split one entry into multiple raw lines,
    /// and an embedded `->`/`→` in a fix field would be mis-split by parseVocabularyMarkdown at
    /// the first delimiter. Neither belongs in a spoken word/phrase, so strip them and collapse
    /// whitespace. Keeps the structured form's promise that it can't produce corrupting data.
    private func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: "->", with: " ")
            .replacingOccurrences(of: "\u{2192}", with: " ")           // → arrow
            .components(separatedBy: .newlines).joined(separator: " ")
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Maps rows to the trimmed/non-empty shapes `Vocabulary.update` expects and persists.
    /// Blank spelling rows and half-filled fixes (either side empty after trimming) are
    /// dropped here rather than validated at input time — the form always shows exactly what
    /// the user typed, including a mid-edit blank row.
    private func save() {
        let terms = termRows
            .map { sanitize($0.text) }
            .filter { !$0.isEmpty }
        let replacements = fixRows.compactMap { row -> VocabularyReplacement? in
            let from = sanitize(row.from)
            let to = sanitize(row.to)
            guard !from.isEmpty, !to.isEmpty else { return nil }
            return VocabularyReplacement(from: from, to: to)
        }
        Vocabulary.shared.update(terms: terms, replacements: replacements)
    }
}
