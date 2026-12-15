import Foundation
import SongCore
import SongPrint

@main
@MainActor
struct SongPrintTool {
    static func main() {
        do {
            try export()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func export() throws {
        let arguments = CommandLine.arguments
        let options = Array(arguments.dropFirst(3))
        let cardOptions = ["--kana-cards=", "--kana-title=", "--kana-through-section=", "--kana-content="]
        let valuedOptions = ["--order=", "--design=", "--accent=", "--vowel=", "--english-reading="] + cardOptions
        guard arguments.count >= 3,
              options.allSatisfy({ $0 == "--stage-german" || $0 == "--meaning-below" ||
                  valuedOptions.contains(where: $0.hasPrefix) }),
              valuedOptions.allSatisfy({ prefix in
                  options.filter { $0.hasPrefix(prefix) }.count <= 1
              }) else {
            throw PrintError.creationFailed
        }
        var song: SongDocument
        if arguments[1].hasSuffix(".songproj") {
            let source = URL(fileURLWithPath: arguments[1], isDirectory: true)
                .appendingPathComponent("document.json")
            song = try SongDocument.decode(Data(contentsOf: source))
        } else if let sample = SampleCatalog.entries.first(where: { $0.id == arguments[1] }) {
            song = sample.make()
        } else {
            throw PrintError.creationFailed
        }
        let output = URL(fileURLWithPath: arguments[2])
        if options.contains("--stage-german") {
            guard NinthPronunciation.isAvailable(in: song) else { throw PrintError.creationFailed }
            NinthPronunciation.apply(.stage, to: &song)
        }
        if let value = options.first(where: { $0.hasPrefix("--english-reading=") }) {
            guard let mode = EnglishReadingMode(rawValue: String(value.dropFirst("--english-reading=".count))),
                  song.hasEnglishLyrics else { throw PrintError.creationFailed }
            song.metadata.englishReadingMode = mode
        }
        let cardOption = options.first { $0.hasPrefix("--kana-cards=") }
        let cardTitle = options.first { $0.hasPrefix("--kana-title=") }.map { String($0.dropFirst("--kana-title=".count)) }
        let sectionOption = options.first { $0.hasPrefix("--kana-through-section=") }
        let contentOption = options.first { $0.hasPrefix("--kana-content=") }
        if let cardOption {
            guard let format = KanaCardFormat(rawValue: String(cardOption.dropFirst("--kana-cards=".count))),
                  output.pathExtension.lowercased() == "pdf",
                  options.allSatisfy({ $0 == "--stage-german" || $0.hasPrefix("--english-reading=") ||
                      cardOptions.contains(where: $0.hasPrefix) }) else {
                throw KanaCardUsageError()
            }
            let content: KanaCardContent
            switch contentOption {
            case nil, "--kana-content=kana": content = .kanaOnly
            case "--kana-content=bilingual": content = .bilingual
            default: throw KanaCardUsageError()
            }
            var throughSection: Int?
            if let sectionOption {
                guard let section = Int(sectionOption.dropFirst("--kana-through-section=".count)) else {
                    throw KanaCardUsageError()
                }
                throughSection = section
            }
            let cards = try KanaCardSheet(song: song, title: format == .handout ? cardTitle : "",
                                         throughSection: throughSection)
            try KanaCardPDF.render(cards, format: format, content: content).write(to: output, options: .atomic)
            print(output.path)
            return
        }
        guard cardTitle == nil, sectionOption == nil, contentOption == nil else { throw KanaCardUsageError() }
        let order: ReadingOrder
        if let option = options.first(where: { $0.hasPrefix("--order=") }) {
            let names = option.dropFirst("--order=".count).split(separator: ",")
            guard let parsed = ReadingOrder(names.compactMap { ReadingElement(rawValue: String($0)) }) else {
                throw PrintError.creationFailed
            }
            order = parsed
        } else { order = options.contains("--meaning-below") ? .meaningBelow : .baseline }
        var appearance = PrintAppearance()
        if let value = options.first(where: { $0.hasPrefix("--design=") }) {
            guard let design = PrintDesign(rawValue: String(value.dropFirst("--design=".count))) else {
                throw PrintError.creationFailed
            }
            appearance.design = design
        }
        if let value = options.first(where: { $0.hasPrefix("--accent=") }) {
            guard let color = PrintRGBColor(hex: String(value.dropFirst("--accent=".count))) else {
                throw PrintError.creationFailed
            }
            appearance.accent = color
        }
        if let value = options.first(where: { $0.hasPrefix("--vowel=") }) {
            guard let color = PrintRGBColor(hex: String(value.dropFirst("--vowel=".count))) else {
                throw PrintError.creationFailed
            }
            appearance.vowelNucleus = color
        }
        let sheet = PrintSheet(song: song, order: order, appearance: appearance)
        let data: Data
        switch output.pathExtension.lowercased() {
        case "pdf": data = try PDFSheet.render(sheet)
        case "docx": data = try WordSheet.render(sheet)
        default: throw PrintError.creationFailed
        }
        try data.write(to: output, options: .atomic)
        print(output.path)
    }
}

private struct KanaCardUsageError: LocalizedError {
    var errorDescription: String? {
        "カタカナカードはPDFの出力先と --kana-cards=handout または --kana-cards=display を指定してください。表示内容は --kana-content=kana または --kana-content=bilingual、配布用の題名は --kana-title=カタカナ、最後の節は --kana-through-section=2 のように指定できます。"
    }
}
