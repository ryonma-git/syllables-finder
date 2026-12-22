import Foundation

extension SongDocument {
    /// The language of the line takes precedence over the language of the song.
    public static func usesPinyin(language: String) -> Bool {
        let tag = language.lowercased()
        return tag == "zh" || tag.hasPrefix("zh-")
    }

    public var usesPinyin: Bool {
        phrases.isEmpty ? Self.usesPinyin(language: metadata.sourceLanguage)
            : phrases.contains { Self.usesPinyin(language: language(of: $0)) }
    }

    public var usesIPA: Bool {
        phrases.isEmpty ? !Self.usesPinyin(language: metadata.sourceLanguage)
            : phrases.contains { !Self.usesPinyin(language: language(of: $0)) }
    }

    func usesPinyin(for word: Word) -> Bool {
        Self.usesPinyin(language: phrase(word.parentPhraseID)?.language ?? metadata.sourceLanguage)
    }

    /// nil selects IPA for other languages. An empty value means this Chinese syllable needs review.
    public func pinyin(for syllable: Syllable) -> String? {
        guard let parent = word(syllable.parentWordID), usesPinyin(for: parent) else { return nil }
        return syllable.pinyin?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Older automatic Mandarin entries used the kana slot. Move only known, untouched
    /// Syllabifier output in memory. Free-form notes and manual readings are never interpreted.
    mutating func separateLegacyPinyin() {
        guard usesPinyin else { return }
        let chineseWords = Set(phrases.filter { Self.usesPinyin(language: language(of: $0)) }.flatMap(\.wordIDs))
        for i in syllables.indices where syllables[i].pinyin == nil && chineseWords.contains(syllables[i].parentWordID) {
            let old = syllables[i].reading
            guard !old.userEdited, old.source.kind == .rule, old.source.provider == "Syllabifier",
                  !old.value.isEmpty, old.value.folding(options: .diacriticInsensitive, locale: nil)
                    .allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            syllables[i].pinyin = old
            syllables[i].reading = .init("")
        }
    }
}
