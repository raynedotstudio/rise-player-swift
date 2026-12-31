import AppKit

/// The pictures of what has no file: those at an address, and those of the songs of a service.
enum OnlineArtwork {
    private static let most = 8 << 20
    private static let lock = NSLock()
    private static var told: [String: String] = [:]

    /// The picture a stream says it has.
    static func note(_ url: String, for path: String) { lock.withLock { told[path] = url } }

    static func has(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), path.contains(":") else { return false }
        return path.hasPrefix("https://") || path.hasPrefix("http://") || Service(path: path) != nil
    }

    /// `path` is a queue path, or the address of a picture itself.
    static func data(of path: String, pixels: Int) async -> Data? {
        guard Streaming.isOn else { return nil }
        let streaming = Streaming.shared
        if let url = lock.withLock({ told[path] }) { return await streaming.file("download", ["url": sized(url, pixels), "maxBytes": most]) }
        if isPicture(path) { return await streaming.file("download", ["url": sized(path, pixels), "maxBytes": most]) }
        if let ready = streaming.data("readyArtwork", ["path": path]), !ready.isEmpty { return ready }
        return await streaming.file("trackArtwork", ["path": path])
    }

    /// The services' own picture hosts. Any other address is that of a stream.
    static func isPicture(_ path: String) -> Bool {
        guard path.hasPrefix("http"), let url = URL(string: path.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")), let host = url.host else { return false }
        return ["mzstatic.com", "scdn.co", "spotifycdn.com", "ytimg.com", "ggpht.com", "googleusercontent.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func sized(_ url: String, _ pixels: Int) -> String {
        (try? Core.call("streaming.coverOfSize", ["url": url, "pixels": pixels])).flatMap(Core.object) as? String ?? url
    }
}

extension RiseMediaSource {
    var isOnline: Bool { stream || apple_music || spotify }
}

extension Artwork {
    /// The colour the core picks from a picture file, which is not a song with one in it.
    func accent(ofPicture file: String) async -> NSColor? {
        await Task.detached {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                  let number = (try? Core.call("colour.ofPlaying", body: data)).flatMap(Core.object) as? NSNumber else { return nil }
            return NSColor(rgb: number.intValue)
        }.value
    }
}
