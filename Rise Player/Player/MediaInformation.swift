import AppKit
import Combine

/// What the file is made of.
final class MediaInformation: NSViewController {
    static let window = ToolWindow("Media Information", size: NSSize(width: 420, height: 480), least: NSSize(width: 340, height: 260)) { MediaInformation() }
    static func show() { window.show() }

    private let column = stack(.vertical, 6, [])
    private var text = ""
    private var follow: Set<AnyCancellable> = []

    override func loadView() {
        view = NSView()
        let inside = FlippedView()
        inside.add(column)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = inside
        inside.translatesAutoresizingMaskIntoConstraints = false
        let copy = ActionButton(title: "Copy", image: nil) { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(self?.text ?? "", forType: .string)
        }
        copy.bezelStyle = .push
        view.add(scroll, copy)
        activate(scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 scroll.bottomAnchor.constraint(equalTo: copy.topAnchor, constant: -10), copy.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), copy.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
                 inside.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), inside.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), inside.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                 column.topAnchor.constraint(equalTo: inside.topAnchor, constant: 16), column.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 18), column.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -18),
                 column.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -16))
        Player.shared.$now.map { $0?.path }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.look() }.store(in: &follow)
    }

    private func look() {
        guard let now = Player.shared.now else { return show([("Nothing is playing", [])]) }
        show([(now.title, [("Where", now.path)])])
        guard !now.path.contains("://") else { return }
        Task { [weak self] in
            let found = await Task.detached { (try? Core.call("media.inspect", ["library": Engine.libraryPath ?? "", "path": now.path])).flatMap(Core.object) as? JSON }.value
            guard Player.shared.now?.path == now.path, let found else { return }
            self?.show(Self.parts(of: found, now))
        }
    }

    private static func parts(of found: JSON, _ now: NowPlaying) -> [(String, [(String, String)])] {
        let words = { (from: JSON, key: String) -> String? in
            guard let value = from[key], !(value is NSNull) else { return nil }
            if let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() { return flag.boolValue ? "Yes" : nil }
            let text = (value as? NSNumber).map { NumberFormatter.localizedString(from: $0, number: .none) } ?? "\(value)"
            return text.isEmpty || text == "0" ? nil : text.prefix(1).uppercased() + text.dropFirst()
        }
        let rows = { (from: JSON, keys: [(String, String, String)]) in keys.compactMap { title, key, unit in words(from, key).map { (title, $0 + unit) } } }
        let size = (try? FileManager.default.attributesOfItem(atPath: now.path))?[.size] as? Int64
        var general = [("Where", now.path)]
        if let size { general.append(("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file))) }
        if let length = found["durationMs"] as? NSNumber { general.append(("Length", Format.time(length.int64Value))) }
        general += rows(found, [("Container", "container", ""), ("Encoder", "encoder", ""), ("Created", "created", ""), ("Projection", "projection", ""), ("3D", "is3d", "")])
        if let chapters = found["chapters"] as? [Any], !chapters.isEmpty { general.append(("Chapters", "\(chapters.count)")) }
        var parts = [(now.title, general)]
        let tracks = { (key: String) in found[key] as? [JSON] ?? [] }
        let named = { (title: String, index: Int, count: Int) in count > 1 ? "\(title) \(index + 1)" : title }
        for (index, track) in tracks("video").enumerated() {
            var about = rows(track, [("Codec", "codec", "")])
            if let width = words(track, "width"), let height = words(track, "height") { about.append(("Resolution", "\(width) × \(height)")) }
            if let rate = (track["framesPerSecond"] as? NSNumber)?.doubleValue, rate > 0 { about.append(("Frame rate", "\(rate.formatted(.number.precision(.fractionLength(0 ... 3)))) per second")) }
            about += rows(track, [("Aspect ratio", "aspect", ""), ("Bit rate", "kbps", " kbps"), ("Bit depth", "bitDepth", " bit"), ("Chroma", "chroma", ""), ("Dynamic range", "range", ""), ("Primaries", "primaries", ""), ("Transfer", "transfer", ""), ("Matrix", "matrix", ""), ("Levels", "levels", ""), ("Rotation", "rotation", "°")])
            parts.append((named("Video", index, tracks("video").count), about))
        }
        for (index, track) in tracks("audio").enumerated() {
            parts.append((named("Audio", index, tracks("audio").count), rows(track, [("Title", "title", ""), ("Language", "language", ""), ("Codec", "codec", ""), ("Profile", "profile", ""), ("Channels", "layout", ""), ("Sample rate", "sampleRate", " Hz"), ("Bit rate", "kbps", " kbps"), ("Default", "isDefault", "")])))
        }
        for (index, track) in tracks("subtitles").enumerated() {
            parts.append((named("Subtitles", index, tracks("subtitles").count), rows(track, [("Title", "title", ""), ("Language", "language", ""), ("Codec", "codec", ""), ("Forced", "isForced", ""), ("For the hard of hearing", "isForDeaf", "")])))
        }
        return parts
    }

    private func show(_ parts: [(String, [(String, String)])]) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (title, rows) in parts {
            let heading = label(title, 13, .semibold)
            heading.lineBreakMode = .byWordWrapping
            heading.maximumNumberOfLines = 3
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(18, after: last) }
            column.addArrangedSubview(heading)
            for (name, value) in rows {
                let key = label(name, 12, .regular, .secondaryLabelColor), words = NSTextField(wrappingLabelWithString: value)
                words.font = Typeface.font(12)
                words.isSelectable = true
                words.lineBreakMode = .byCharWrapping
                words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                key.size(120, nil)
                let row = stack(.horizontal, 10, [key, words])
                row.alignment = .firstBaseline
                column.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
        }
        text = parts.map { title, rows in ([title] + rows.map { "\($0.0): \($0.1)" }).joined(separator: "\n") }.joined(separator: "\n\n")
    }

    var said: String { text }
}
