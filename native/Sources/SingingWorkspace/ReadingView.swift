import SwiftUI
import SongCore
import SongPrint

struct ReadingView: View {
    let song: SongDocument
    @ObservedObject var session: WorkspaceSession
    @ObservedObject var preferences: DisplayPreferences
    let usesOpenAI: Bool
    let completePronunciation: () -> Void
    let completeMeanings: () -> Void
    let checkPronunciation: () -> Void
    let importConnectedReading: () -> Void
    let pronunciationRunning: Bool
    let mutate: SongMutation
    @Environment(\.openSettings) private var openSettings
    @State private var pronunciationReport: EnglishPronunciation.Report?
    @State private var pronunciationPendingRevision: UInt64?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if song.hasEnglishLyrics {
                englishReadingControls.padding(.horizontal, 22).padding(.top, 12)
            }
            lyrics
        }
    }

    private var englishReadingControls: some View {
        HStack(spacing: 12) {
            Picker("英語の読み方", selection: Binding(
                get: { song.metadata.selectedEnglishReading },
                set: { mode in mutate("英語の読み方を切り替え") { $0.metadata.englishReadingMode = mode } }
            )) {
                ForEach(EnglishReadingMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("つながり読みが未入力の音節には、単語読みを表示します。")
            Button("つながり読みを取り込む…", action: importConnectedReading)
                .disabled(pronunciationRunning)
                .help("同じ歌詞と音節区切りの曲ファイルから取り込みます。音節ごとの編集は「単語の詳細」でできます。")
        }
    }

    private var lyrics: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13 * session.textScale) {
                    HStack(spacing: 12) {
                        Text("歌詞を読む").font(.system(size: 16 * session.textScale, weight: .semibold))
                        Text(Syllabifier.displayName(for: song.metadata.sourceLanguage))
                            .font(.system(size: 11 * session.textScale, weight: .semibold))
                            .foregroundStyle(.teal)
                        Text(preferences.readingOrder.legend(for: song))
                            .font(.system(size: 11 * session.textScale)).foregroundStyle(.secondary)
                    }.padding(.bottom, 2)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { displayOptions }
                        VStack(alignment: .leading, spacing: 8) { displayOptions }
                    }
                    if let report = pronunciationReport, pronunciationPendingRevision == nil {
                        Text("英語の発音：\(report.changedWords)語を更新・手修正を\(report.protectedWords)語で保持・要確認\(report.reviewWords)語")
                            .font(.caption).foregroundStyle(.secondary)
                        if !report.reviewSurfaces.isEmpty {
                            Text("確認する語：" + report.reviewSurfaces.prefix(12).joined(separator: "、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if NinthPronunciation.isAvailable(in: song) {
                        Text("劇ドイツ語：語尾の r も発音（Brüder＝ブリューデル）。手修正した発音は保持します。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if song.phrases.contains(where: {
                        ["ja", "ko", "zh"].contains(String(($0.language ?? song.metadata.sourceLanguage).prefix(2)))
                    }) {
                        Text("かな・漢字・ハングルの色付き文字は、音節字全体の目印です。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if song.words.isEmpty && song.music.events.contains(where: { $0.note != nil }) {
                        ContentUnavailableView {
                            Label("歌詞は未登録です", systemImage: "text.badge.plus")
                        } description: {
                            Text("旋律は「歌う」で表示できます。歌詞は「歌詞を追加」から入力できます。")
                        } actions: {
                            Button("楽譜を表示") { session.mode = .singing }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    ForEach(song.sections) { section in
                        VStack(alignment: .leading, spacing: 8 * session.textScale) {
                            Text(section.title)
                                .font(.system(size: 12 * session.textScale, weight: .semibold))
                                .foregroundStyle(.teal)
                            ForEach(section.phraseIDs.compactMap { song.phrase($0) }) { phrase in
                                phraseLine(phrase).id(phrase.id)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 24)
            }
            .onChange(of: session.phraseID) { _, id in
                if let id { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: song.id) { _, _ in
                pronunciationReport = nil; pronunciationPendingRevision = nil
                if let first = song.phrases.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            .onChange(of: song.revision) { _, revision in
                // Once the repair commits, retain its report until another edit or undo.
                if pronunciationPendingRevision != revision { pronunciationReport = nil }
                pronunciationPendingRevision = nil
            }
            .onAppear {
                if let first = song.phrases.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    @ViewBuilder
    private var displayOptions: some View {
        Button("表示順の詳細設定…", systemImage: "line.3.horizontal") { openSettings() }
        if song.hasEnglishLyrics {
            Picker("英語の発音", selection: Binding(
                get: { song.metadata.englishPronunciationStyle },
                set: { style in
                    mutate("英語の発音基準を変更") {
                        pronunciationReport = EnglishPronunciationStyle.apply(style, to: &$0)
                        pronunciationPendingRevision = $0.revision &+ 1
                    }
                }
            )) {
                ForEach(EnglishPronunciationStyle.allCases, id: \.self) { Text($0.label).tag($0) }
            }.frame(width: 190).disabled(pronunciationRunning)
                .help("曲全体の英語の発音基準。手修正は保持します。辞書にない語は未設定になり、AIで補完できます。カタカナは近似です。")
            Button("英語の発音を整える", systemImage: "character.book.closed") {
                mutate("英語の発音を整える") {
                    EnglishPronunciation.repairAutomaticSegmentation(in: &$0)
                    let report = EnglishPronunciation.apply(to: &$0)
                    pronunciationReport = report
                    pronunciationPendingRevision = report.changedWords > 0 ? $0.revision &+ 1 : nil
                }
            }
            .help("選んだ発音基準の辞書とカタカナ表記を適用します。手修正と音符の対応は保持し、取り消しもできます。")
        }
        Button("発音をチェック…", systemImage: "checkmark.magnifyingglass", action: checkPronunciation)
            .disabled(pronunciationRunning)
            .help("辞書との相違とIPA・カタカナの整合性を確認します。生成とは別のAIでも検証できます。読みは変更しません。")
        Button(usesOpenAI ? "OpenAIで音節・発音を解析" : "未設定の発音を補完", systemImage: "sparkles", action: completePronunciation)
            .disabled(pronunciationRunning)
            .help(usesOpenAI
                  ? "対象の行をOpenAIに送り、文脈に合う音節区切り・IPA・カタカナ読みを求めます。手修正と音符への対応は保持します。"
                  : "辞書を適用し、AI接続の設定に従って未設定のIPA・カタカナを補完します。手修正は保持します。")
        Button("未設定の意味・訳を補完", systemImage: "text.book.closed", action: completeMeanings)
            .disabled(pronunciationRunning)
            .help("全行の未設定の単語の意味と日本語訳を補完します。既存の意味・訳と手修正は保持します。")
        if NinthPronunciation.isAvailable(in: song) {
            Picker("第九の発音", selection: Binding(
                get: { song.metadata.ninthPronunciation ?? .standard },
                set: { style in mutate("第九の発音を切り替え") { NinthPronunciation.apply(style, to: &$0) } }
            )) {
                ForEach(NinthPronunciation.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented).frame(width: 270)
        }
    }

    private func phraseLine(_ phrase: Phrase) -> some View {
        VStack(alignment: .leading, spacing: 3 * session.textScale) {
            Text(phrase.originalText)
                .font(.system(size: 20 * session.textScale, weight: .semibold, design: .serif))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !preferences.readingOrder.beforeTranslation.isEmpty {
                wordBlock(phrase, elements: preferences.readingOrder.beforeTranslation)
            }
            translation(for: phrase)
            if !preferences.readingOrder.afterTranslation.isEmpty {
                wordBlock(phrase, elements: preferences.readingOrder.afterTranslation)
            }
        }
        .padding(.vertical, 5 * session.textScale)
        .padding(.horizontal, 8 * session.textScale)
        .background(session.phraseID == phrase.id ? Color.teal.opacity(0.045) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
    }

    private func wordBlock(_ phrase: Phrase, elements: [ReadingElement]) -> some View {
        VStack(alignment: .leading, spacing: 3 * session.textScale) {
            LyricsFlowLayout(horizontalSpacing: 8 * session.textScale, verticalSpacing: 5 * session.textScale) {
                ForEach(song.words(in: phrase)) { word in
                    let pronunciation = song.selectedPronunciation(for: word)
                    Button {
                        session.phraseID = phrase.id
                        session.wordID = word.id; session.syllableID = nil; session.showInspector = true
                    } label: {
                        InterlinearWord(word: word, syllables: song.syllables(in: word),
                                        language: song.language(of: phrase), pronunciation: pronunciation,
                                        selected: session.wordID == word.id, scale: session.textScale,
                                        elements: elements)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(word.surface)、意味 \(word.contextualMeaning.value)、カタカナ \(pronunciation.reading)、\(pronunciation.pinyin == nil ? "IPA" : "ピンイン") \(pronunciation.pinyin ?? pronunciation.ipa)、詳細を編集")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func translation(for phrase: Phrase) -> some View {
        TextField("文の意味を追加", text: Binding(
            get: { song.phrase(phrase.id)?.translation.value ?? "" },
            set: { value in mutate("全文訳を編集") { doc in
                if let index = doc.phrases.firstIndex(where: { $0.id == phrase.id }) {
                    doc.phrases[index].translation.edit(value)
                }
            } }
        ))
        .textFieldStyle(.plain)
        .font(.system(size: 12 * session.textScale))
        .foregroundStyle(.secondary)
    }
}

private struct InterlinearWord: View {
    let word: Word
    let syllables: [Syllable]
    let language: String
    let pronunciation: PronunciationDisplay
    let selected: Bool
    let scale: Double
    let elements: [ReadingElement]
    private var printWord: PrintWord {
        PrintWord(original: word.surface, meaning: word.contextualMeaning.value,
                  syllables: syllables.map { PrintSyllable(text: $0.text.value, language: language) },
                  ipa: pronunciation.ipa.isEmpty ? "" : "/" + pronunciation.ipa + "/",
                  reading: pronunciation.reading, pinyin: pronunciation.pinyin)
    }
    private var columnWidth: CGFloat {
        let item = printWord
        let lyricWidth = CGFloat(item.segmented.count) * 11.5
        // Short pinyin can sit below much wider full-width kana. Size those rows
        // independently so the pronunciation of each Chinese word stays aligned.
        if item.pinyin != nil {
            let kanaWidth = CGFloat(item.reading.isEmpty ? "カタカナ未設定".count : item.reading.count) * 11
            let meaningWidth = CGFloat(item.meaning.isEmpty ? "意味未設定".count : item.meaning.count) * 10
            let soundWidth = CGFloat(item.pronunciationText.count) * (item.pinyin == "" ? 10 : 7.5)
            let width = max(lyricWidth, kanaWidth, meaningWidth, soundWidth)
            return min(190, max(50, width + 8)) * scale
        }
        let annotationWidth = CGFloat(max(item.meaning.count, item.ipa.count, item.reading.count)) * 7.5 * scale
        return max(50 * scale, min(190 * scale, max(lyricWidth * scale, annotationWidth) + 8))
    }
    private var coloredLyric: Text {
        printWord.displayFragments.reduce(Text("")) { result, fragment in
            result + Text(fragment.text).foregroundColor(fragment.isColored ? .teal : .primary)
        }
    }
    var body: some View {
        let item = printWord
        VStack(alignment: .leading, spacing: 1 * scale) {
            ForEach(elements, id: \.self) { element in
                switch element {
                case .original:
                    coloredLyric.font(.system(size: 18 * scale, weight: .semibold, design: .serif))
                        .lineLimit(1).minimumScaleFactor(0.85)
                case .reading: reading
                case .ipa:
                    Text(item.pronunciationText)
                        .font(.system(size: 10 * scale)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .meaning: meaning
                case .translation: EmptyView()
                }
            }
            if let notice = pronunciation.notice {
                Text(notice).font(.system(size: 10 * scale)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = pronunciation.reviewNotice {
                Text(notice).font(.system(size: 10 * scale)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(selected ? Color.teal : .clear).frame(height: 2 * scale)
        }
        .frame(width: columnWidth, alignment: .leading)
        .contentShape(Rectangle())
    }
    private var meaning: some View {
        Text(printWord.meaning.isEmpty ? "意味未設定" : printWord.meaning)
            .font(.system(size: 10 * scale)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var reading: some View {
        Text(printWord.reading.isEmpty ? "カタカナ未設定" : printWord.reading)
            .font(.system(size: 11 * scale, weight: .medium)).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LyricsFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 700
        let rows = arrange(subviews, maxWidth: width)
        return CGSize(width: width, height: rows.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, maxWidth: bounds.width)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.origin.x, y: bounds.minY + frame.origin.y),
                       proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> [CGRect] {
        var result: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0; y += rowHeight + verticalSpacing; rowHeight = 0
            }
            result.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return result
    }
}

typealias SongMutation = (String, (inout SongDocument) throws -> Void) -> Void

struct WordInspector: View {
    let song: SongDocument
    let wordID: UUID?
    let mutate: SongMutation
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("ことばの詳細").font(.headline)
                if let wordID, let word = song.word(wordID) {
                    Text(word.surface).font(.title2.bold())
                    let pronunciation = song.selectedPronunciation(for: word)
                    if pronunciation.pinyin == nil, let whole = pronunciation.whole {
                        Text("単語全体：/" + whole.ipa + "/　" + whole.reading).textSelection(.enabled)
                        if let notice = pronunciation.notice { Text(notice).foregroundStyle(.orange) }
                        if let review = whole.verification {
                            Text("AI検証（" + review.reviewer + "）：" + review.explanation).font(.caption).textSelection(.enabled)
                        }
                    }
                    SyllableSplitEditor(song: song, word: word, mutate: mutate).id(word.id)
                    field("文脈での意味", word: word, keyPath: \.contextualMeaning)
                    field("辞書の意味", word: word, keyPath: \.dictionaryMeaning)
                    field("原形", word: word, keyPath: \.lemma)
                    field("品詞", word: word, keyPath: \.partOfSpeech)
                    field("補足", word: word, keyPath: \.notes)
                    Divider()
                    ForEach(song.syllables(in: word)) { syllable in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(syllable.text.value).font(.headline).foregroundStyle(.teal)
                            syllableField("音節", syllable: syllable, keyPath: \.text)
                            if song.usesConnectedEnglishReading(for: word) {
                                optionalSyllableField("つながり読みのIPA", syllable: syllable, keyPath: \.connectedIPA,
                                                      placeholder: syllable.ipa.value)
                                optionalSyllableField("つながり読みのカタカナ", syllable: syllable, keyPath: \.connectedReading,
                                                      placeholder: syllable.reading.value)
                            } else {
                                if pronunciation.pinyin != nil {
                                    optionalSyllableField("ピンイン（声調付き）", syllable: syllable, keyPath: \.pinyin,
                                                          placeholder: "例：shēng")
                                } else {
                                    syllableField("IPA", syllable: syllable, keyPath: \.ipa)
                                }
                                syllableField("カタカナ読み", syllable: syllable, keyPath: \.reading)
                            }
                            syllableField("強勢", syllable: syllable, keyPath: \.stress)
                            DisclosureGroup("音素・モーラ") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(song.phonemes.filter { $0.parentSyllableID == syllable.id }.map(\.ipa.value).joined(separator: " · "))
                                    ForEach(song.moras.filter { $0.parentSyllableID == syllable.id }) { mora in
                                        Text("\(mora.text.value)  /\(mora.ipa.value)/")
                                    }
                                }.font(.callout).padding(.top, 8)
                            }.font(.caption)
                        }
                    }
                    Label("手修正した値は再解析でも保持します", systemImage: "lock").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                } else { Text("単語を選ぶと、意味や発音を編集できます。").font(.callout).foregroundStyle(.secondary) }
            }.padding(22)
        }.background(Color(nsColor: .controlBackgroundColor))
    }
    private func field(_ title: String, word: Word, keyPath: WritableKeyPath<Word, TextFieldValue>) -> some View {
        LabeledEditor(title: title, manual: word[keyPath: keyPath].userEdited, text: Binding(
            get: { song.word(word.id)?[keyPath: keyPath].value ?? "" },
            set: { value in mutate(title + "を編集") { doc in
                if let i = doc.words.firstIndex(where: { $0.id == word.id }) { doc.words[i][keyPath: keyPath].edit(value) }
            }}))
    }
    private func syllableField(_ title: String, syllable: Syllable, keyPath: WritableKeyPath<Syllable, TextFieldValue>) -> some View {
        LabeledEditor(title: title, manual: syllable[keyPath: keyPath].userEdited, text: Binding(
            get: { song.syllable(syllable.id)?[keyPath: keyPath].value ?? "" },
            set: { value in mutate(title + "を編集") { doc in
                if let i = doc.syllables.firstIndex(where: { $0.id == syllable.id }) { doc.syllables[i][keyPath: keyPath].edit(value) }
            }}))
    }

    private func optionalSyllableField(_ title: String, syllable: Syllable,
                                       keyPath: WritableKeyPath<Syllable, TextFieldValue?>, placeholder: String) -> some View {
        LabeledEditor(title: title, manual: syllable[keyPath: keyPath]?.userEdited == true, placeholder: placeholder, text: Binding(
            get: { song.syllable(syllable.id)?[keyPath: keyPath]?.value ?? "" },
            set: { value in mutate(title + "を編集") { doc in
                guard let index = doc.syllables.firstIndex(where: { $0.id == syllable.id }) else { return }
                let previous = doc.syllables[index][keyPath: keyPath]
                guard value != previous?.value else { return }
                doc.syllables[index][keyPath: keyPath] = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil : .init(value, source: .init(.manual), userEdited: true)
            }}))
    }
}

/// Edits a word's syllable boundaries as text ("Freu-de"), or re-runs the language rules.
struct SyllableSplitEditor: View {
    let song: SongDocument
    let word: Word
    let mutate: SongMutation
    @State private var text = ""

    private var current: String { song.syllables(in: word).map(\.text.value).joined(separator: "-") }
    private var language: String { song.phrase(word.parentPhraseID).map { song.language(of: $0) } ?? song.metadata.sourceLanguage }
    private var fromRules: Bool { song.syllables(in: word).contains { $0.text.source.kind == .rule } && !word.structureUserEdited }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("音節の区切り")
                Spacer()
                Text(word.syllableIDs.isEmpty ? "未分割" : fromRules ? "規則による候補" : word.structureUserEdited ? "手動" : "サンプル")
                    .foregroundStyle(word.structureUserEdited ? Color.teal : Color.secondary)
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("例: Freu-de", text: $text).textFieldStyle(.roundedBorder)
                    .onSubmit(apply).accessibilityLabel("音節の区切り（ハイフンで区切る）")
                Button("適用", action: apply).disabled(normalized(text) == current)
            }
            HStack {
                Text("ハイフン（-）で区切ります。数が変わると、その語の音符への対応は外れます。")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if Syllabifier.supports(language) && (!word.structureUserEdited || word.syllableIDs.isEmpty) {
                    Button("規則で分け直す") {
                        mutate("音節を分け直す") { try $0.resyllabify(wordID: word.id, language: language) }
                    }.font(.caption)
                }
            }
        }
        .onAppear { text = current }
        .onChange(of: current) { _, value in text = value }
    }

    private func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "・", with: "-").replacingOccurrences(of: "·", with: "-")
            .split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "-")
    }

    private func apply() {
        let parts = normalized(text).split(separator: "-").map(String.init)
        guard !parts.isEmpty, normalized(text) != current else { return }
        mutate("音節の区切りを変更") { try $0.setSyllables(wordID: word.id, texts: parts) }
    }
}

struct LabeledEditor: View {
    let title: String
    let manual: Bool
    var placeholder: String? = nil
    @Binding var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                if manual { Text("手動").foregroundStyle(.teal) }
            }.font(.caption).foregroundStyle(.secondary)
            TextField(placeholder ?? title, text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }
    }
}
