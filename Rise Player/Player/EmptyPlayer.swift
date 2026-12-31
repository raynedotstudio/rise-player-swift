import AppKit

/// The player while there is nothing in it, for those who open the app to play a file and not to look through a library.
final class EmptyPlayer: NSView {
    init(library: @escaping () -> Void) {
        super.init(frame: .zero)
        let picture = NSImageView(image: NSApp.applicationIconImage)
        picture.size(96, 96)
        let open = ActionButton(title: "Open…", image: nil) { Actions.open() }
        let address = ActionButton(title: "Open Address…", image: nil) { Actions.openAddress() }
        let hub = ActionButton(title: "Go to Library", image: nil, handler: library)
        for button in [open, address, hub] {
            button.bezelStyle = .push
            button.controlSize = .large
        }
        open.keyEquivalent = "\r"
        let title = label("Nothing Playing", 24, .semibold)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        let words = label("Drop music or videos here, or open them.", 13, .regular, .secondaryLabelColor)
        let column = stack(.vertical, 10, [picture, title, words, stack(.horizontal, 10, [hub, address, open])])
        column.alignment = .centerX
        column.setCustomSpacing(20, after: words)
        add(column)
        activate(column.centerXAnchor.constraint(equalTo: centerXAnchor), column.centerYAnchor.constraint(equalTo: centerYAnchor))
    }

    required init?(coder: NSCoder) { fatalError() }
}
