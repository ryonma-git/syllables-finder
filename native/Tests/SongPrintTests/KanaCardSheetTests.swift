import Foundation
import SongCore
import SongPrint
import Testing

struct KanaCardSheetTests {
    private func example() -> SongDocument {
        var song = SongDocument()
        song.metadata.title = "Song"
        song.appendPhrase(text: "Blue Sky", language: "en", syllabify: true)
        song.syllables[0].reading.edit("ぶるー")
        song.syllables[1].reading.edit("ｽ･ｶｲ")
        return song
    }

    @Test func usesTheOriginalPhraseOrderAndPunctuationEvenWhenOldWordSurfacesOmitIt() throws {
        var song = example()
        song.phrases[0].originalText = "Blue, sky!"
        song.sections.append(.init(title: "次の節"))
        song.appendPhrase(text: "Run", language: "en", syllabify: true)
        song.syllables[2].reading.edit("ラン")
        song.appendPhrase(text: "Run", language: "en", syllabify: true)
        song.syllables[3].reading.edit("ラン")
        song.sections.reverse()
        let sheet = try KanaCardSheet(song: song)
        #expect(sheet.title.isEmpty)
        #expect(sheet.sections.map(\.phrases) == [[["ラン"], ["ラン"]], [["ブルー", "スカイ"]]])
    }

