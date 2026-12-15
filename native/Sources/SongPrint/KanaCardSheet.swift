import Foundation
import SongCore

public struct KanaCardWord: Sendable {
    /// A slice of the original phrase, including its punctuation and adjacent whitespace.
    public let original: String
    public let reading: String
}

public struct KanaCardSection: Sendable {
    /// One entry per sung phrase. Each string is a group of words between natural pauses.
    public let phrases: [[String]]
    /// One entry per phrase, paired by word when the original boundaries can be verified.
    public let bilingualPhrases: [[KanaCardWord]]
}

public struct KanaCardSheet: Sendable {
    public let title: String
    public let sections: [KanaCardSection]

    /// `throughSection` is the one-based ending section in the song, including empty sections.
    public init(song: SongDocument, title: String? = nil, throughSection: Int? = nil) throws {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let kana = Self.kana(title) else {
                throw SongError.invalid("カードの曲名は、かなと空白で入力してください。")
            }
            self.title = kana
        } else {
            self.title = title == nil ? Self.kana(song.metadata.title) ?? "" : ""
        }

        var source = song
        if source.metadata.englishReadingMode == nil { source.metadata.englishReadingMode = .connected }
        if let throughSection, throughSection < 1 || throughSection > source.sections.count {
            throw SongError.invalid("最後の節には、曲にある節の番号を1から指定してください。")
        }
        let selectedSections = source.sections.prefix(throughSection ?? source.sections.count)
        var line = 0
        sections = try selectedSections.compactMap { section in
            guard !section.phraseIDs.isEmpty else { return nil }
            let phrases = try section.phraseIDs.map { id in
                line += 1
                guard let phrase = source.phrase(id) else {
                    throw SongError.invalid("\(line)行目の歌詞が見つかりません。曲の歌詞を確認してください。")
                }
                return try Self.cardPhrase(phrase, song: source, line: line)
            }
            return KanaCardSection(phrases: phrases.map(\.groups), bilingualPhrases: phrases.map(\.pairs))
        }
        guard !sections.isEmpty else { throw SongError.invalid("カードにする歌詞を入力してください。") }
    }

    private static func cardPhrase(_ phrase: Phrase, song: SongDocument, line: Int) throws
        -> (groups: [String], pairs: [KanaCardWord]) {
        let words = song.words(in: phrase)
        let sourceError = SongError.invalid("\(line)行目の原文と単語の並びを確認してください。")
        guard !words.isEmpty, words.count == phrase.wordIDs.count else { throw sourceError }

        // Legacy documents may store commas only in the original, while Japanese entry can
        // include explicit furigana beside a word. Use the same tokenization as the editor.
        let tokens = Syllabifier.tokenize(phrase.originalText, language: song.language(of: phrase))
        let original = tokens.map(\.surface).joined(separator: " ")
        let letters = spelling(original)
        guard letters == words.map({ spelling($0.surface) }).joined() else { throw sourceError }
        var pauseAfter = Set<Int>()
        var position = 0
        for character in original.lowercased() {
            if ",;:.!?、。！？；：，".contains(character) { pauseAfter.insert(position) }
            if !character.isWhitespace && !character.isPunctuation { position += 1 }
        }

        var groups: [String] = []
        var sungWords: [KanaCardWord] = []
        var group: [String] = []
        position = 0
        for word in words {
            let count = spelling(word.surface).count
            let display = song.selectedPronunciation(for: word)
            // Some legacy lyric entries keep a free-standing comma as a word. Punctuation
            // with an explicit reading is still sung (for example, an ampersand read aloud).
            if count == 0 && display.reading.isEmpty && word.surface.allSatisfy({
                $0.isWhitespace || ",;:.!?、。！？；：，…—–-「」『』（）()“”‘’\"'".contains($0)
            }) { continue }
            guard song.syllables(in: word).count == word.syllableIDs.count,
                  let reading = kana(display.reading) else {
                throw SongError.invalid("\(line)行目の「\(word.surface)」のカタカナ読みを確認してください。")
            }
            group.append(reading)
            sungWords.append(.init(original: word.surface, reading: reading))
            position += count
            if pauseAfter.contains(position) {
                groups.append(group.joined(separator: " "))
                group.removeAll(keepingCapacity: true)
            }
        }
        if !group.isEmpty { groups.append(group.joined(separator: " ")) }
        guard !groups.isEmpty else { throw sourceError }
        return (groups, pairedWords(sungWords, in: phrase.originalText))
    }

    private static func pairedWords(_ words: [KanaCardWord], in original: String) -> [KanaCardWord] {
        let tokens = original.split(whereSeparator: \.isWhitespace)
        // A separated punctuation mark or an edited word boundary can make a word-by-word
        // match ambiguous. Keep the complete original and its readings together in that case.
        guard tokens.count == words.count,
              zip(tokens, words).allSatisfy({ matches(String($0), surface: $1.original) }) else {
            return [.init(original: original, reading: words.map(\.reading).joined(separator: " "))]
        }
        return tokens.indices.map { index in
            let start = index == 0 ? original.startIndex : tokens[index].startIndex
            let next = index + 1
            let end = next == tokens.count ? original.endIndex : tokens[next].startIndex
            return .init(original: String(original[start..<end]), reading: words[index].reading)
        }
    }

    private static func matches(_ token: String, surface: String) -> Bool {
        func comparable(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "’", with: "'")
        }
        let text = comparable(token), stored = comparable(surface)
        if text == stored { return true }
        // Older packages can store the trailing comma only in the phrase. Keep internal
        // apostrophes and hyphens significant so different word forms cannot match by accident.
        let core = text.trimmingCharacters(in: .punctuationCharacters)
        return !core.isEmpty && core == stored.trimmingCharacters(in: .punctuationCharacters)
    }

    private static func spelling(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    /// Normalize the stored reading as a whole. Unknown characters or a missing-syllable
    /// marker invalidate the word instead of silently shortening it on the card.
    private static func kana(_ text: String) -> String? {
        var result = ""
        var space = false
        var hasSyllable = false
        let normalized = text.folding(options: .widthInsensitive, locale: nil).precomposedStringWithCanonicalMapping
        for scalar in normalized.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { space = true; continue }
            if scalar == "・" || scalar == "·" {
                guard hasSyllable else { return nil }
                hasSyllable = false
                continue
            }
            if scalar == "‿" { continue }
            let letter: Unicode.Scalar
            switch scalar.value {
            case 0x3041...0x3096: letter = Unicode.Scalar(scalar.value + 0x60)!
            case 0x30A1...0x30FA, 0x30FC: letter = scalar
            default: return nil
            }
            if space && !result.isEmpty { result.append(" ") }
            result.unicodeScalars.append(letter)
            hasSyllable = true
            space = false
        }
        return hasSyllable ? result : nil
    }
}
