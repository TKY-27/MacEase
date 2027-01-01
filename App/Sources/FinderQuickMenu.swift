import AppKit
import MenuCatalog

@MainActor
struct FinderQuickMenu {
    let nodes: [MenuNode]
    let radialNodes: [MenuNode?]
    private let file: MenuFile
    private let paths: [String]
    private let route: (URL) -> Void

    init?(
        file: MenuFile, hit: FinderWindowTracker.FileHit, selection: FinderSelectionReader.Selection,
        settings: FinderGestureSettings = FinderGestureSettings(), route: @escaping (URL) -> Void
    ) {
        guard selection.skipped == 0 else { return nil }
        let urls: [URL]
        switch hit {
        case .background:
            guard let folder = selection.folder, folder.isFileURL, folder.hasDirectoryPath else { return nil }
            urls = [folder]
        case .file(let url) where !selection.urls.contains(where: { $0.path == url.path }):
            urls = [url]
        case .file, .selected:
            urls = selection.urls
        }
        guard !urls.isEmpty, urls.allSatisfy({ RequestPath.isValid($0.path) }) else { return nil }
        self.file = file
        self.route = route
        paths = urls.map(\.path)
        nodes = Self.actions(file: file, urls: urls)
        guard !nodes.isEmpty else { return nil }
        radialNodes = Self.radialNodes(file: file, urls: urls, nodes: nodes, settings: settings)
    }

    static func actions(file: MenuFile, urls: [URL]) -> [MenuNode] {
        let tree = MenuLayout.tree(for: file, selection: urls)
        let actions = (tree.macEase + tree.finder).excluding(.update).filter { $0 != .separator }
        let commands = actions.filter(\.isCommand)
        var operations = actions.filter { !$0.isCommand }
        if !operations.isEmpty, !commands.isEmpty { operations.append(.separator) }
        return operations + commands
    }

    static func radialNodes(
        file: MenuFile, urls: [URL], nodes: [MenuNode], settings: FinderGestureSettings
    ) -> [MenuNode?] {
        let kinds = Set(urls.map { FileKind(fileURL: $0) ?? .any })
        let layout = settings[kinds.count == 1 ? kinds.first : nil]
        let more = file.moreTitle ?? String(localized: "More")
        let defaults = nodes.excluding(.preview)
        var primary: [MenuNode] = []
        var remaining: [MenuNode] = []
        for node in defaults {
            switch node {
            case .separator: continue
            case .submenu(more, let children): remaining += children
            case .action(_, let index) where file.entries[index].op == .archiveHatchExtract:
                remaining.append(node)
            default: primary.append(node)
            }
        }
        if primary.count > layout.count || (!remaining.isEmpty && primary.count == layout.count) {
            remaining = Array(primary.dropFirst(layout.count - 1)) + remaining
            primary = Array(primary.prefix(layout.count - 1))
        }
        if !remaining.isEmpty { primary.append(.submenu(title: more, children: remaining)) }

        var leaves: [FinderGestureSettings.Slot: MenuNode] = [:]
        func indexLeaves(_ choices: [MenuNode]) {
            for node in choices {
                switch node {
                case .submenu(_, let children): indexLeaves(children)
                case .action(_, let index):
                    let entry = file.entries[index]
                    guard entry.op != .archiveHatchExtract else { continue }
                    leaves[.entry(entry.op, entry.preset)] = .action(
                        title: entry.path.joined(separator: " › "), entryIndex: index)
                case .command(let command, _, let preset): leaves[.command(command, preset)] = node
                case .separator: break
                }
            }
        }
        if layout != FinderGestureSettings.automatic { indexLeaves(nodes) }
        return layout.enumerated().map { index, slot in
            switch slot {
            case .automatic: primary.indices.contains(index) ? primary[index] : nil
            case .empty: nil
            case .menu: .submenu(title: "MacEase", children: nodes)
            case .entry, .command: leaves[slot]
            }
        }
    }

    func show(_ node: MenuNode?) {
        let menu: NSMenu
        switch node {
        case .none: menu = makeMenu(nodes)
        case .submenu(_, let children): menu = makeMenu(children)
        case .action(_, let index):
            run(
                RunRequest(catalogVersion: file.catalogVersion, entryIndex: index, token: file.token, paths: paths)
                    .url(scheme: HostConfiguration.current.urlScheme))
            return
        case .command(let command, _, let preset):
            let request = HostCommandRequest(
                action: MenuCommandAction(command: command, preset: preset), catalogVersion: file.catalogVersion,
                token: file.token, paths: paths)
            run(request.url(scheme: HostConfiguration.current.urlScheme))
            return
        case .separator: return
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func run(_ url: URL?) {
        guard let url else { return NSSound.beep() }
        route(url)
    }

    private func makeMenu(_ nodes: [MenuNode]) -> NSMenu {
        let menu = NSMenu()
        for node in nodes {
            switch node {
            case .separator: menu.addItem(.separator())
            case .submenu(let title, let children):
                let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                parent.submenu = makeMenu(children)
            case .action, .command:
                menu.addItem(ClosureMenuItem(title: node.label) { show(node) })
            }
        }
        return menu
    }
}

extension MenuNode {
    var label: String {
        switch self {
        case .action(let title, _), .command(_, let title, _), .submenu(let title, _): title
        case .separator: ""
        }
    }

    fileprivate var isCommand: Bool {
        switch self {
        case .command: true
        case .submenu(_, let children): children.first?.isCommand == true
        default: false
        }
    }
}

extension Array where Element == MenuNode {
    fileprivate func excluding(_ command: HostCommand) -> [MenuNode] {
        var result: [MenuNode] = []
        for node in self {
            switch node {
            case .command(command, _, _): continue
            case .separator where result.isEmpty || result.last == .separator: continue
            case .submenu(let title, let children):
                let filtered = children.excluding(command)
                if !filtered.isEmpty { result.append(.submenu(title: title, children: filtered)) }
            default: result.append(node)
            }
        }
        if result.last == .separator { result.removeLast() }
        return result
    }
}
