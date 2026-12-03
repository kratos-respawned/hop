import AppKit

func label(_ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = Theme.text) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = Theme.font(size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

// NSTextField cells draw a JetBrains Mono placeholder higher than the field editor sets the typed text.
func placeholderAttributes(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
    [.font: Theme.font(size), .foregroundColor: Theme.muted, .baselineOffset: -(size * 0.24).rounded()]
}

final class Decoration: NSView {
    private let fill: NSColor, border: NSColor

    init(frame: NSRect, fill: NSColor = .clear, border: NSColor = .clear) {
        self.fill = fill
        self.border = border
        super.init(frame: frame)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = frame == .zero ? false : true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border.cgColor
        layer?.borderWidth = border == .clear ? 0 : 1
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class Pill: NSView {
    let text = label(11, .regular, Theme.muted)

    init(_ string: String) {
        super.init(frame: .zero)
        wantsLayer = true
        text.stringValue = string
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.surface.cgColor
        layer?.borderColor = Theme.border.cgColor
        layer?.borderWidth = 1
    }
}

final class Row: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("row")

    init() {
        super.init(frame: .zero)
        identifier = Row.id
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isEmphasized: Bool { get { false } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 8, dy: 1)
        Theme.hover.setFill()
        box.fill()
        Theme.accent.setFill()
        NSRect(x: box.minX, y: box.minY, width: 2, height: box.height).fill()
    }
}

final class Cell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("cell")
    private let icon = NSImageView()
    private let title = label(13)
    private let subtitle = label(12, .regular, Theme.muted)
    private let badge = Pill("")
    private let shortcut = label(11, .regular, Theme.muted)

    init() {
        super.init(frame: .zero)
        identifier = Cell.id
        shortcut.isHidden = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = Theme.muted
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        title.setContentCompressionResistancePriority(.init(251), for: .horizontal)
        subtitle.setContentHuggingPriority(.init(1), for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.init(250), for: .horizontal)

        let row = NSStackView(views: [icon, title, subtitle, badge, shortcut])
        row.distribution = .fill
        row.spacing = 12
        row.setCustomSpacing(8, after: title)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ item: Item) {
        title.stringValue = item.title
        subtitle.stringValue = item.subtitle
        badge.text.stringValue = item.badge
        badge.isHidden = item.badge.isEmpty
        icon.image = item.icon()
        showShortcut(nil)
    }

    func showShortcut(_ number: Int?) {
        shortcut.stringValue = number.map { "⌘\($0)" } ?? ""
        shortcut.isHidden = number == nil
    }
}

final class SectionHeader: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("section")
    private let title = label(10, .bold, Theme.muted)

    init() {
        super.init(frame: .zero)
        identifier = SectionHeader.id
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String) {
        title.stringValue = text.uppercased()
    }
}
