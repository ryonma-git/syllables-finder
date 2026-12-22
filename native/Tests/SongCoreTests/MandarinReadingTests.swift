import Foundation
import Testing
import SongCore

struct MandarinReadingTests {
    @Test func chineseGenerationKeepsToneMarksSeparateFromKanaAndIPA() throws {
        var song = try SongGenerationRequest(title: "練習", sourceLanguage: "zh", lyrics: "生日").makeDocument()
        #expect(song.usesPinyin && !song.usesIPA)
        #expect(song.syllables.compactMap { $0.pinyin?.value } == ["shēng", "rì"])
        #expect(song.syllables.allSatisfy { $0.reading.value.isEmpty && $0.ipa.value.isEmpty })
        song.syllables[0].ipa.edit("ʂəŋ˥")
        song.syllables[0].reading.edit("ション")
        song.syllables[0].pinyin?.edit("Shēng")
        let saved = try SongDocument.decode(song.encoded())
        #expect(saved == song)
        #expect(saved.pinyin(for: saved.syllables[0]) == "Shēng")
        #expect(saved.syllables[0].reading.value == "ション")
        #expect(saved.syllables[0].ipa.value == "ʂəŋ˥")
        let id = song.words[0].id
        #expect(throws: SongError.self) { try song.resyllabify(wordID: id, language: "zh") }
    }

    @Test func mixedLinesAndMissingPinyinNeverExposeNotes() throws {
        var song = try SongGenerationRequest(title: "練習", sourceLanguage: "en", lyrics: "day").makeDocument()
        song.appendPhrase(text: "好", language: "zh", syllabify: true)
        song.phrases[1].language = "zh-Hans"
        #expect(song.usesPinyin && song.usesIPA)
        #expect(song.selectedPronunciation(for: song.words[0]).pinyin == nil)
        #expect(song.pinyin(for: song.syllables[0]) == nil)
        let last = song.words.count - 1
        let index = song.syllables.count - 1
        song.syllables[index].pinyin = nil
        song.syllables[index].reading.edit("ハオ")
        song.words[last].notes.edit("先生用のメモ")
        let copy = try SongDocument.decode(song.encoded())
        #expect(copy.selectedPronunciation(for: copy.words[last]).pinyin == "")
        #expect(copy.selectedPronunciation(for: copy.words[last]).reading == "ハオ")
        #expect(copy.words[last].notes.value == "先生用のメモ")
    }

    @Test func legacyPinyinMovesOnlyAutomaticReadings() throws {
        var song = try SongGenerationRequest(title: "練習", sourceLanguage: "zh", lyrics: "你好").makeDocument()
        let source = FieldSource(.rule, provider: "Syllabifier")
        song.syllables[0].pinyin = nil
        song.syllables[0].reading = .init("nǐ", source: source)
        song.syllables[1].pinyin = nil
        song.syllables[1].reading = .init("ハオ", source: source, userEdited: true)
        let copy = try SongDocument.decode(song.encoded())
        #expect(copy.syllables[0].pinyin == song.syllables[0].reading)
        #expect(copy.syllables[0].reading.value == "")
        #expect(copy.syllables[1] == song.syllables[1])
        #expect(try SongDocument.decode(copy.encoded()) == copy)
    }
}
