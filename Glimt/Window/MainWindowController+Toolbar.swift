import AppKit

// MARK: - Toolbar

extension NSToolbarItem.Identifier {
    static let back = Self("back")
    static let sortOrder = Self("sortOrder")
    static let filter = Self("filter")
    static let slideshow = Self("slideshow")
    static let otherScreen = Self("otherScreen")
    static let info = Self("info")
    static let share = Self("share")
    static let search = Self("search")
}

extension MainWindowController: NSSharingServicePickerToolbarItemDelegate {
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        targetURLs()
    }
}

extension MainWindowController: NSToolbarDelegate, NSSearchFieldDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The space splits what the grid lists from what is done with the pictures.
        [.back, .flexibleSpace, .sortOrder, .filter, .space, .share, .slideshow, .otherScreen, .info, .search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case .back:
            let item = button(identifier, String(localized: "Back"), "chevron.left", #selector(goBack(_:)))
            item.isNavigational = true
            return item
        case .sortOrder:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
            item.label = String(localized: "Sort")
            item.toolTip = String(localized: "Sort order")
            item.menu = MainMenu.sortByMenu()
            item.showsIndicator = false
            return item
        case .filter:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Filter")
            item.toolTip = String(localized: "Show only images, videos or a tag")
            item.menu = MainMenu.filterMenu()
            item.showsIndicator = false
            filterItem = item
            updateFilterItem()
            return item
        case .slideshow:
            return button(identifier, String(localized: "Slideshow"), "play", #selector(toggleSlideshow(_:)))
        case .otherScreen:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Show on Another Screen")
            item.toolTip = String(localized: "Show on Another Screen")
            item.menu = MainMenu.screenMenu(inToolbar: true)
            item.showsIndicator = false
            screenItem = item
            updateScreenItem()
            return item
        case .share:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Share")
            item.delegate = self
            return item
        case .info:
            return button(identifier, String(localized: "Info"), "info.circle", #selector(toggleInspector(_:)))
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.searchField.delegate = self
            item.searchField.placeholderString = String(localized: "Search names")
            item.preferredWidthForSearchField = 180
            searchItem = item
            return item
        default:
            return nil
        }
    }

    /// Filled in the accent while a filter hides something, so missing pictures explain
    /// themselves. (A search does that already: its text is in the field.)
    func updateFilterItem() {
        let isOn = model.kindFilter != .all || model.tagFilter != nil
        let image = NSImage(systemSymbolName: isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                            accessibilityDescription: isOn ? String(localized: "filtered") : nil)
        filterItem?.image = isOn ? image?.withSymbolConfiguration(.init(paletteColors: [Palette.onAccentFill, Palette.accentFill])) : image
    }

    /// In the accent for lines and ticks while this window's picture is on another screen. The
    /// symbol is Apple's for controls that start AirPlay; the HIG keeps the name out of buttons.
    @objc func updateScreenItem() {
        let isOn = ScreenOutput.shared.isShowing(self)
        let image = NSImage(systemSymbolName: "airplayvideo", accessibilityDescription: String(localized: "Show on Another Screen"))
        screenItem?.image = isOn ? image?.withSymbolConfiguration(.init(paletteColors: [Palette.accent])) : image
    }

    private func button(_ identifier: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = label
        item.action = action
        item.target = self
        item.isBordered = true
        return item
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        model.searchText = field.stringValue
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        model.searchText = ""
        browser.focus()
    }
}
