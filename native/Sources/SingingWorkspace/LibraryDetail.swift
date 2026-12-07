import SwiftUI
import MaterialLibrary

struct LibraryDetail: View {
    @ObservedObject var model: LibraryController
    let row: LibraryRow
    let edition: Edition
    let files: [FileAsset]
    let candidates: [FileAsset]
    @Binding var fileID: UUID?
    @Binding var sheet: LibrarySheet?
    let primary: () -> Void
    let preview: (FileAsset) -> Void
    @Environment(\.openDocument) private var openDocument

    private var primaryTitle: String {
        guard !edition.needsChoice, candidates.count == 1, let first = candidates.first else { return "開くファイルを選択…" }
        return first.kind.rawValue + "を開く"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top) {
                    Text(row.title).font(.title2.bold()).textSelection(.enabled)
                    Spacer()
                    Button(edition.favorite ? "お気に入りから外す" : "お気に入りに追加",
                           systemImage: edition.favorite ? "star.fill" : "star") { model.change(.favorite(row.id)) }
                        .labelStyle(.iconOnly)
                }
                Text("\(row.version.isEmpty ? "未整理" : row.version) ・ \(row.language)").foregroundStyle(.secondary)
                Button(primaryTitle, action: primary).buttonStyle(.borderedProminent).controlSize(.large)
                if let group = model.selectedGroup, group.rows.count > 1 {
                    Text("お気に入りと分類は、選択中の形式に適用されます。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !files.contains(where: { $0.kind == .project }) {
                    let hasNamesake = model.selectedGroup?.rows.contains { item in
                        item.assetIDs.contains { model.ledger.assets[$0]?.kind == .project }
                    } == true
                    Text(hasNamesake ? "同名の編集用文書との内容一致は未確認" : "編集用文書：未登録")
                        .foregroundStyle(.secondary)
                } else if files.contains(where: { $0.kind != .project }) {
                    Text("編集用文書との内容一致は未確認").foregroundStyle(.secondary)
                }
                if let work = model.ledger.works[edition.workID] {
                    if !work.aliases.isEmpty { Text("別名：\(work.aliases.joined(separator: "、"))") }
                    HStack {
                        Button("情報を編集") { sheet = .edit(edition, work) }
                        Button("曲の所属を変更") { sheet = .work(edition) }
                        Menu("分類") {
                            if model.ledger.collections.isEmpty { Text("左側でコレクションを作成してください") }
                            ForEach(model.ledger.collections.keys.sorted { name($0) < name($1) }, id: \.self) { id in
                                Toggle(name(id), isOn: Binding(get: { edition.collections.contains(id) },
                                                              set: { model.change(.membership(row.id, id, $0)) }))
                            }
                        }.fixedSize()
                    }
                    ForEach(edition.collections.sorted { name($0) < name($1) }, id: \.self) { id in
                        HStack {
                            Label(name(id), systemImage: "rectangle.stack")
                            Spacer()
                            Button("コレクションから外す") { model.change(.membership(row.id, id, false)) }
                                .buttonStyle(.link)
                        }
                    }
                }
                Divider()
                HStack {
                    Text("関連ファイル ・ \(files.count)件").font(.headline)
                    Spacer()
                    Button("再確認") { model.refresh() }
                }
                if files.count > 1 { Button("別のファイルを選択…") { sheet = .choose(files) } }
                ForEach(files) { file in fileCard(file) }
                Text("ここでの整理や登録解除で、元のファイル名や内容は変わりません。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func name(_ id: UUID) -> String { model.ledger.collections[id] ?? "" }

    private func fileCard(_ file: FileAsset) -> some View {
        let preferred = edition.preferred == file.id
        let selected = fileID == file.id || (fileID == nil && candidates.count == 1 && candidates.first?.id == file.id)
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                fileID = file.id
            } label: {
                HStack(alignment: .top) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    LibraryFileLabel(file: file, ledger: model.ledger)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("プレビュー対象に選択、" + file.name)
                .accessibilityValue(file.locations.values.sorted().joined(separator: "、") + "、" + file.status.rawValue)
            if preferred { Label("この教材版で優先して開く", systemImage: "pin.fill").font(.caption.bold()) }
            if let title = model.snapshot?.cache.metadata[file.id]?.title, !title.isEmpty {
                Text("文書の曲名：\(title)").font(.callout)
            }
            if file.status != .available {
                if preferred && file.status == .missing {
                    Text("優先して開く\(file.kind.rawValue)が見つかりません。").bold()
                } else { Text(file.status.rawValue).bold() }
                Text("最終確認場所：\(file.url.path)").textSelection(.enabled).font(.caption)
                if file.status != .pending {
                    Button("場所を指定…") { model.choose(folder: false, reconnect: file) }
                }
            }
            HStack {
                Button("開く") { model.open(file, using: openDocument) }
                Button("プレビュー") { preview(file) }
                Button("Finderで表示") {
                    model.checked(file) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
                }
                Spacer()
                Menu {
                    Button(preferred ? "優先を解除" : "この教材版で優先して開く") {
                        model.change(.prefer(row.id, preferred ? nil : file.id))
                    }
                    Button("別の教材版に関連付け…") { sheet = .link(file) }
                    if files.count > 1 || file.manual {
                        Button("関連付けを解除して未整理の版に分離") { model.change(.moveFile(file.id, toEdition: nil)) }
                    }
                    Divider()
                    Button("場所を指定…") { model.choose(folder: false, reconnect: file) }
                    Button("ライブラリから登録解除…") { sheet = .exclude(file) }
                } label: { Label("ファイルの整理", systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            }.controlSize(.small)
            if file.kind == .pdf {
                Button("PDFを開いて印刷…") { model.open(file, using: openDocument) }.buttonStyle(.link)
                Text("開いたアプリで「ファイル」→「プリント」を選びます。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.accentColor : Color.clear))
    }
}

struct LibraryFileLabel: View {
    let file: FileAsset
    let ledger: LibraryLedger
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.name).font(.headline)
            ForEach(file.locations.keys.sorted(), id: \.self) { id in
                if let source = ledger.sources[id] {
                    Text((source.folder ? source.url.lastPathComponent + " / " : "") + (file.locations[id] ?? file.name))
                        .font(.callout).foregroundStyle(.secondary).help(file.url.path)
                }
            }
            Text("\(file.url.pathExtension.uppercased()) ・ 更新：\(file.modified?.formatted(date: .abbreviated, time: .shortened) ?? "不明")")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
