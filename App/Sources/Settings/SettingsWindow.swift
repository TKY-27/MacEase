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
            "language login notifications updates menu bar recent save replace original delete trash welcome 言語 ログイン 通知 更新 メニューバー 最近 保存 置換 上書き 削除 ゴミ箱 语言 登录 通知 更新 菜单栏 最近 保存 替换 删除 废纸篓 언어 로그인 알림 업데이트 메뉴막대 최근 저장 대치 삭제 휴지통"
        case .finderMenu:
            "quick search shortcut keyboard services developer checksum base64 encoding presets terminal template hidden more order クイック検索 ショートカット キーボード サービス 開発者 チェックサム 文字コード プリセット ターミナル テンプレート 非表示 その他 順序 快速搜索 快捷键 键盘 服务 开发者 校验和 编码 预设 终端 模板 隐藏 更多 顺序 빠른검색 단축키 키보드 서비스 개발자 체크섬 인코딩 프리셋 터미널 템플릿 숨김 더보기 순서"
        case .finderWindows:
            "preview storage status bar space gesture right click right-click double hold radial wheel speed size accessibility automation font wrap trusted プレビュー ストレージ 空き容量 ジェスチャ 右クリック ダブルクリック 長押し 円形 ラジアル 速度 サイズ アクセシビリティ オートメーション フォント 折り返し 信頼 预览 储存空间 可用空间 手势 右键 双击 长按 环形 圆形 速度 大小 无障碍 辅助功能 自动化 字体 换行 信任 미리보기 저장공간 여유공간 제스처 오른쪽클릭 이중클릭 길게누르기 원형 속도 크기 손쉬운사용 자동화 서체 줄바꿈 신뢰"
        case .folderAccess:
            "permission allowed locations monitored volumes アクセス権 許可 監視 ボリューム 访问权限 允许 监视 宗卷 접근권한 허용 감시 볼륨"
        case .images:
            "quality jpeg heic webp avif jxl png svg gif metadata gps color background blur rotation 画質 品質 メタデータ 位置情報 背景 ぼかし 回転 画质 质量 元数据 位置 背景 模糊 旋转 화질 품질 메타데이터 위치 배경 흐림 회전"
        case .video:
            "codec h264 hevc frame rate fps gif thumbnail background rotation transparency コーデック フレームレート サムネイル 背景 回転 透過 编解码器 帧率 缩略图 背景 旋转 透明 코덱 프레임속도 썸네일 배경 회전 투명"
        case .audio:
            "bitrate mp3 aac opus vorbis vbr loudness lufs extract ビットレート 音量 ラウドネス 抽出 比特率 音量 响度 提取 비트전송률 음량 라우드니스 추출"
        case .text:
            "encoding shift jis json indent sort csv pdf dpi layout 文字コード インデント 並べ替え 解像度 配置 文本编码 缩进 排序 分辨率 布局 텍스트인코딩 들여쓰기 정렬 해상도 레이아웃"
        case .folders:
            "duplicates empty exclude rename archive zip tree analysis 重複 空 除外 名前変更 リネーム アーカイブ 圧縮 ツリー 分析 重复 空 排除 重命名 归档 压缩 树 分析 중복 빈폴더 제외 이름변경 아카이브 압축 트리 분석"
        case .intelligence:
            "ocr apple intelligence recognition language subtitles translation rename 文字認識 言語 字幕 翻訳 名前変更 リネーム 文字识别 语言 字幕 翻译 重命名 텍스트인식 언어 자막 번역 이름변경"
        case .organization:
            "automatic organization policy watch rules categories 自動整理 監視 ルール カテゴリ 自动整理 监视 规则 类别 자동정리 감시 규칙 카테고리"
        case .workflows: "workflow recipe batch actions saved ワークフロー レシピ 一括 アクション 工作流程 批量 操作 작업흐름 워크플로 일괄 동작"
        case .advanced:
            "export import backup restore concurrency token security history undo reset diagnostics logs report 設定 書き出し 読み込み エクスポート インポート バックアップ 復元 同時処理 トークン 履歴 取り消し リセット 診断 ログ 報告 设置 导出 导入 备份 恢复 并发 令牌 历史 撤销 还原 诊断 日志 报告 설정 내보내기 가져오기 백업 복원 동시처리 토큰 기록 실행취소 재설정 진단 로그 보고"
        case .about: "version license credits バージョン ライセンス 謝辞 版本 许可 致谢 버전 라이선스 감사의말"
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
        if [
            "developer", "開発者", "开发者", "개발자", "checksum", "チェックサム", "校验和", "체크섬", "base64",
        ].contains(where: { $0.localizedStandardContains(term) }) {
            return .any
        }
        if ["encoding", "文字コード", "文本编码", "텍스트 인코딩"].contains(where: { $0.localizedStandardContains(term) }) {
            return .text
        }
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
