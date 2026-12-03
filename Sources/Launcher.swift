import AppKit
import Carbon

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "q" {
            NSApp.terminate(nil)
            return true
        }
        let editing: [String: Selector] = ["x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)),
                                           "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:))]
        if event.modifierFlags.contains(.command), let action = editing[event.charactersIgnoringModifiers ?? ""],
           firstResponder?.tryToPerform(action, with: self) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class Launcher: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let pages: [Page]
    private var shown: Page
    private var backStack: [Visit] = []
    private var results: [Item] = []
    private var rows: [ListRow] = []
    private var showsShortcuts = false

    private struct Visit {
        let page: Page
        let query: String
        let row: Int
    }

    private enum ListRow {
        case header(String)
        case item(Item)

        var isHeader: Bool { if case .header = self { true } else { false } }
    }
    private let width: CGFloat = 750, height: CGFloat = 485
    private let searchHeight: CGFloat = 56, headerHeight: CGFloat = 30, footerHeight: CGFloat = 40
    private let panel: Panel
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let header = label(10, .bold, Theme.muted)
    private let emptyState = label(12, .regular, Theme.muted)
    private let resultCount = label(11, .regular, Theme.muted)
    private let actionHint = label(11)
    private let enterPill = Pill("↵")
    private var switchParts: [NSView] = []
    private var removeParts: [NSView] = []
    var keyRecorder: ((NSEvent?) -> Void)?
    private let switchHint = label(11, .regular, Theme.muted)
    private let listWidthWithPreview: CGFloat = 330
    private let previewCharacterLimit = 20_000
    private let previewScroll = NSTextView.scrollableTextView()
    private var previewText: NSTextView { previewScroll.documentView as! NSTextView }
    private let previewImage = NSImageView()
    private let previewDivider = Decoration(frame: NSRect(x: 0, y: 0, width: 1, height: 1), fill: Theme.border)
    private let placeholderStyle = placeholderAttributes(17)

    init(pages: [Page]) {
        self.pages = pages
        shown = pages[0]
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        buildPanel()
        drawOnceHidden()
        NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self, event.window === panel else { return event }
            if event.type == .keyDown, let record = keyRecorder {
                record(event)
                return nil
            }
            return handleShortcut(event) ? nil : event
        }
        NotificationCenter.default.addObserver(forName: .pageChanged, object: nil, queue: .main) { [weak self] note in
            guard let self, panel.isVisible, note.object == nil || note.object as AnyObject? === shown else { return }
            refresh(selecting: max(table.selectedRow, 0))
        }
    }

    var isShowing: Bool { panel.isVisible }

    func toggle(_ page: Page) {
        if panel.isVisible && shown === page { return hide() }
        present(page)
    }

    func present(_ page: Page) {
        backStack = []
        show(page)
    }

    private var nextPage: Page { shown === pages[0] ? pages[1 % pages.count] : pages[0] }

    private func show(_ page: Page, returningTo visit: Visit? = nil) {
        if !panel.isVisible || shown !== page { page.willShow() }
        shown = page
        field.stringValue = visit?.query ?? ""
        field.placeholderAttributedString = NSAttributedString(string: page.placeholder, attributes: placeholderStyle)
        switchHint.stringValue = nextPage.name
        switchParts.forEach { $0.isHidden = page === pages[0] }
        refresh(selecting: visit?.row ?? 0)
        if panel.isVisible { return }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - width / 2, y: frame.maxY - frame.height * 0.2 - height))
        panel.alphaValue = 0
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.08; panel.animator().alphaValue = 1 }
    }

    // The first open used to build layers, the blur and the text editor mid fade, which flashed for a frame.
    private func drawOnceHidden() {
        refresh()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        (panel.fieldEditor(true, for: field) as? NSTextView)?.insertionPointColor = Theme.accent
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderOut(nil)
    }

    private func hide() {
        let record = keyRecorder
        keyRecorder = nil
        record?(nil)
        backStack = []
        showsShortcuts = false
        panel.orderOut(nil)
    }

    private func goBack() {
        guard let previous = backStack.popLast() else { return hide() }
        show(previous.page, returningTo: previous)
    }

    private func open(_ page: Page) {
        if page === shown { return refresh(selecting: table.selectedRow) }
        guard let index = backStack.firstIndex(where: { $0.page === page }) else {
            backStack.append(Visit(page: shown, query: field.stringValue, row: table.selectedRow))
            return show(page)
        }
        let previous = backStack[index]
        backStack.removeSubrange(index...)
        show(page, returningTo: previous)
    }

    private func refresh(selecting row: Int = 0) {
        results = shown.search(query)
        header.stringValue = (results.first?.section ?? shown.name).uppercased()
        layoutList(withPreview: shown.hasPreview || results.first?.preview != nil)
        showRows(listRows(for: results))
        emptyState.isHidden = !results.isEmpty
        resultCount.stringValue = "\(results.count) result\(results.count == 1 ? "" : "s")"
        select(min(row, rows.count - 1))
        showSelection()
    }

    // Rebuilding every row view costs ~10 ms a keystroke, so rows that keep their kind and height are refilled in place.
    private func showRows(_ newRows: [ListRow]) {
        let keepsShape = zip(rows, newRows).allSatisfy { $0.isHeader == $1.isHeader }
        rows = newRows
        guard keepsShape else { return table.reloadData() }
        table.enumerateAvailableRowViews { rowView, row in
            switch rows.indices.contains(row) ? rows[row] : nil {
            case .header(let title)?: (rowView.view(atColumn: 0) as? SectionHeader)?.show(title)
            case .item(let item)?: (rowView.view(atColumn: 0) as? Cell)?.show(item)
            case nil: break
            }
        }
        table.noteNumberOfRowsChanged()
    }

    private func listRows(for items: [Item]) -> [ListRow] {
        var rows: [ListRow] = [], section = items.first?.section
        for item in items {
            if let nextSection = item.section, nextSection != section {
                rows.append(.header(nextSection))
                section = nextSection
            }
            rows.append(.item(item))
        }
        return rows
    }

    private func item(at row: Int) -> Item? {
        guard rows.indices.contains(row), case .item(let item) = rows[row] else { return nil }
        return item
    }

    private var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }

    private func layoutList(withPreview: Bool) {
        let listWidth = withPreview ? listWidthWithPreview : width
        scroll.frame.size.width = listWidth
        table.sizeLastColumnToFit()
        header.frame.size.width = listWidth - 44
        emptyState.frame.size.width = listWidth
        previewDivider.isHidden = !withPreview
    }

    private func showSelection() {
        let row = table.selectedRow
        let item = item(at: row)
        updateActionHint(for: item)

        previewScroll.isHidden = true
        previewImage.isHidden = true
        switch item?.preview {
        case .text(let text):
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.font(12, weight: .regular),
                                                             .foregroundColor: Theme.text]
            showPreviewText(NSAttributedString(string: String(text.prefix(previewCharacterLimit)), attributes: attributes), inset: NSSize(width: 14, height: 14))
        case .rich(let text):
            showPreviewText(text, inset: NSSize(width: 18, height: 16))
        case .code(let text):
            showPreviewText(highlightedCode(String(text.prefix(previewCharacterLimit))), inset: NSSize(width: 16, height: 16))
        case .answer(let expression, let result):
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            let text = NSMutableAttributedString(string: expression + "\n\n", attributes: [
                .font: Theme.font(15), .foregroundColor: Theme.muted, .paragraphStyle: centered])
            text.append(NSAttributedString(string: result, attributes: [
                .font: Theme.font(34, weight: .semibold), .foregroundColor: Theme.text, .paragraphStyle: centered]))
            showPreviewText(text, inset: NSSize(width: 24, height: 135))
        case .image(let url):
            previewImage.image = nil
            previewImage.isHidden = false
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let image = thumbnail(of: url, maxPixels: 1000)
                DispatchQueue.main.async { [self] in
                    if case .image(let selected)? = self.item(at: table.selectedRow)?.preview, selected == url { previewImage.image = image }
                }
            }
        case nil:
            break
        }
    }

    private func showPreviewText(_ text: NSAttributedString, inset: NSSize) {
        previewText.textContainerInset = inset
        previewText.textStorage?.setAttributedString(text)
        previewText.scroll(.zero)
        previewScroll.isHidden = false
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showSelection() }

    private func select(_ row: Int, direction: Int = 1) {
        var row = row
        while rows.indices.contains(row) && item(at: row) == nil { row += direction }
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        scrollInstantly(toShow: row)
        updateShortcuts()
    }

    private var groupStarts: [Int] { rows.indices.filter { item(at: $0) != nil && item(at: $0 - 1) == nil } }

    private func updateActionHint(for item: Item?) {
        let usesCommand = showsShortcuts && item?.commandRun != nil
        let action = usesCommand ? item?.commandAction ?? "" : item?.action ?? ""
        actionHint.stringValue = action.isEmpty ? shown.actionName : action
        enterPill.text.stringValue = usesCommand ? "⌘↵" : "↵"
        removeParts.forEach { $0.isHidden = !(showsShortcuts && item?.remove != nil) }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let commandHeld = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        if event.type == .flagsChanged {
            showsShortcuts = commandHeld
            updateShortcuts()
            updateActionHint(for: item(at: table.selectedRow))
            return false
        }
        if commandHeld, event.keyCode == kVK_Delete, let remove = item(at: table.selectedRow)?.remove {
            remove()
            refresh(selecting: max(table.selectedRow, 0))
            return true
        }
        if commandHeld, [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), let run = item(at: table.selectedRow)?.commandRun {
            hide()
            run()
            return true
        }
        guard commandHeld, let number = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(number) else { return false }
        let numbered = shortcutRows()
        guard numbered.indices.contains(number - 1) else { return true }
        select(numbered[number - 1])
        runSelected()
        return true
    }

    private func shortcutRows() -> [Int] {
        let visible = scroll.contentView.documentVisibleRect
        let range = table.rows(in: visible)
        return Array((range.lowerBound..<range.upperBound).filter { row in
            let rect = table.rect(ofRow: row)
            return item(at: row) != nil && rect.minY >= visible.minY - 1 && rect.maxY <= visible.maxY + 1
        }.prefix(9))
    }

    private func updateShortcuts() {
        let numbered = showsShortcuts ? shortcutRows() : []
        let range = table.rows(in: scroll.contentView.documentVisibleRect)
        for row in range.lowerBound..<range.upperBound {
            let number = numbered.firstIndex(of: row).map { $0 + 1 }
            (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell)?.showShortcut(number)
        }
    }

    // Not scrollRowToVisible: its animation lags behind a held arrow key.
    private func scrollInstantly(toShow row: Int) {
        let visible = scroll.contentView
        var rowRect = table.rect(ofRow: row)
        if row > 0 && item(at: row - 1) == nil { rowRect = rowRect.union(table.rect(ofRow: row - 1)) }
        var top = visible.bounds.minY
        if rowRect.minY < top { top = rowRect.minY }
        if rowRect.maxY > top + visible.bounds.height { top = rowRect.maxY - visible.bounds.height }
        visible.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(visible)
    }

    @objc private func runSelected() {
        guard let item = item(at: table.selectedRow), item.opens != nil || item.run != nil else { return }
        shown.didSelect(item, query: query)
        if let page = item.opens {
            item.run?()
            open(page)
            return
        }
        hide()
        item.run?()
    }

    func controlTextDidChange(_ notification: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1, direction: -1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            select(groupStarts.last { $0 < table.selectedRow } ?? groupStarts.first ?? 0)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            select(groupStarts.first { $0 > table.selectedRow } ?? rows.count - 1, direction: -1)
        case #selector(NSResponder.insertNewline(_:)): runSelected()
        case #selector(NSResponder.cancelOperation(_:)): goBack()
        case #selector(NSResponder.deleteBackward(_:)) where field.stringValue.isEmpty && !backStack.isEmpty: goBack()
        case #selector(NSResponder.insertTab(_:)): if shown !== pages[0] { toggle(nextPage) }
        default: return false
        }
        return true
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { item(at: row) == nil ? 30 : 44 }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { item(at: row) != nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: Row.id, owner: nil) as? Row ?? Row()
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let header = tableView.makeView(withIdentifier: SectionHeader.id, owner: nil) as? SectionHeader ?? SectionHeader()
            header.show(title)
            return header
        case .item(let item):
            let cell = tableView.makeView(withIdentifier: Cell.id, owner: nil) as? Cell ?? Cell()
            cell.show(item)
            return cell
        }
    }

    private func buildPanel() {
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = Theme.background
        panel.hasShadow = true
        panel.delegate = self

        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        let background = NSView(frame: bounds)
        panel.contentView = background

        let searchTop = height - searchHeight
        let searchIcon = NSImageView(frame: NSRect(x: 20, y: searchTop + 15, width: 26, height: 26))
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        searchIcon.contentTintColor = Theme.muted

        field.frame = NSRect(x: 55, y: searchTop + 13, width: width - 75, height: 26)
        field.font = Theme.font(17)
        field.textColor = Theme.text
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self

        let listTop = searchTop - 1 - headerHeight
        header.frame = NSRect(x: 20, y: listTop + 8, width: width - 44, height: 16)

        let column = NSTableColumn(identifier: Cell.id)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.rowHeight = 44
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(runSelected)

        scroll.frame = NSRect(x: 0, y: footerHeight + 6, width: width, height: listTop - footerHeight - 6)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.documentView = table
        table.sizeLastColumnToFit()

        emptyState.stringValue = "No results"
        emptyState.alignment = .center
        emptyState.frame = NSRect(x: 0, y: scroll.frame.midY - 8, width: width, height: 18)

        let footer = Decoration(frame: NSRect(x: 0, y: 0, width: width, height: footerHeight),
                                fill: Theme.sidebar)
        resultCount.frame = NSRect(x: 20, y: 12, width: 200, height: 16)
        switchParts = [divider(), switchHint, Pill("Tab")]
        removeParts = [divider(), label(11, .regular, Theme.muted), Pill("⌘⌫")]
        (removeParts[1] as? NSTextField)?.stringValue = "Remove"
        removeParts.forEach { $0.isHidden = true }
        let hints = NSStackView(views: removeParts + [actionHint, enterPill] + switchParts)
        hints.spacing = 6
        hints.setCustomSpacing(10, after: removeParts[0])
        hints.setCustomSpacing(10, after: removeParts[2])
        hints.setCustomSpacing(10, after: enterPill)
        hints.setCustomSpacing(10, after: switchParts[0])
        hints.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(hints)
        NSLayoutConstraint.activate([
            hints.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            hints.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])

        let separators = [searchTop - 1, footerHeight].map { Decoration(frame: NSRect(x: 0, y: $0, width: width, height: 1), fill: Theme.border) }
        let outline = Decoration(frame: bounds, border: Theme.border)

        let previewFrame = NSRect(x: listWidthWithPreview + 1, y: footerHeight, width: width - listWidthWithPreview - 1,
                                  height: searchTop - 1 - footerHeight)
        previewDivider.frame = NSRect(x: listWidthWithPreview, y: footerHeight, width: 1, height: previewFrame.height)
        previewScroll.frame = previewFrame
        previewScroll.drawsBackground = false
        previewScroll.scrollerStyle = .overlay
        previewText.isEditable = false
        previewText.isSelectable = false
        previewText.drawsBackground = false
        previewText.textContainerInset = NSSize(width: 14, height: 14)
        previewImage.frame = previewFrame.insetBy(dx: 20, dy: 20)
        previewImage.imageScaling = .scaleProportionallyDown

        [searchIcon, field, header, scroll, emptyState, previewDivider, previewScroll, previewImage, footer, resultCount, outline]
            .forEach(background.addSubview)
        separators.forEach(background.addSubview)
    }

    private func divider() -> NSView {
        let line = Decoration(frame: .zero, fill: Theme.border)
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 14).isActive = true
        return line
    }
}

