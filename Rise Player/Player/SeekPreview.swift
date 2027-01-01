import AppKit
import ImageIO

/// The small picture over the seek bar of an online video, of the place the pointer is at. The video comes
/// with sheets of many such pictures, and a sheet is fetched once the pointer is at one of its places.
@MainActor
final class SeekPreview {
    private struct Sheets: Decodable { var width: Double; var height: Double; var columns: Int; var rows: Int; var intervalMs: Double; var sheets: [String] }

    private static let most = NSSize(width: 192, height: 144)
    /// Going to and fro near one place goes between these.
    private static let kept = 3

    private let view = NSView()
    private var path = ""
    private var known: Sheets?
    private var asked = Date.distantPast
    private var pictures: [(index: Int, image: CGImage)] = []
    private var fetching: [Int: Task<Void, Never>] = [:]
    private var wanted = 0

    init() {
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        view.layer?.contentsGravity = .resizeAspect
        view.setAccessibilityElement(false)
    }

    /// Over `bubble`, which has the time, in the middle of `x` of the window. Nothing where the video has no such pictures.
    func show(_ milliseconds: Double, at x: CGFloat, over bubble: NSView) {
        guard let sheets = sheets(), let host = bubble.window?.contentView else { return hide() }
        let perSheet = sheets.columns * sheets.rows
        wanted = min(max(Int(milliseconds / sheets.intervalMs), 0), sheets.sheets.count * perSheet - 1)
        let scale = min(Self.most.width / sheets.width, Self.most.height / sheets.height)
        let size = NSSize(width: (sheets.width * scale).rounded(), height: (sheets.height * scale).rounded())
        // Turned into the window's own places, whichever way up its content is.
        let time = bubble.convert(bubble.bounds, to: nil)
        let bottom = host.convert(NSPoint(x: x, y: time.maxY + 6), from: nil), top = host.convert(NSPoint(x: x, y: time.maxY + 6 + size.height), from: nil)
        guard host.bounds.contains(top), host.bounds.width > size.width + 16 else { return hide() }
        if view.superview !== host { host.addSubview(view) }
        view.frame = NSRect(x: min(max(top.x - size.width / 2, 8), host.bounds.width - size.width - 8), y: min(top.y, bottom.y), width: size.width, height: size.height)
        view.isHidden = false
        paint(sheets)
    }

    func hide() { view.removeFromSuperview() }

    private func sheets() -> Sheets? {
        guard let now = Player.shared.now, now.isVideo, now.path.contains("://") else { return nil }
        if now.path != path {
            path = now.path
            known = nil
            asked = .distantPast
            pictures = []
            view.layer?.contents = nil
            fetching.values.forEach { $0.cancel() }
            fetching = [:]
        }
        // They are known a moment after the video starts, and asking at every step of the pointer is too much.
        if known == nil, Date().timeIntervalSince(asked) > 1 {
            asked = Date()
            if let preview = Self.offered(),
               let found = (try? JSONSerialization.data(withJSONObject: preview)).flatMap({ try? JSONDecoder().decode(Sheets.self, from: $0) }),
               found.width > 0, found.height > 0, found.columns > 0, found.rows > 0, found.intervalMs > 0, !found.sheets.isEmpty { known = found }
        }
        return known
    }

    #if DEBUG
    /// For checks: as if the video came with this.
    static var pretend: JSON?
    #endif

    private static func offered() -> JSON? {
        #if DEBUG
        if let pretend { return pretend }
        #endif
        return (Player.shared.engine?.call("online") as? JSON)?["preview"] as? JSON
    }

    private func paint(_ sheets: Sheets) {
        let perSheet = sheets.columns * sheets.rows, index = wanted / perSheet, cell = wanted % perSheet
        guard let place = pictures.firstIndex(where: { $0.index == index }) else {
            view.layer?.contents = nil
            return fetch(index, sheets)
        }
        let sheet = pictures.remove(at: place)
        pictures.append(sheet)
        let part = CGRect(x: Double(cell % sheets.columns) * sheets.width, y: Double(cell / sheets.columns) * sheets.height, width: sheets.width, height: sheets.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The last sheet is often shorter.
        view.layer?.contents = sheet.image.cropping(to: part)
        CATransaction.commit()
    }

    private func fetch(_ index: Int, _ sheets: Sheets) {
        guard fetching[index] == nil, let url = URL(string: sheets.sheets[index]) else { return }
        let path = path
        fetching[index] = Task { [weak self] in
            let data = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15)).0
            let image = await Task.detached { data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) } }.value
            guard let self, self.path == path else { return }
            // One that failed may be asked for again, but not at once.
            if image == nil { try? await Task.sleep(for: .seconds(2)) }
            guard self.path == path else { return }
            fetching[index] = nil
            guard let image else { return }
            pictures.append((index, image))
            if pictures.count > Self.kept { pictures.removeFirst() }
            if view.superview != nil, wanted / (sheets.columns * sheets.rows) == index { paint(sheets) }
        }
    }
}
