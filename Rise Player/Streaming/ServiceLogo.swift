import AppKit

/// The services' own logos, by the names the core has for them.
@MainActor
enum ServiceLogo {
    private static let files = ["appleMusic": "applemusic", "spotify": "spotify", "youTubeMusic": "ytmusic", "deezer": "deezer"]
    private static var kept: [String: NSImage] = [:]

    static func image(_ service: String, _ side: CGFloat = 16) -> NSImage? {
        let name = "\(service) \(side)"
        if let known = kept[name] { return known }
        guard let file = files[service], let logo = Bundle.main.url(forResource: file, withExtension: "png").flatMap(NSImage.init(contentsOf:)) else { return nil }
        logo.size = NSSize(width: side, height: side)
        // Apple Music's is white, so without a line around it, it is lost on a white page.
        let made = service != "appleMusic" ? logo : NSImage(size: logo.size, flipped: false) { bounds in
            logo.draw(in: bounds)
            NSColor.black.withAlphaComponent(0.16).setStroke()
            let line = max(0.5, side / 64), edge = bounds.insetBy(dx: side * 0.01 + line / 2, dy: side * 0.02 + line / 2)
            let shape = NSBezierPath(roundedRect: edge, xRadius: side * 0.23, yRadius: side * 0.23)
            shape.lineWidth = line
            shape.stroke()
            return true
        }
        kept[name] = made
        return made
    }

    /// Several side by side, for one button or an empty page.
    static func image(_ services: [Service], _ side: CGFloat = 16) -> NSImage? {
        let logos = services.compactMap { image($0.rawValue, side) }
        guard logos.count > 1 else { return logos.first }
        let step = side * 1.2
        return NSImage(size: NSSize(width: step * CGFloat(logos.count - 1) + side, height: side), flipped: false) { _ in
            for (place, logo) in logos.enumerated() { logo.draw(in: NSRect(x: CGFloat(place) * step, y: 0, width: side, height: side)) }
            return true
        }
    }
}

extension ActionItem {
    /// With a service's logo before its words.
    @MainActor
    func logo(_ service: String) -> Self {
        image = ServiceLogo.image(service)
        return self
    }
}
