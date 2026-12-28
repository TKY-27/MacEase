import AppKit

/// Routes key equivalents; agents hide the bar.
enum MainMenu {
    @MainActor
    static func make(
        openSettings: @escaping @MainActor () -> Void, openActivity: @escaping @MainActor () -> Void,
        openDiagnostics: (@MainActor () -> Void)? = nil, reportIssue: (@MainActor () -> Void)? = nil
    ) -> NSMenu {
        let main = NSMenu()
        main.addItem(
            submenu(
                "MacEase",
                [
                    ClosureMenuItem(
                        title: String(localized: "Settings…", comment: "Menu bar item"), keyEquivalent: ",",
                        handler: openSettings),
                    .separator(),
                    menuItem(
                        String(localized: "Quit MacEase", comment: "Menu bar item"),
                        #selector(NSApplication.terminate(_:)), "q"),
                ]))
        main.addItem(
            submenu(
                String(localized: "Edit", comment: "Main menu title"),
                [
                    menuItem(String(localized: "Undo", comment: "Edit menu item"), NSSelectorFromString("undo:"), "z"),
                    menuItem(String(localized: "Redo", comment: "Edit menu item"), NSSelectorFromString("redo:"), "Z"),
                    .separator(),
                    menuItem(String(localized: "Cut", comment: "Edit menu item"), #selector(NSText.cut(_:)), "x"),
                    menuItem(String(localized: "Copy", comment: "Edit menu item"), #selector(NSText.copy(_:)), "c"),
                    menuItem(String(localized: "Paste", comment: "Edit menu item"), #selector(NSText.paste(_:)), "v"),
                ] + editorItems(.clipboard) + [
                    menuItem(
                        String(localized: "Delete", comment: "Edit menu item"), #selector(NSText.delete(_:)), ""),
                    menuItem(
                        String(localized: "Select All", comment: "Edit menu item"), #selector(NSText.selectAll(_:)),
                        "a"),
                    .separator(),
                ] + editorItems(.edit)))
        main.addItem(submenu(String(localized: "View", comment: "Main menu title"), editorItems(.view)))
        main.addItem(
            submenu(
                String(localized: "Image", comment: "Main menu title"),
                editorItems(.image) + [
                    .separator(),
                    submenu(String(localized: "Markup Tools", comment: "Image submenu"), editorItems(.markup)),
                ]))
        main.addItem(submenu(String(localized: "Arrange", comment: "Main menu title"), editorItems(.arrange)))
        var windows: [NSMenuItem] = [
            ClosureMenuItem(
                title: String(localized: "Show Activity", comment: "Window menu item"), handler: openActivity)
        ]
        if let openDiagnostics {
            windows.append(ClosureMenuItem(title: String(localized: "Diagnostics & Logs…"), handler: openDiagnostics))
        }
        main.addItem(
            submenu(
                String(localized: "Window", comment: "Main menu title"),
                windows + [
                    .separator(),
                    menuItem(
                        String(localized: "Close", comment: "Window menu item"), #selector(NSWindow.performClose(_:)),
                        "w"),
                ]))
        if let reportIssue {
            main.addItem(
                submenu(
                    String(localized: "Help"),
                    [ClosureMenuItem(title: String(localized: "Report Issue…"), handler: reportIssue)]))
        }
        return main
    }

    /// Enabled only while an editor is key.
    @MainActor
    private static func editorItems(_ menu: EditorCommand.Menu) -> [NSMenuItem] {
        EditorCommand.allCases.filter { $0.menu == menu }.flatMap { command in
            command.endsGroup ? [command.menuItem(), .separator()] : [command.menuItem()]
        }
    }

    private static func menuItem(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }
}
