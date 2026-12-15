import Foundation
import PDFKit
import SongCore
import SongPrint
import Testing

@MainActor
struct KanaCardPDFTests {
    /// Give an ordinary one-syllable word the specified teacher-edited reading.
    private func sheet(title: String, sections: [[String]]) throws -> KanaCardSheet {
        var song = SongDocument()
        song.metadata.title = title
        song.metadata.englishReadingMode = .word
        for (index, section) in sections.enumerated() {
            if index != 0 { song.sections.append(.init(title: "次の節")) }
            for reading in section {
                song.appendPhrase(text: "Blue", language: "en", syllabify: true)
                song.syllables[song.syllables.count - 1].reading.edit(reading)
            }
        }
        return try KanaCardSheet(song: song)
    }

    private func text(_ value: String?) -> String {
        (value ?? "").precomposedStringWithCanonicalMapping.filter { !$0.isWhitespace }
    }

    private func pages(of cards: KanaCardSheet, format: KanaCardFormat) throws -> [PDFPage] {
        let document = try #require(PDFDocument(data: KanaCardPDF.render(cards, format: format)))
        return try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index))
            let paper = page.bounds(for: .mediaBox)
            let width: CGFloat = format == .handout ? 595.28 : 841.89
            let height: CGFloat = format == .handout ? 841.89 : 595.28
            #expect(abs(paper.width - width) < 0.5 && abs(paper.height - height) < 0.5)
            let visible = text(page.string)
            #expect(!visible.isEmpty)
            #expect(visible.unicodeScalars.allSatisfy { (0x30A1...0x30FA).contains($0.value) || $0.value == 0x30FC })
            return page
        }
    }

    @Test func ordinaryVerseAndRepeatedChorusFitOneHandoutOrEightTwoCardPages() throws {
        let verse = ["ソラ","アメ","カゼ","ハレ","ナツ","ユキ","ツキ","ホシ"]
        let refrain = ["ドレミ","ファソ","ラシド","ララ"]
        let lyrics = verse + refrain + refrain
        let cards = try sheet(title: "オト", sections: [verse, refrain + refrain])
        let handout = try pages(of: cards, format: .handout)
        #expect(handout.count == 1)
        #expect(text(handout.first?.string) == "オト" + lyrics.joined())

        let display = try pages(of: cards, format: .display)
        #expect(display.count == 8)
        for (page, start) in zip(display, stride(from: 0, to: lyrics.count, by: 2)) {
            #expect(text(page.string) == lyrics[start] + lyrics[start + 1])
        }
    }

    @Test func oneWrappedLyricStillLeavesRoomForTheWholeRefrain() throws {
        let long = "アオイ ソラニ トリガ ウタウ クモノ ムコウノ モリデ"
        let verse = ["ユキ","ツキ","ユキ","ツキ","ユキ","ツキ",long,"ホシ"]
        let refrain = Array(repeating: "ラララ", count: 8)
        let cards = try sheet(title: "ユキ", sections: [verse,refrain])
        let handout = try pages(of: cards, format: .handout)
        #expect(handout.count == 1)
        #expect(text(handout.first?.string) == text("ユキ" + (verse+refrain).joined()))
    }

    @Test func wrappedGroupDoesNotBorrowTheStartOfTheNextSingingGroup() throws {
        var song = SongDocument()
        song.appendPhrase(text: "Blue, sky", language: "en", syllabify: true)
        song.syllables[0].reading.edit("アオイ アオイ アオイ アオイ アオイ")
        song.syllables[1].reading.edit("クモ")
        let cards = try KanaCardSheet(song: song)
        let display = try pages(of: cards, format: .display)
        let first = try #require(display.first)
        // A child can start a fresh line after the written musical pause.
        let lastLine = first.string?.split(whereSeparator: \.isNewline).last
        #expect(text(lastLine.map(String.init)) == "クモ")
    }

    @Test func anOddFinalDisplayCardOccupiesTheTopHalfOfTheLastPage() throws {
        let cards = try sheet(title: "ウタ", sections: [["ウミ","ナミ"],["カモメ"]])
        let display = try pages(of: cards, format: .display)
        #expect(display.count == 2)
        let last = try #require(display.last)
        let paper = last.bounds(for: .mediaBox)
        let halves = paper.divided(atDistance: paper.height/2, from: .maxYEdge)
        #expect(text(last.selection(for: halves.slice)?.string) == "カモメ")
        #expect(text(last.selection(for: halves.remainder)?.string) == "")
    }

    @Test func longTitleAndUnbrokenLyricsSurviveWrappingAndPageBoundariesInOrder() throws {
        let title = "アサ" + String(repeating: "アカアオ",count: 104) + "ヨル"
        let long = "ソラ" + String(repeating: "キュウカイ",count: 115) + "ホシ"
        let phrase = Array(repeating: "シロ クロ",count: 50).joined(separator: " ")
        let sections = [[long, "トリ", phrase], ["トリ", phrase, "オワリ"]]
        let lyrics = text(sections.flatMap { $0 }.joined())
        let cards = try sheet(title: title, sections: sections)
        for format in KanaCardFormat.allCases {
            let result = try pages(of: cards, format: format)
            #expect(result.count > 1)
            let expected = format == .handout ? title + lyrics : lyrics
            #expect(result.map { text($0.string) }.joined() == expected)
        }
    }
}
