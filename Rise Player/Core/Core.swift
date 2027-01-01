import Foundation

/// Why a call into the core did not work.
struct CoreError: LocalizedError {
    let status: Int32
    let message: String

    var isCancelled: Bool { status == 9 }
    var errorDescription: String? { message.isEmpty ? "The player core failed (\(status))." : Self.plain.first { message.contains("(os error \($0.key))") }?.value ?? message }

    /// What the system calls the usual troubles with files, in words of our own.
    private static let plain = [1: "You aren't allowed to change this.", 2: "The file isn't there any more.", 13: "You aren't allowed to change this, or it is locked.", 28: "The disk is full.", 30: "This disk can only be read."]
}

typealias JSON = [String: Any]

/// The plain rules of calling the core's C interface: who frees what, and how failures are told.
enum Core {
    static func check(_ status: Int32) throws {
        guard status != 0 else { return }
        var buffer = RiseBuffer()
        _ = rise_last_error_message(&buffer)
        throw CoreError(status: status, message: String(decoding: take(buffer), as: UTF8.self))
    }

    /// Copies a buffer of the core's, and gives it back.
    static func take(_ buffer: RiseBuffer) -> Data {
        defer { rise_buffer_free(buffer) }
        guard let data = buffer.data, buffer.len > 0 else { return Data() }
        return Data(bytes: data, count: buffer.len)
    }

    static func data(_ call: (UnsafeMutablePointer<RiseBuffer>) -> Int32) throws -> Data {
        var buffer = RiseBuffer()
        try check(call(&buffer))
        return take(buffer)
    }

    static func text(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    static func object(_ data: Data) -> Any? {
        let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        return value is NSNull ? nil : value
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    /// One of the core's functions that need no handle.
    static func call(_ method: String, _ args: JSON = [:], body: Data = Data()) throws -> Data {
        try data { out in
            body.withUnsafeBytes { bytes in
                rise_call(method, text(args), bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, out)
            }
        }
    }

    static func source(of path: String) -> RiseMediaSource {
        var source = RiseMediaSource()
        _ = rise_media_source(path, &source)
        return source
    }

    static let formats: (media: Set<String>, video: Set<String>, subtitle: Set<String>, audio: Set<String>) = {
        let tables = (try? data { rise_media_format_tables($0) }).flatMap(object) as? [String: [String]] ?? [:]
        return (Set(tables["media"] ?? []), Set(tables["video"] ?? []), Set(tables["subtitle"] ?? []), Set(tables["audio"] ?? []))
    }()

    static func isMedia(_ url: URL) -> Bool { formats.media.contains("." + url.pathExtension.lowercased()) }
    static func isVideo(_ path: String) -> Bool {
        formats.video.contains("." + (path as NSString).pathExtension.lowercased())
    }
}

/// Where the app keeps its files. The core decides, but for `RISE_DATA_DIR`, which keeps a test away from
/// the listener's own library.
enum Folders {
    private static let known = (try? Core.call("folders.app")).flatMap(Core.object) as? [String: String] ?? [:]
    private static let override = ProcessInfo.processInfo.environment["RISE_DATA_DIR"]

    /// Whether this is a run with a library of its own.
    static var isAside: Bool { override != nil }

    static let state = folder("state")
    static let cache = override.map { $0 + "/cache" } ?? folder("cache")
    static let playlists = state + "/Playlists"

    private static func folder(_ name: String) -> String {
        override ?? known[name] ?? NSTemporaryDirectory() + "RiseMediaPlayer"
    }

    /// Where things go when their own folder can't be used. They are gone with the next start of the Mac.
    static func spare() -> String {
        let folder = NSTemporaryDirectory() + "RiseMediaPlayer-\(ProcessInfo.processInfo.processIdentifier)"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return folder
    }

    static func make() {
        for folder in [state, cache, playlists] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
    }
}
