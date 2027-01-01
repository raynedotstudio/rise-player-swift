import AppKit

/// The words of a video, in the listener's own style. mpv only draws subtitles that are pictures.
final class SubtitleView: NSView {
    private let words = NSTextField(wrappingLabelWithString: "")
    /// The same words under them, larger all around. An outline drawn with the letters would eat into them, and show
    /// where the strokes of a letter overlap.
    private let outline = OutlineLabel(wrappingLabelWithString: "")
    private let plate = FillView()
    var bottom: NSLayoutConstraint!
    private var lines: [String] = []
    private var height: CGFloat = 720
    private var lifted: CGFloat = 0
    private var insets: [NSLayoutConstraint] = []

    init() {
        super.init(frame: .zero)
        add(plate, outline, words)
        plate.fill(self)
        for label in [words, outline] { label.isSelectable = false }
        outline.setAccessibilityElement(false)
        insets = [words.leadingAnchor.constraint(equalTo: leadingAnchor), words.trailingAnchor.constraint(equalTo: trailingAnchor),
                  words.topAnchor.constraint(equalTo: topAnchor), words.bottomAnchor.constraint(equalTo: bottomAnchor)]
        NSLayoutConstraint.activate(insets)
        outline.fill(words)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ lines: [String]) {
        self.lines = lines
        restyle()
    }

    func fit(_ height: CGFloat) {
        guard height > 0, height != self.height else { return }
        self.height = height
        restyle()
    }

    private var turn = 0
    func lift(_ by: CGFloat, animated: Bool = false, after: TimeInterval = 0) {
        turn += 1
        let turn = turn
        guard animated, window != nil, lifted != by else {
            lifted = by
            return place()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self, self.turn == turn else { return }
            lifted = by
            Motion.run(0.2, { self.place(animated: true) })
        }
    }

    private func place(animated: Bool = false) {
        // Sizes are for a picture of 1080 lines.
        let margin = CGFloat(Settings.shared.int("Subtitle.BottomMargin")) * height / 1080 + 12
        let wanted = -max(margin, lifted)
        if animated { bottom?.animator().constant = wanted } else { bottom?.constant = wanted }
    }

    func restyle() {
        let settings = Settings.shared
        let scale = height / 1080
        let size = max(CGFloat(settings.int("Subtitle.FontSize")) * scale, 13)
        let family = settings.string("Subtitle.FontFamily")
        var style: [NSAttributedString.Key: Any] = [
            .font: NSFontManager.shared.font(withFamily: family, traits: [], weight: 6, size: size) ?? .systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor(hex: settings.string("Subtitle.TextColour")) ?? .white,
        ]
        let depth = CGFloat(settings.int("Subtitle.ShadowDepth"))
        if !settings.bool("Subtitle.Outline"), depth > 0 {
            // An outline takes the place of a shadow.
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.85)
            shadow.shadowOffset = NSSize(width: depth, height: -depth)
            shadow.shadowBlurRadius = CGFloat(settings.int("Subtitle.BlurRadius"))
            style[.shadow] = shadow
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        style[.paragraphStyle] = paragraph
        let text = lines.joined(separator: "\n")
        words.attributedStringValue = NSAttributedString(string: text, attributes: style)
        let thick = CGFloat(settings.int("Subtitle.OutlineSize"))
        outline.isHidden = !settings.bool("Subtitle.Outline") || thick == 0
        // Hidden or not, it has the same words, or it would squeeze those over it.
        if outline.isHidden { outline.attributedStringValue = words.attributedStringValue } else {
            // Half of a stroke is under the letter. Its width is a share of the size of the letters.
            style[.strokeWidth] = 200 * thick * scale / size
            style[.strokeColor] = NSColor(hex: settings.string("Subtitle.OutlineColour")) ?? .black
            outline.attributedStringValue = NSAttributedString(string: text, attributes: style)
        }
        alphaValue = lines.isEmpty ? 0 : 1
        let back = settings.bool("Subtitle.Background")
        plate.colour = back ? (NSColor(hex: settings.string("Subtitle.BackgroundColour")) ?? .black).withAlphaComponent(CGFloat(settings.int("Subtitle.BackgroundOpacity")) / 100) : nil
        plate.corners = CGFloat(settings.int("Subtitle.CornerRadius")) * max(scale, 0.7)
        let pad = CGFloat(settings.int("Subtitle.Padding")) * scale
        insets[0].constant = pad + 4
        insets[1].constant = -pad - 4
        insets[2].constant = pad / 2
        insets[3].constant = -pad / 2
        place()
    }
}

/// Draws its strokes with round corners, as sharp ones stick out of an M or a W.
private final class OutlineLabel: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.setLineJoin(.round)
        super.draw(dirtyRect)
    }
}
