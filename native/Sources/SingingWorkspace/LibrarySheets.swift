import SwiftUI
import MaterialLibrary

enum LibrarySheet: Identifiable {
    case locations, edit(Edition, Work), work(Edition), link(FileAsset), choose([FileAsset]), exclude(FileAsset)
    var id: String {
        switch self {
        case .locations: "登録した場所"
        case .edit: "教材情報を編集"
        case .work: "同じ曲の教材版にまとめる"
        case .link: "関連付ける教材版を選択"
        case .choose: "開くファイルを選択"
        case .exclude: "ライブラリから登録解除"
        }
    }
}

struct LibrarySheetView: View {
    @ObservedObject var model: LibraryController
    let sheet: LibrarySheet
    let open: (FileAsset) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var version = ""
    @State private var language = ""
    @State private var aliases = ""
    @State private var query = ""
    @State private var options: [LibraryRow] = []
    @State private var remove: LibrarySource?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sheet.id).font(.title2.bold())
            switch sheet {
            case .locations: locations
            case .edit(let edition, let work): editor(edition, work)
            case .work(let edition): targets(edition: edition, file: nil)
            case .link(let file): targets(edition: nil, file: file)
            case .choose(let files):
                List(files) { file in
                    HStack {
                        LibraryFileLabel(file: file, ledger: model.ledger)
                        Button("開く") { dismiss(); open(file) }
                    }.padding(.vertical, 6)
                }.frame(height: 280)
            case .exclude(let file):
                Text("「\(file.name)」を登録解除します。更新しても再登録されません。元のファイルは残ります。")
                Button("ライブラリから登録解除") { model.change(.exclude(file.id)); dismiss() }
            }
            HStack {
                Text("変更はライブラリ内だけに反映されます。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 550)
    }

    private var locations: some View {
        VStack(alignment: .leading) {
            Text("ローカルと接続中の外付けドライブに対応しています。ネットワーク上や未取得の教材は対象外です。")
            List(model.ledger.sources.values.sorted { $0.url.path < $1.url.path }) { source in
                VStack(alignment: .leading, spacing: 6) {
                    Text(source.url.path).textSelection(.enabled)
                    Text(source.status.rawValue).foregroundStyle(.secondary)
                    HStack {
                        Button("場所を指定…") { model.choose(folder: source.folder, source: source) }
                        Button("登録した場所を解除…") { remove = source }
                    }
                }.padding(.vertical, 5)
            }.frame(height: 260)
            HStack {
                Button("教材のある場所を追加") { model.choose(folder: true) }
                Button("ファイルを追加") { model.choose(folder: false) }
                Button("再確認") { model.refresh() }
            }
        }.alert("登録した場所を解除しますか？", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
                presenting: remove) { source in
            Button("解除する") { model.change(.removeSource(source.id)) }
            Button("キャンセル", role: .cancel) {}
        } message: { source in
            Text("「\(source.url.lastPathComponent)」だけに登録された教材と整理情報が一覧から外れます。元のファイルは残ります。")
        }
    }

    private func editor(_ edition: Edition, _ work: Work) -> some View {
        Form {
            Text("曲名と別名は同じ曲の全版に反映されます。空欄ならファイル名や文書の言語を表示します。")
            TextField("表示する曲名", text: $title)
            TextField("版名", text: $version)
            TextField("別名（1行に1つ）", text: $aliases, axis: .vertical).lineLimit(3...6)
            TextField("言語", text: $language)
            Button("保存") {
                model.change(.edit(edition.id, title: title, version: version,
                                   aliases: aliases.split(whereSeparator: \.isNewline).map(String.init), language: language))
                dismiss()
            }.buttonStyle(.borderedProminent)
        }.onAppear {
            title = work.title; version = edition.version; aliases = work.aliases.joined(separator: "\n")
            language = edition.language
        }
    }

    private func targets(edition: Edition?, file: FileAsset?) -> some View {
        VStack(alignment: .leading) {
            if let edition {
                Text("曲名・別名を選択先と共有します。版名やファイルはそれぞれに残ります。")
                Button("独立した曲に分ける") { model.change(.moveEdition(edition.id, toWork: nil)); dismiss() }
            } else if let file {
                Text("「\(file.name)」を移します。元の版に他のファイルがない場合、その版の整理情報は残りません。")
            }
            TextField("すべての教材から検索", text: $query)
            List(options) { option in
                if let target = model.ledger.editions[option.id], target.workID != edition?.workID, option.id != file?.editionID {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(option.title).bold()
                            Text("\(option.version) ・ \(option.formats)")
                            if let id = option.assetIDs.first, let asset = model.ledger.assets[id] {
                                Text(asset.url.path).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("選択") {
                            if let file { model.change(.moveFile(file.id, toEdition: target.id)) }
                            if let edition { model.change(.moveEdition(edition.id, toWork: target.workID)) }
                            dismiss()
                        }
                    }
                }
            }.frame(height: 270)
        }.task(id: query) {
            guard let index = model.snapshot?.index else { return }
            let text = query
            let worker = Task.detached { try index.search(text) }
            let matches = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { options = matches ?? [] }
        }
    }
}