    @Test func endsAtTheSpecifiedOriginalSectionAndDoesNotRequireLaterReadings() throws {
        var song = example()
        song.sections.insert(.init(title: "前奏"), at: 0)
        song.sections.append(.init(title: "後の節"))
        song.appendPhrase(text: "Next")
        #expect(try KanaCardSheet(song: song, throughSection: 2).sections.map(\.phrases) == [[["ブルー スカイ"]]])
        #expect(throws: SongError.invalid("カードにする歌詞を入力してください。")) {
            try KanaCardSheet(song: song, throughSection: 1)
        }
        #expect(throws: SongError.invalid("2行目の「Next」のカタカナ読みを確認してください。")) {
            try KanaCardSheet(song: song, throughSection: 3)
        }
    }

    @Test func pairsReadingsWithExactOriginalWordsIncludingWhitespaceAndApostrophes() throws {
        var song = example()
        song.words[0].surface = "we're"
        song.words[1].surface = "here"
        song.syllables[0].reading.edit("ウィア")
        song.syllables[1].reading.edit("ヒア")
        let original = "  “We’re,”\t   HERE!  "
        song.phrases[0].originalText = original
        let cards = try KanaCardSheet(song: song)
        let pairs = cards.sections[0].bilingualPhrases[0]
        #expect(pairs.map(\.original) == ["  “We’re,”\t   ", "HERE!  "])
        #expect(pairs.map(\.reading) == ["ウィア", "ヒア"])
        #expect(pairs.map(\.original).joined() == original)
        #expect(cards.sections[0].phrases == [["ウィア", "ヒア"]])
    }

    @Test func keepsTheWholePhraseWhenStoredWordBoundariesCannotBeMatched() throws {
        var song = example()
        song.phrases[0].originalText = "  Bluesky!  "
        let cards = try KanaCardSheet(song: song)
        let pairs = cards.sections[0].bilingualPhrases[0]
        #expect(pairs.count == 1)
        #expect(pairs.first?.original == song.phrases[0].originalText)
        #expect(pairs.first?.reading == "ブルー スカイ")
        #expect(cards.sections[0].phrases == [["ブルー スカイ"]])
    }

    @Test func keepsJapaneseTextAndFuriganaTogetherWhenTheOriginalHasNoWordSpaces() throws {
        var song = example()
        song.metadata.sourceLanguage = "ja"
        song.words[0].surface = "青"
        song.words[1].surface = "空"
        song.syllables[0].reading.edit("アオ")
        song.syllables[1].reading.edit("ゾラ")
        song.phrases[0].originalText = "青（あお）空（ぞら）"
        let sheet = try KanaCardSheet(song: song)
        #expect(sheet.sections[0].phrases == [["アオ ゾラ"]])
        let pairs = sheet.sections[0].bilingualPhrases[0]
        #expect(pairs.count == 1)
        #expect(pairs.first?.original == song.phrases[0].originalText)
        #expect(pairs.first?.reading == "アオ ゾラ")
    }

    @Test func preservesRepeatedPhrasesAndExcludesUnselectedEnglishText() throws {
        var song = example()
        song.sections.append(.init(title: "繰り返し"))
        for _ in 0..<2 {
            song.appendPhrase(text: "Blue Sky", language: "en", syllabify: true)
            song.syllables[song.syllables.count - 2].reading.edit("ブルー")
            song.syllables[song.syllables.count - 1].reading.edit("スカイ")
        }
        song.sections.append(.init(title: "対象外"))
        song.appendPhrase(text: "unread")
        let sections = try KanaCardSheet(song: song, throughSection: 2).sections
        #expect(sections.map { $0.bilingualPhrases.count } == [1, 2])
        for phrase in sections.flatMap(\.bilingualPhrases) {
            #expect(phrase.map(\.original).joined() == "Blue Sky")
            #expect(phrase.map(\.reading) == ["ブルー", "スカイ"])
        }
    }

    @Test func rejectsAnEndingSectionOutsideTheSong() {
        let song = example()
        for end in [-1, 0, 2] {
            #expect(throws: SongError.invalid("最後の節には、曲にある節の番号を1から指定してください。")) {
                try KanaCardSheet(song: song, throughSection: end)
            }
        }
    }

    @Test func normalizesTitleAndReadingsAndKeepsEveryWordInALongPhrase() throws {
        var song = example()
        song.metadata.title = " あおい　 そら "
        song.appendPhrase(text: Array(repeating: "blue", count: 40).joined(separator: " "), language: "en", syllabify: true)
        for i in 2..<song.syllables.count { song.syllables[i].reading.edit("ﾌﾞﾙｰ") }
        let sheet = try KanaCardSheet(song: song)
        #expect(sheet.title == "アオイ ソラ")
        #expect(sheet.sections[0].phrases[0] == ["ブルー スカイ"])
        #expect(sheet.sections[0].phrases[1] == [Array(repeating: "ブルー", count: 40).joined(separator: " ")])
        #expect(try KanaCardSheet(song: song, title: "そら").title == "ソラ")
        #expect(throws: SongError.self) { try KanaCardSheet(song: song, title: "Blues・ソング") }
    }

    @Test func retainsReadingModeAndUsesAvailableConnectedReadingInLegacyDocuments() throws {
        var song = example()
        song.syllables[0].connectedReading = .init("ブル")
        let original = song
        #expect(try KanaCardSheet(song: song).sections[0].phrases == [["ブル スカイ"]])
        #expect(song == original)
        song.metadata.englishReadingMode = .word
        #expect(try KanaCardSheet(song: song).sections[0].phrases == [["ブルー スカイ"]])
        song.metadata.englishReadingMode = .connected
        #expect(try KanaCardSheet(song: song).sections[0].phrases == [["ブル スカイ"]])
    }

    @Test func allowsTheValidatedWholeWordReadingFromOlderDocuments() throws {
        var song = SongDocument()
        song.appendPhrase(text: "Blue")
        song.words[0].wholePronunciation = .init(surface: "Blue", style: .american, ipa: "blu", reading: "ブルー", source: .init(.dictionary))
        let reopened = try SongDocument.decode(song.encoded())
        #expect(try KanaCardSheet(song: reopened).sections[0].phrases == [["ブルー"]])
    }

    @Test func missingOrMixedReadingIdentifiesTheLineAndWord() {
        var song = example()
        song.appendPhrase(text: "yellow", language: "en", syllabify: true)
        #expect(song.syllables.count == 4)
        song.syllables[2].reading.edit("イエ")
        for invalid in ["", "　", "・", "ロwo", "読み", "㋐", "□"] {
            song.syllables[3].reading.edit(invalid)
            #expect(throws: SongError.invalid("2行目の「yellow」のカタカナ読みを確認してください。")) {
                try KanaCardSheet(song: song)
            }
        }
    }

    @Test func keepsExplicitReadingsOnStandaloneSymbols() throws {
        var song = SongDocument()
        song.appendPhrase(text: "&")
        let symbol = Syllable(parentWordID: song.words[0].id, text: "&", reading: "アンド")
        song.words[0].syllableIDs = [symbol.id]
        song.syllables = [symbol]
        #expect(try KanaCardSheet(song: song).sections[0].phrases == [["アンド"]])
    }

    @Test func rejectsUnrepresentedWordsAndEmptySongs() {
        var song = example()
        song.phrases[0].originalText = "Blue blue sky"
        #expect(throws: SongError.invalid("1行目の原文と単語の並びを確認してください。")) {
            try KanaCardSheet(song: song)
        }
        #expect(throws: SongError.self) { try KanaCardSheet(song: SongDocument()) }
    }
}
