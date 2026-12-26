import AppKit

extension App: NSMenuDelegate, NSMenuItemValidation, NSToolbarDelegate, NSSearchFieldDelegate {
    private static let addID = NSToolbarItem.Identifier("AddComputer")
    private static let organizeID = NSToolbarItem.Identifier("OrganizeComputers")
    private static let searchID = NSToolbarItem.Identifier("FindComputer")

    private func command(_ menu: NSMenu, _ title: String, _ action: Selector,
                         key: String = "", target: AnyObject? = nil,
                         modifiers: NSEvent.ModifierFlags = .command, symbol: String? = nil) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = target
        item.keyEquivalentModifierMask = modifiers
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    func installMenus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        let app = submenu("Remote Nodes")
        command(app, "About Remote Nodes", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        command(app, "Smart Routing", #selector(toggleRouting), target: self, symbol: "network")
        app.items.last?.toolTip = "Select a network path when connecting. Turn off to use the system route for new connections."
        command(app, "Privacy Policy…", #selector(openPrivacy), target: self)
        app.addItem(.separator())
        let services = NSMenu(title: "Services")
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        command(app, "Hide Remote Nodes", #selector(NSApplication.hide(_:)), key: "h")
        command(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.option, .command])
        command(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        command(app, "Quit Remote Nodes", #selector(NSApplication.terminate(_:)), key: "q")
        let file = submenu("File")
        command(file, "Add Computer…", #selector(addComputer), key: "n", target: self)
        command(file, "New Category…", #selector(newCategory), key: "n", target: self, modifiers: [.command, .shift])
        let nodes = NSMenu(title: "Connect to Computer")
        nodes.delegate = self
        file.addItem(withTitle: nodes.title, action: nil, keyEquivalent: "").submenu = nodes
        computersMenu = nodes
        file.addItem(.separator())
        command(file, "Close Window", #selector(NSWindow.performClose(_:)), key: "w")

        let edit = submenu("Edit")
        command(edit, "Undo", Selector(("undo:")), key: "z")
        command(edit, "Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift])
        edit.addItem(.separator())
        for (title, key, selector) in [("Cut","x","cut:"),("Copy","c","copy:"),("Paste","v","paste:"),("Select All","a","selectAll:")] {
            command(edit, title, Selector(selector), key: key)
        }
        command(edit, "Find Computer…", #selector(findComputer), key: "f", target: self)
        let view = submenu("View")
        command(view, "Show Categories", #selector(toggleCategories), target: self)
        #if !RN_LOCAL_INSTALL
        command(view, "Widget Layout…", #selector(openWidgetLayout), target: self)
        #endif
        view.addItem(.separator())
        let wheel = Canvas.wheelMenu()
        view.addItem(withTitle: wheel.title, action: nil, keyEquivalent: "").submenu = wheel
        command(view, "Always Show Arrow", #selector(Canvas.toggleAlwaysShowArrow(_:)))
        view.addItem(.separator())
        command(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control])
        let windows = submenu("Window")
        command(windows, "Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m")
        command(windows, "Zoom", #selector(NSWindow.performZoom(_:)))
        windows.addItem(.separator())
        command(windows, "Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), key: "\t", modifiers: [.control, .shift])
        command(windows, "Show Next Tab", #selector(NSWindow.selectNextTab(_:)), key: "\t", modifiers: [.control])
        let displays = NSMenu(title: "Move Tab to Display")
        displays.delegate = self
        displaysMenu = displays
        windows.addItem(withTitle: displays.title, action: nil, keyEquivalent: "").submenu = displays
        command(windows, "Group Sessions by Display", #selector(groupSessionWindows(_:)), target: self)
        windows.addItem(.separator())
        command(windows, "All Computers", #selector(showList), key: "l", target: self)
        command(windows, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = windows
        let help = submenu("Help")
        command(help, "Remote Nodes Help", #selector(openHelp), key: "?", target: self)
        command(help, "Privacy Policy…", #selector(openPrivacy), target: self)
        NSApp.helpMenu = help
        NSApp.mainMenu = main

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "RemoteNodesMenu"
        status.button?.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Remote Nodes")
        status.button?.toolTip = "Remote Nodes"
        status.button?.setAccessibilityLabel("Remote Nodes")
        let menu = NSMenu(title: "Remote Nodes")
        menu.delegate = self
        status.menu = menu
        statusItem = status
    }

    @objc private func toggleRouting() {
        DesktopRoute.enabled.toggle()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleRouting) {
            menuItem.state = DesktopRoute.enabled ? .on : .off
            return true
        }
        if menuItem.action == #selector(toggleCategories) {
            menuItem.state = store.catalog.arrangement?.grouped == false ? .off : .on
        }
        if [#selector(toggleCategories), #selector(newCategory), #selector(addComputer), #selector(openWidgetLayout),
            #selector(openHelp), #selector(openPrivacy)]
            .contains(where: { $0 == menuItem.action }) {
            return store.sheet == nil && store.categoryEditor == nil
        }
        if menuItem.action == #selector(moveSessionTab(_:)) {
            guard let window = NSApp.keyWindow as? SessionWindow,
                  let screen = menuItem.representedObject as? NSScreen else { return false }
            return screen != window.screen && NSScreen.screens.contains(screen)
        }
        return menuItem.action != #selector(groupSessionWindows(_:)) || NSApp.keyWindow is SessionWindow
    }

    private func populateComputers(_ menu: NSMenu) {
        let catalog = store.catalog
        for section in catalog.computerArrangement.sections(catalog.nodes, search: "") where !section.nodes.isEmpty {
            if let category = section.category { menu.addItem(.sectionHeader(title: category.name)) }
            for node in section.nodes {
                let item = menu.addItem(withTitle: node.displayName, action: #selector(selectComputer(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = node.id
                item.image = NodeIcon(node: node, side: 20).portrait
                item.toolTip = node.endpoint
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === displaysMenu {
            for (index, screen) in NSScreen.screens.enumerated() {
                let item = menu.addItem(withTitle: "\(index + 1). \(screen.localizedName)",
                                        action: #selector(moveSessionTab(_:)), keyEquivalent: "")
                item.representedObject = screen
                item.state = screen == (NSApp.keyWindow as? SessionWindow)?.screen ? .on : .off
                item.target = self
            }
            return
        }
        if menu === computersMenu {
            populateComputers(menu)
            if menu.items.isEmpty { command(menu, "Add Computer…", #selector(addComputer), target: self) }
            return
        }
        command(menu, "All Computers", #selector(showList), target: self, symbol: "square.grid.2x2")
        populateComputers(menu)
        menu.addItem(.separator())
        command(menu, "Add Computer…", #selector(addComputer), target: self)
        menu.addItem(.separator())
        command(menu, "Quit Remote Nodes", #selector(NSApplication.terminate(_:)), target: NSApp)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        command(menu, "All Computers", #selector(showList), target: self)
        populateComputers(menu)
        return menu
    }

    @objc private func selectComputer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let node = store.catalog.nodes.first(where: { $0.id == id }) else { return }
        openPreferred(node)
    }
    private func showSheet(_ kind: NodeSheet.Kind) {
        showList()
        guard store.sheet == nil, store.categoryEditor == nil else { return }
        store.sheet = NodeSheet(kind: kind, node: nil)
    }
    @objc private func addComputer() { showSheet(.add) }
    @objc private func openHelp() { showSheet(.help) }
    @objc private func openPrivacy() { showSheet(.privacy) }
    @objc private func openWidgetLayout() { showSheet(.widgetLayout) }
    @objc private func newCategory() {
        showList()
        guard store.sheet == nil, store.categoryEditor == nil else { return }
        store.categoryEditor = CategoryEditorRequest()
    }
    @objc private func toggleCategories() {
        showList()
        guard store.sheet == nil, store.categoryEditor == nil else { return }
        store.organize { $0.grouped.toggle() }
    }
    @objc private func findComputer(_ sender: Any?) {
        showList()
        guard store.sheet == nil, store.categoryEditor == nil else { return }
        searchItem?.beginSearchInteraction()
    }

    func installToolbar(on window: NSWindow) {
        store.clearSearchField = { [weak self] in self?.searchItem?.searchField.stringValue = "" }
        let toolbar = NSToolbar(identifier: "ComputerLibrary")
        toolbar.displayMode = .iconOnly
        toolbar.delegate = self
        window.toolbar = toolbar
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.organizeID, Self.addID, Self.searchID]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.organizeID {
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "Organize"
            #if RN_LOCAL_INSTALL
            item.toolTip = "Organize computers and categories"
            #else
            item.toolTip = "Organize computers, categories and widget layout"
            #endif
            item.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Organize Computers")
            let menu = NSMenu(title: "Organize Computers")
            command(menu, "New Category…", #selector(newCategory), target: self, symbol: "folder.badge.plus")
            menu.addItem(.separator())
            command(menu, "Show Categories", #selector(toggleCategories), target: self)
            #if !RN_LOCAL_INSTALL
            menu.addItem(.separator())
            command(menu, "Widget Layout…", #selector(openWidgetLayout), target: self, symbol: "square.grid.2x2")
            #endif
            item.menu = menu
            item.showsIndicator = true
            return item
        }
        if id == Self.searchID {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Find a computer"
            item.searchField.setAccessibilityLabel("Find a computer")
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = true
            searchItem = item
            return item
        }
        let label: String, symbol: String, action: Selector
        switch id {
        case Self.addID: (label, symbol, action) = ("Add Computer", "plus", #selector(addComputer))
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label; item.paletteLabel = label; item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self; item.action = action
        return item
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        store.search = field.stringValue
    }
    func searchFieldDidEndSearching(_ sender: NSSearchField) { store.search = sender.stringValue }
}
