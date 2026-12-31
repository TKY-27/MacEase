import AppKit
import Engine
import MenuCatalog
import SwiftUI

@MainActor
enum SettingsWindow {
    private static let minimumSize = NSSize(width: 720, height: 520)
    private static let initialSize = NSSize(width: 820, height: 600)
    private static let frameName = "Settings"

    static func make(
        store: SettingsStore, folders: FolderAccessStore, notifier: BatchNotifier, jobs: JobCenter,
        organization: OrganizationController?,
        supportDirectory: URL,
        showWelcome: @escaping () -> Void, rotateToken: @escaping () throws -> Void,
        openDiagnostics: (() -> Void)? = nil, reportIssue: (() -> Void)? = nil
    ) -> NSWindow {
        // The window title follows the controller's title.
        var controller: NSHostingController<SettingsView>?
        let view = SettingsView(
            store: store, folders: folders, notifier: notifier, jobs: jobs, supportDirectory: supportDirectory,
            organization: organization, showWelcome: showWelcome, rotateToken: rotateToken,
            openDiagnostics: openDiagnostics, reportIssue: reportIssue
        ) { controller?.title = $0 }
        let hosting = NSHostingController(rootView: view)
        hosting.sceneBridgingOptions = [.toolbars]
        controller = hosting
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.contentMinSize = minimumSize
        window.setContentSize(initialSize)
        window.setFrameAutosaveName(frameName)
        return window
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case finderMenu
    case finderWindows
    case folderAccess
    case images
    case video
    case audio
    case text
    case folders
    case intelligence
    case organization
    case workflows
    case advanced
    case about

    /// Finder integration, file kinds, automation, maintenance.
    static let sidebarSections: [[SettingsPage]] = [
        [.general, .finderMenu, .finderWindows, .folderAccess],
        [.images, .video, .audio, .text, .folders, .intelligence],
        [.organization, .workflows],
        [.advanced, .about],
    ]

    var id: Self { self }

    var title: String {
        switch self {
        case .general: String(localized: "General", comment: "Settings page")
        case .folderAccess: String(localized: "Folder Access", comment: "Settings page")
        case .organization: String(localized: "Organization", comment: "Settings page")
        case .workflows: String(localized: "Workflows", comment: "Settings page")
        case .finderMenu: String(localized: "Finder Menu", comment: "Settings page")
        case .finderWindows: String(localized: "Finder Windows", comment: "Settings page")
        case .images: String(localized: "Images", comment: "Settings page")
        case .video: String(localized: "Video", comment: "Settings page")
        case .audio: String(localized: "Audio", comment: "Settings page")
        case .folders: String(localized: "Folders", comment: "Settings page")
        case .text: String(localized: "Text & PDF", comment: "Settings page")
        case .intelligence: String(localized: "Text Recognition & AI", comment: "Settings page")
        case .advanced: String(localized: "Advanced", comment: "Settings page")
        case .about: String(localized: "About", comment: "Settings page")
        }
    }

    private var terms: String {
        switch self {
        case .general:
            "language login notifications updates menu bar recent save replace original delete trash welcome 言語 ログイン 通知 更新 メニューバー 最近 保存 置換 上書き 削除 ゴミ箱"
        case .finderMenu:
            "quick search shortcut keyboard services developer checksum base64 encoding presets terminal template hidden more order クイック検索 ショートカット キーボード サービス 開発者 チェックサム 文字コード プリセット ターミナル テンプレート 非表示 その他 順序"
        case .finderWindows:
            "preview storage status bar space gesture right click right-click double hold radial wheel speed size accessibility automation font wrap trusted プレビュー ストレージ 空き容量 ジェスチャ 右クリック ダブルクリック 長押し 円形 ラジアル 速度 サイズ アクセシビリティ オートメーション フォント 折り返し 信頼"
        case .folderAccess: "permission allowed locations monitored volumes アクセス権 許可 監視 ボリューム"
        case .images:
            "quality jpeg heic webp avif jxl png svg gif metadata gps color background blur rotation 画質 品質 メタデータ 位置情報 背景 ぼかし 回転"
        case .video:
            "codec h264 hevc frame rate fps gif thumbnail background rotation transparency コーデック フレームレート サムネイル 背景 回転 透過"
        case .audio: "bitrate mp3 aac opus vorbis vbr loudness lufs extract ビットレート 音量 ラウドネス 抽出"
        case .text: "encoding shift jis json indent sort csv pdf dpi layout 文字コード インデント 並べ替え 解像度 配置"
        case .folders: "duplicates empty exclude rename archive zip tree analysis 重複 空 除外 名前変更 リネーム アーカイブ 圧縮 ツリー 分析"
        case .intelligence:
            "ocr apple intelligence recognition language subtitles translation rename 文字認識 言語 字幕 翻訳 名前変更 リネーム"
        case .organization: "automatic organization policy watch rules categories 自動整理 監視 ルール カテゴリ"
        case .workflows: "workflow recipe batch actions saved ワークフロー レシピ 一括 アクション"
        case .advanced:
            "export import backup restore concurrency token security history undo reset diagnostics logs report 設定 書き出し 読み込み エクスポート インポート バックアップ 復元 同時処理 トークン 履歴 取り消し リセット 診断 ログ 報告"
        case .about: "version license credits バージョン ライセンス 謝辞"
        }
    }

    static func sections(matching search: String, settings: Engine.Settings = Engine.Settings()) -> [[SettingsPage]] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return sidebarSections }
        return sidebarSections.map { pages in
            pages.filter { page in
                let index = [page.title, page.rawValue, page.terms].joined(separator: " ")
                return words.allSatisfy(index.localizedStandardContains)
                    || (page == .finderMenu && menuScope(matching: search, settings: settings) != nil)
            }
        }.filter { !$0.isEmpty }
    }

    static func menuScope(matching search: String, settings: Engine.Settings = Engine.Settings()) -> MenuScope? {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        if HostCommand.allCases.contains(where: { MenuStrings.command($0).localizedStandardContains(term) }) {
            return .commands
        }
        if ["developer", "開発者", "checksum", "チェックサム", "base64"].contains(where: { $0.localizedStandardContains(term) })
        {
            return .any
        }
        if ["encoding", "文字コード"].contains(where: { $0.localizedStandardContains(term) }) { return .text }
        let compact = term.filter { !$0.isWhitespace }
        guard
            let op = OperationID.menuOrder.first(where: { operation in
                if MenuStrings.contains(term, in: MenuStrings.operation(operation)) { return true }
                return operation.menuPresetIDs.contains { preset in
                    if preset == OperationID.extraAnglePreset && !settings.extraRotationEnabled { return false }
                    let editable = MenuStrings.hasEditableValue(operation, preset)
                    if !editable, MenuStrings.contains(term, in: preset) { return true }
                    guard editable || operation == .imageCompress || operation == .videoCompress else { return false }
                    let label = MenuStrings.preset(operation, preset, settings: settings)
                    return MenuStrings.contains(compact, in: label.filter { !$0.isWhitespace })
                }
            })
        else { return nil }
        return op == .folderDownloadMedia ? .commands : MenuScope(op.kind)
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .finderMenu: "contextualmenu.and.cursorarrow"
        case .finderWindows: "rectangle.righthalf.inset.filled"
        case .folderAccess: "folder.badge.gearshape"
        case .organization: "tray.and.arrow.down"
        case .workflows: "square.stack.3d.up"
        case .images: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .folders: "folder"
        case .text: "doc.plaintext"
        case .intelligence: "text.viewfinder"
        case .advanced: "gearshape.2"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let store: SettingsStore
    let folders: FolderAccessStore
    let notifier: BatchNotifier
    let jobs: JobCenter
    let supportDirectory: URL
    let organization: OrganizationController?
    let showWelcome: () -> Void
    let rotateToken: () throws -> Void
    var openDiagnostics: (() -> Void)? = nil
    var reportIssue: (() -> Void)? = nil
    let showTitle: (String) -> Void

    @State private var search = ""
    @State private var page: SettingsPage? = .general

    private static let sidebarWidth: CGFloat = 240

    var body: some View {
        let sections = SettingsPage.sections(matching: search, settings: store.menuSettings)
        NavigationSplitView {
            List(selection: $page) {
                ForEach(sections, id: \.self) { pages in
                    Section {
                        ForEach(pages) { page in
                            Label(page.title, systemImage: page.symbol)
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search Settings")
            .navigationSplitViewColumnWidth(Self.sidebarWidth)
            .frame(minWidth: Self.sidebarWidth)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            if sections.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                detail(page ?? .general)
                    .formStyle(.grouped)
            }
        }
        .onChange(of: search) {
            let matches = sections.flatMap { $0 }
            if let first = matches.first, !matches.contains(where: { $0 == page }) { page = first }
        }
        .onChange(of: page, initial: true) { showTitle((page ?? .general).title) }
    }

    @ViewBuilder private func detail(_ page: SettingsPage) -> some View {
        switch page {
        case .general: GeneralSettingsView(store: store, notifier: notifier, showWelcome: showWelcome)
        case .folderAccess: FolderAccessSettingsView(folders: folders)
        case .organization:
            if let organization { OrganizationSettingsView(controller: organization) }
        case .workflows: WorkflowSettingsView(store: store)
        case .finderMenu:
            FinderMenuSettingsView(store: store, supportDirectory: supportDirectory, search: search)
        case .finderWindows: FinderWindowsSettingsView(store: store)
        case .images: ImageSettingsView(store: store)
        case .video: VideoSettingsView(store: store)
        case .audio: AudioSettingsView(store: store)
        case .folders: FolderSettingsView(store: store)
        case .text: TextSettingsView(store: store)
        case .intelligence: IntelligenceSettingsView(store: store)
        case .advanced:
            AdvancedSettingsView(
                store: store, jobs: jobs, supportDirectory: supportDirectory, rotateToken: rotateToken,
                openDiagnostics: openDiagnostics, reportIssue: reportIssue)
        case .about: AboutView()
        }
    }
}
