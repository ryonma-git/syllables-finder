import AppKit
import SongCore
import SwiftUI
import UniformTypeIdentifiers

/// Both Mac apps export cards from the current document's readings.
public struct KanaCardExportSheet: View {
    private let song: SongDocument
    @Environment(\.dismiss) private var dismiss
    @AppStorage("kanaCardPrintFormat") private var format = KanaCardFormat.handout
    @State private var content = KanaCardContent.kanaOnly
    @State private var throughSection: Int?
    @State private var title = ""
    @State private var errorMessage: String?

    public init(song: SongDocument) {
        self.song = song
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("低学年向けカタカナカード").font(.title2.bold())
            Picker("用紙", selection: $format) {
                Text("配布用（A4縦）").tag(KanaCardFormat.handout)
                Text("掲示用（A4横・2枚）").tag(KanaCardFormat.display)
            }.pickerStyle(.radioGroup)
            VStack(alignment: .leading, spacing: 6) {
                Text("表示内容")
                Picker("表示内容", selection: $content) {
                    Text("カタカナのみ").tag(KanaCardContent.kanaOnly)
                    Text("英文＋カタカナ").tag(KanaCardContent.bilingual)
                }.labelsHidden().pickerStyle(.segmented)
                if content == .bilingual {
                    Text("英文の下に、カタカナの読みを載せます。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if song.sections.count > 1 {
                Picker("歌う範囲", selection: $throughSection) {
                    Text("全曲").tag(nil as Int?)
                    ForEach(song.sections.indices, id: \.self) { index in
                        let number = index + 1
                        let name = song.sections[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = name.isEmpty || name == "第\(number)節" ? "第\(number)節" : "「\(number). \(name)」"
                        Text("先頭から\(label)まで").tag(Optional(number))
                    }
                }.pickerStyle(.menu)
            }
            if format == .handout {
                VStack(alignment: .leading, spacing: 6) {
                    Text("配布用に載せる曲名（任意）")
                    TextField("カタカナで入力", text: $title)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("配布用に載せる曲名")
                    Text("空欄では、元の曲名がかなだけのときに載せます。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if content == .kanaOnly {
                Text("掲示用には歌詞のカタカナだけを載せます。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("PDFを書き出す…", action: exportPDF)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 410)
        .alert("カードを書き出せませんでした", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("閉じる", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var filename: String {
        let songTitle = song.metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
        let purpose = format == .handout ? "配布用" : "掲示用"
        let cardName = content == .kanaOnly ? "カタカナカード" : "英文＋カタカナカード"
        return (songTitle.isEmpty ? "" : songTitle + "_") + cardName + "_" + purpose + ".pdf"
    }

    private func exportPDF() {
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let handoutTitle = label.isEmpty ? nil : label
            let cards = try KanaCardSheet(song: song, title: format == .handout ? handoutTitle : "",
                                          throughSection: throughSection)
            let data = try KanaCardPDF.render(cards, format: format, content: content)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.allowsOtherFileTypes = false
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.nameFieldStringValue = filename
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
