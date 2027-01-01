import AppKit

/// What stands under the songs of an album: when it came out, how long it is and whose it is. Where the library has only some
/// of its songs, a button goes to all of them.
final class AlbumCredits: NSView {
    private(set) var height: CGFloat = 0
    let lines: [String]
    private(set) var button: NSButton?
    var isEmpty: Bool { lines.isEmpty && button == nil }

    init(_ lines: [String], width: CGFloat, whole: (() -> Void)? = nil) {
        self.lines = lines
        super.init(frame: .zero)
        var y: CGFloat = lines.isEmpty ? 0 : 14
        let room = max(width - 56, 240)
        for line in lines {
            let words = label(line, 12, .regular, .secondaryLabelColor)
            words.maximumNumberOfLines = 3
            words.lineBreakMode = .byWordWrapping
            words.cell?.truncatesLastVisibleLine = true
            words.isSelectable = true
            let tall = min(ceil(words.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 200)).height ?? 16), 48)
            add(words)
            activate(words.topAnchor.constraint(equalTo: topAnchor, constant: y), words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
                     words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28), words.heightAnchor.constraint(equalToConstant: tall))
            words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            y += tall + 3
        }
        if let whole {
            y += 13
            let edge = NSBox()
            edge.boxType = .separator
            let made = ActionButton(title: "Show Complete Album", image: symbol("chevron.forward", 11, .semibold), handler: whole)
            made.isBordered = false
            made.imagePosition = .imageTrailing
            made.imageHugsTitle = true
            made.font = Typeface.font(13, .medium)
            made.contentTintColor = Theme.accentForWords
            made.setAccessibilityLabel("Show Complete Album")
            button = made
            add(edge, made)
            activate(edge.topAnchor.constraint(equalTo: topAnchor, constant: y), edge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28), edge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
                     made.topAnchor.constraint(equalTo: edge.bottomAnchor, constant: 10), made.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28), made.heightAnchor.constraint(equalToConstant: 24))
            y += 45
        }
        height = y == 0 ? 0 : y + 12
    }

    required init?(coder: NSCoder) { fatalError() }
}
