import SwiftUI
import QuickLook
import MaterialLibrary

struct MaterialLibraryView: View {
    @ObservedObject private var model = LibraryController.shared
    @Environment(\.openDocument) private var openDocument
    @Environment(\.controlActiveState) private var active
    @FocusState private var focus: Focus?
    @State private var fileID: UUID?
    @State private var preview: URL?
    @State private var sheet: LibrarySheet?
    @State private var newCollection = ""
    @State private var addingCollection = false
    private enum Focus { case search, list }

    private var files: [FileAsset] {
        model.selected?.assetIDs.compactMap { model.ledger.assets[$0] } ?? []
    }
    private var selectedFile: FileAsset? {
        files.first { $0.id == fileID } ?? (candidates.count == 1 ? candidates.first : nil)
    }
    private var candidates: [FileAsset] {
        guard let id = model.selected?.id, let edition = model.ledger.editions[id] else { return [] }
        return model.ledger.candidates(for: edition, among: files)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.error ?? model.snapshot?.warning {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle").textSelection(.enabled)
                    Spacer()
                    Button("再確認") { model.error = nil; model.appear(); model.refresh() }
                    if model.error != nil { Button("閉じる") { model.error = nil } }
                }.padding(10).background(.orange.opacity(0.12))
            }
            if model.snapshot == nil {
                ContentUnavailableView(model.error == nil ? "教材を確認中" : "台帳を開けません", systemImage: "books.vertical")
            } else if model.ledger.sources.isEmpty && !model.preferences.later {
                welcome
            } else {
                HSplitView {
                    sidebar.frame(minWidth: 170, idealWidth: model.preferences.sidebar, maxWidth: 310)
                        .rememberWidth($model.preferences.sidebar)
                    results.frame(minWidth: 295, idealWidth: model.preferences.list, maxWidth: 680)
                        .rememberWidth($model.preferences.list)
                    detail.frame(minWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 920, minHeight: 540)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("検索", systemImage: "magnifyingglass") {
                    model.preferences.later = true
                    Task { @MainActor in focus = .search }
                }.keyboardShortcut("f", modifiers: .command)
                Menu {
                    addButtons
                    Divider()
                    Button("登録した場所を確認") { sheet = .locations }
                    Button("索引を再構築") { model.change(.rebuild) }
                } label: { Label("教材を追加", systemImage: "plus") }
                if model.scanning {
                    ProgressView().controlSize(.small).accessibilityLabel("検索対象を確認中")
                    Button("走査を中止", systemImage: "stop.circle") { model.cancel() }
                } else {
                    Button("更新", systemImage: "arrow.clockwise") { model.refresh() }
                }
            }
        }
        .onAppear { model.appear() }
        .onChange(of: active) { _, value in if value == .key { model.refresh(automatic: true) } }
        .onChange(of: model.preferences.selection) { _, _ in fileID = nil; preview = nil }
        .quickLookPreview($preview)
        .alert("コレクションを作成", isPresented: $addingCollection) {
            TextField("名前", text: $newCollection)
            Button("キャンセル", role: .cancel) {}
            Button("作成") { model.change(.createCollection(newCollection)) }
        }
        .sheet(item: $sheet) { value in
            LibrarySheetView(model: model, sheet: value) { file in
                fileID = file.id
                model.open(file, using: openDocument)
            }
        }
    }

    @ViewBuilder private var addButtons: some View {
        Button("教材のある場所を追加", systemImage: "folder.badge.plus") { model.choose(folder: true) }
        Button("ファイルを追加", systemImage: "doc.badge.plus") { model.choose(folder: false) }
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Image(systemName: "books.vertical").font(.system(size: 52)).foregroundStyle(.teal)
            Text("教材ライブラリ").font(.largeTitle.bold())
            Text("以前作った PDF・Word・編集用文書を、曲名や版名で探せます。\n登録しても元のファイルはコピーも移動もしません。")
                .multilineTextAlignment(.center).lineSpacing(5)
            HStack(spacing: 12) {
                Button("教材のある場所を追加", systemImage: "folder.badge.plus") { model.choose(folder: true) }
                    .buttonStyle(.borderedProminent)
                Button("ファイルを追加", systemImage: "doc.badge.plus") { model.choose(folder: false) }
            }.controlSize(.large)
            Button("あとで") { model.preferences.later = true }.buttonStyle(.link)
            Text("このMacまたは接続中のドライブに取得済みの教材が対象です。")
                .foregroundStyle(.secondary).font(.callout)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding<LibraryScope?>(get: { model.preferences.scope },
                                                   set: { if let value = $0 { model.preferences.scope = value } })) {
                Label("すべて", systemImage: "books.vertical").tag(LibraryScope.all)
                Label("最近", systemImage: "clock").tag(LibraryScope.recent)
                Label("お気に入り", systemImage: "star").tag(LibraryScope.favorites)
                Section("コレクション") {
                    ForEach(model.ledger.collections.keys.sorted(by: { collectionName($0) < collectionName($1) }), id: \.self) { id in
                        Label(collectionName(id), systemImage: "rectangle.stack").tag(LibraryScope.collection(id))
                            .contextMenu {
                                Button("コレクションを解除") { model.change(.removeCollection(id)) }
                            }
                    }
                    Button("新規コレクション", systemImage: "plus") {
                        newCollection = ""; addingCollection = true
                    }.buttonStyle(.plain)
                }
                Section("登録した場所") {
                    ForEach(model.ledger.sources.values.sorted { $0.url.path < $1.url.path }) { source in
                        Label(source.url.lastPathComponent, systemImage: source.status != .available ? "exclamationmark.triangle" :
                                (source.folder ? "folder" : "doc"))
                            .tag(LibraryScope.source(source.id)).help(source.url.path)
                    }
                }
            }.listStyle(.sidebar)
            Divider()
            Button("登録した場所を確認", systemImage: "folder") { sheet = .locations }
                .buttonStyle(.plain).padding(12)
        }.background(.background.secondary)
    }

    private func collectionName(_ id: UUID) -> String { model.ledger.collections[id] ?? "" }

    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("曲名・版名・ファイル名など", text: $model.preferences.query)
                        .textFieldStyle(.plain).focused($focus, equals: .search)
                        .onSubmit { focus = .list }
                    if !model.preferences.query.isEmpty {
                        Button("検索語を消去", systemImage: "xmark.circle.fill") { model.preferences.query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }.padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                Picker("一覧の表示", selection: Binding(
                    get: { model.preferences.groupByTitle ?? true },
                    set: { model.preferences.groupByTitle = $0 }
                )) {
                    Text("同名をまとめる").tag(true)
                    Text("個別に表示").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    Text("\(model.scopeName) ・ \(model.groups.count)件").lineLimit(1)
                    Spacer()
                    Picker("並び順", selection: $model.preferences.sort) {
                        ForEach(LibrarySort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                }.font(.callout)
                if model.preferences.scope != .all {
                    Button("すべての教材で検索") { model.preferences.scope = .all }.buttonStyle(.link)
                }
            }.padding(12)
            Divider()
            if model.groups.isEmpty {
                VStack(spacing: 12) {
                    Text(model.scanning ? "検索対象を確認中" : "該当する教材はありません").font(.headline)
                    Text("範囲：\(model.scopeName)\n検索語：\(model.preferences.query.isEmpty ? "指定なし" : model.preferences.query)")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("条件をクリア") { model.preferences.query = ""; model.preferences.scope = .all }
                    Button("すべての教材で検索") { model.preferences.scope = .all }
                    Button("登録した場所を確認") { sheet = .locations }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.groups, selection: $model.listSelection) { group in
                    resultLabel(group).tag(group.id)
                }.listStyle(.inset).focused($focus, equals: .list)
                    .onKeyPress(.return) { guard focus == .list else { return .ignored }; primary(); return .handled }
                    .onKeyPress(.space) {
                        guard focus == .list, let file = selectedFile else { return .ignored }
                        previewFile(file); return .handled
                    }
            }
        }
    }

    private func resultLabel(_ group: LibraryDisplayGroup) -> some View {
        let first = group.rows[0]
        let formats = group.rows.map(\.formats).joined(separator: " ・ ")
        let language = group.rows.first { $0.language != "不明" }?.language ?? first.language
        let summary = [first.version.isEmpty ? nil : first.version, formats, language]
            .compactMap { $0 }.joined(separator: " ・ ")
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(group.title).font(.headline).lineLimit(2)
                if group.rows.contains(where: { model.ledger.editions[$0.id]?.favorite == true }) {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("お気に入り")
                }
            }
            Text(summary).font(.callout).lineLimit(2)
            if group.rows.count == 1, let id = first.assetIDs.first, let file = model.ledger.assets[id] {
                Text(file.url.deletingLastPathComponent().lastPathComponent + " ・ " + first.status)
                    .foregroundStyle(.secondary).font(.caption).lineLimit(2)
            } else {
                let issues = group.rows.filter { $0.status != LibraryStatus.available.rawValue }
                Text(issues.isEmpty ? LibraryStatus.available.rawValue :
                        issues.map { $0.formats + "：" + $0.status }.joined(separator: "、"))
                    .foregroundStyle(.secondary).font(.caption)
            }
            if !first.match.isEmpty { Text("一致：\(first.match)").font(.caption).lineLimit(2) }
        }.padding(.vertical, 6)
    }

    private func previewFile(_ file: FileAsset) {
        guard file.kind != .project || !OpenProjects.shared.contains(file.url) else {
            model.error = "編集中の文書は編集ウインドウで確認してください。"; return
        }
        fileID = file.id
        model.checked(file) { preview = $0 }
    }
    private func primary() {
        if candidates.count == 1, let file = candidates.first,
           model.selected.flatMap({ model.ledger.editions[$0.id] })?.needsChoice != true {
            model.open(file, using: openDocument)
        } else { sheet = .choose(candidates) }
    }

    @ViewBuilder private var detail: some View {
        if let group = model.selectedGroup, let row = model.selected, let edition = model.ledger.editions[row.id] {
            VStack(spacing: 0) {
                if group.rows.count > 1 {
                    Picker("同名の資料", selection: $model.preferences.selection) {
                        ForEach(group.rows) { item in
                            Text(item.formats).tag(Optional(item.id))
                        }
                    }.pickerStyle(.segmented).padding(14)
                    Divider()
                }
                LibraryDetail(model: model, row: row, edition: edition, files: files, candidates: candidates,
                              fileID: $fileID, sheet: $sheet, primary: primary, preview: previewFile)
                    .id(row.id)
            }
        } else {
            ContentUnavailableView("教材を選択", systemImage: "doc.text.magnifyingglass",
                                   description: Text("関連ファイルと開く操作がここに表示されます。"))
        }
    }
}

private extension View {
    func rememberWidth(_ width: Binding<Double>) -> some View {
        background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size.width) { _, value in
                if value > 0 { width.wrappedValue = value }
            }
        })
    }
}
