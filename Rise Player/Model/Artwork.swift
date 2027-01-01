import AppKit
import ImageIO
import QuickLookThumbnailing

/// The covers of songs and the stills of videos, read once and kept small.
final class Artwork: @unchecked Sendable {
    static let shared = Artwork()
    private let pictures = Kept()
    private let lock = NSLock()
    private var without: Set<String> = []
    private var accents: [String: NSColor?] = [:]
    private let reading: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private init() {
        followPlan()
        NotificationCenter.default.addObserver(forName: .libraryChanged, object: nil, queue: nil) { _ in OnlineArtwork.forgetAddresses() }
        NotificationCenter.default.addObserver(forName: .settingChanged, object: "App.Performance", queue: .main) { _ in Artwork.shared.followPlan() }
    }

    private func followPlan() { pictures.most = Performance.plan.coverBytes }

    /// Those on the screen stay.
    func forgetPictures() { pictures.removeAll() }

    /// Few are kept while the listener is in another app, and as many as make scrolling smooth otherwise.
    func rest(_ isIt: Bool) { pictures.most = isIt ? min(Performance.plan.coverBytes, 12 << 20) : Performance.plan.coverBytes }

    /// Reads what will be in sight soon.
    func prepare(_ wanted: [(path: String, size: Size)]) {
        for one in wanted where ready(one.path, one.size) == nil { Task.detached(priority: .utility) { _ = await self.picture(for: one.path, one.size) } }
    }

    /// The covers are read again where they are shown next.
    func forgetAll() {
        pictures.forgetAll()
        forgetMissing()
    }

    /// How large it is shown: in a row, on a card, or as large as it gets.
    enum Size: Int, CaseIterable {
        case row = 128, card = 400, large = 1200
    }

    /// The songs of an album on a service have one picture, which is kept once.
    private func key(_ path: String, _ size: Size) -> String { "\(size.rawValue) \(OnlineArtwork.has(path) ? OnlineArtwork.address(of: path) ?? path : path)" }

    /// The picture if it is at hand, so that a list scrolls without a flash. A larger one does for a row, too.
    func ready(_ path: String, _ size: Size = .card) -> NSImage? { keptPicture(key(path, size)) ?? (size == .row ? keptPicture(key(path, .card)) : nil) }

    fileprivate func keptPicture(_ key: String) -> NSImage? { pictures[key] }
    fileprivate func keep(_ picture: NSImage, _ key: String) {
        pictures.add(picture, key)
    }

    func picture(for path: String, _ size: Size = .card) async -> NSImage? {
        let key = key(path, size), isLarge = size == .large
        if let known = ready(path, size) { return known }
        if let cover = Outside.shared.cover(of: path) { return cover }
        if lock.withLock({ without.contains(key) }) { return nil }
        let pixels = size.rawValue
        let found: NSImage?
        if OnlineArtwork.has(path) {
            found = isLarge ? await OnlineArtwork.data(of: path, pixels: pixels).flatMap { Self.shrink($0, to: pixels) } : await OnlineArtwork.small(path, pixels)
            // Not read because nobody waits for it any more, which does not say that there is none.
            if found == nil, Task.isCancelled { return nil }
        } else if path.contains("://") {
            return nil
        } else if Core.isVideo(path) {
            let kept = isLarge ? nil : PictureStore.file(for: path, video: true)
            if let picture = kept.flatMap({ PictureStore.read($0, pixels) }) {
                found = picture
            } else {
                // The one that is kept does for cards as well.
                let still = await still(path, max(pixels, Size.card.rawValue))
                if let kept, let still { PictureStore.write(still, to: kept) }
                found = size == .row ? kept.flatMap { PictureStore.read($0, pixels) } ?? still : still
            }
        } else {
            found = await onQueue {
                let kept = isLarge ? nil : PictureStore.file(for: path, video: false)
                if let picture = kept.flatMap({ PictureStore.read($0, pixels) }) { return picture }
                guard let data = Self.cover(path) else { return nil }
                if let kept, let card = Self.shrink(data, to: Size.card.rawValue) {
                    PictureStore.write(card, to: kept)
                    if size == .card { return card }
                }
                return Self.shrink(data, to: pixels)
            }
        }
        if let found {
            keep(found, key)
        } else {
            lock.withLock { _ = without.insert(key) }
        }
        return found
    }

    /// The file has another cover now.
    func forget(_ path: String) {
        lock.withLock {
            accents[path] = nil
            without.subtract(Size.allCases.map { key(path, $0) })
        }
        for size in Size.allCases { pictures.remove(key(path, size)) }
    }

    /// Files may have been given covers since.
    func forgetMissing() { lock.withLock { without = [] } }

    /// The colour the core picks from a cover.
    func accent(of path: String) async -> NSColor? {
        if let known = lock.withLock({ accents[path] }) { return known }
        let online = OnlineArtwork.has(path) ? await OnlineArtwork.data(of: path, pixels: 400) : nil
        let colour: NSColor? = await onQueue {
            guard !Core.isVideo(path), let cover = online ?? Self.cover(path),
                  let number = (try? Core.call("colour.ofPlaying", body: cover)).flatMap(Core.object) as? NSNumber
            else { return nil }
            return NSColor(rgb: number.intValue)
        }
        lock.withLock { accents[path] = .some(colour) }
        return colour
    }

    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { answer in reading.addOperation { answer.resume(returning: work()) } }
    }

    private static func cover(_ path: String) -> Data? {
        var tags = RiseBuffer(), art = RiseBuffer()
        if rise_media_read_tags(path, true, &tags, &art) == 0 {
            _ = Core.take(tags)
            let data = Core.take(art)
            if !data.isEmpty { return data }
        }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        for name in ["cover.jpg", "cover.png", "folder.jpg", "front.jpg"] {
            if let data = try? Data(contentsOf: folder.appendingPathComponent(name)) { return data }
        }
        return nil
    }

    static func shrink(_ data: Data, to pixels: Int) -> NSImage? { NSImage.shared(data, atMost: pixels) }

    private func still(_ path: String, _ pixels: Int) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: pixels, height: pixels),
                                                   scale: 1, representationTypes: .thumbnail)
        return (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage).flatMap(NSImage.shared)
    }
}

/// Small copies of covers and stills on the disk, for the kinds the listener has kept. They are where the core
/// looks when it clears them.
enum PictureStore {
    private static let folders: (covers: String, stills: String) = {
        // A test keeps its own, away from the listener's.
        if ProcessInfo.processInfo.environment["RISE_DATA_DIR"] == nil,
           let known = (try? Core.call("pictures.folders")).flatMap(Core.object) as? [String: String], let small = known["small"], let videos = known["videos"] {
            return (small, videos)
        }
        return (Folders.cache + "/artwork/small", Folders.cache + "/thumbnails")
    }()

    /// Where the picture of a file is kept. Another version of the file has another place.
    static func file(for path: String, video: Bool) -> String? {
        guard Settings.shared.bool(video ? "Library.Cache.VideoThumbnails" : "Library.Cache.AlbumArt"),
              let facts = try? FileManager.default.attributesOfItem(atPath: path), let changed = facts[.modificationDate] as? Date else { return nil }
        // FNV-1a, as Swift's own hashes are others each time the app starts.
        let hash = "\(path)|\(changed.timeIntervalSince1970)|\(facts[.size] ?? 0)".utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return (video ? folders.stills : folders.covers) + "/mac-" + String(hash, radix: 16) + ".jpg"
    }

    /// Where the picture at an address is kept.
    static func file(address: String) -> String? {
        guard Settings.shared.bool("Library.Cache.AlbumArt") else { return nil }
        let hash = address.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return folders.covers + "/" + online + String(hash, radix: 16) + ".jpg"
    }

    private static let online = "mac-net-"
    /// What the covers from the internet may take up on the disk, which is those of about a thousand albums.
    private static let most = 32 << 20

    static func write(_ data: Data, to file: String) {
        // What a service sends for a card is small. Anything else is made so.
        guard data.count < 160 << 10 else { return Artwork.shrink(data, to: Artwork.Size.card.rawValue).map { write($0, to: file) } ?? () }
        let url = URL(fileURLWithPath: file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Lets go of the oldest of those from the internet once there are too many.
    static func tidy() {
        DispatchQueue.global(qos: .background).async {
            let folder = URL(fileURLWithPath: folders.covers), keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []).filter { $0.lastPathComponent.hasPrefix(online) }
                .compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0.fileSize ?? 0, $0.contentModificationDate ?? .distantPast) } }.sorted { $0.2 > $1.2 }
            var total = 0
            for one in all {
                total += one.1
                if total > most { try? FileManager.default.removeItem(at: one.0) }
            }
        }
    }

    static func read(_ file: String, _ pixels: Int) -> NSImage? { NSImage.shared(file: file, atMost: pixels) }

    static func write(_ picture: NSImage, to file: String) {
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
        let url = URL(fileURLWithPath: file)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: Cards

extension Artwork {
    private static func key(_ item: GridItem) -> String? { item.picture ?? (item.collage.isEmpty ? item.art : "collage:" + item.collage.joined(separator: "|")) }

    func ready(_ item: GridItem, _ size: Size = .card) -> NSImage? {
        guard let key = Self.key(item) else { return nil }
        return ready(key, size)
    }

    /// What a card shows: a picture somebody chose, the covers of what is in it, or its own cover.
    func picture(for item: GridItem, _ size: Size = .card) async -> NSImage? {
        if let chosen = item.picture { return await file(chosen, size) }
        guard !item.collage.isEmpty else { return await item.art.asyncMap { await self.picture(for: $0, size) } ?? nil }
        return await collage(item.collage)
    }

    /// A picture file, which is not a song with one in it.
    func file(_ path: String, _ size: Size = .card) async -> NSImage? {
        let key = key(path, size)
        if let known = ready(path, size) { return known }
        let found = await Task.detached { NSImage.shared(file: path, atMost: size.rawValue) }.value
        if let found { keep(found, key) }
        return found
    }

    /// Four covers in a square, or the first when there are fewer that differ.
    func collage(_ paths: [String]) async -> NSImage? {
        let key = key("collage:" + paths.joined(separator: "|"), .card)
        if let known = keptPicture(key) { return known }
        var found: [NSImage] = []
        for path in paths where found.count < 4 {
            if let picture = await picture(for: path) { found.append(picture) }
        }
        guard found.count == 4 else {
            if let first = found.first { keep(first, key) }
            return found.first
        }
        let pictures = found
        let made = await Task.detached { () -> NSImage? in
            let side = 200
            return NSImage.shared(side * 2, side * 2) { context in
            for (place, picture) in pictures.enumerated() {
                guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                let square = CGRect(x: place % 2 * side, y: (1 - place / 2) * side, width: side, height: side)
                let scale = max(CGFloat(side) / CGFloat(image.width), CGFloat(side) / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                context.saveGState()
                context.clip(to: square)
                context.draw(image, in: CGRect(x: square.midX - size.width / 2, y: square.midY - size.height / 2, width: size.width, height: size.height))
                context.restoreGState()
            }
            }
        }.value
        if let made { keep(made, key) }
        return made
    }
}

private extension Optional {
    func asyncMap<T>(_ work: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await work(self)
    }
}

/// The pictures used last, up to so many bytes, and any other for as long as something shows it. `NSCache` goes far past its limit.
private final class Kept: @unchecked Sendable {
    private struct Item { var picture: NSImage; var bytes: Int; var used: UInt64 }
    private let lock = NSLock()
    private var items: [String: Item] = [:]
    private let shown = NSMapTable<NSString, NSImage>.strongToWeakObjects()
    private var total = 0
    private var clock: UInt64 = 0
    var most = 12 << 20 { didSet { lock.withLock { trim() } } }

    subscript(key: String) -> NSImage? {
        lock.withLock {
            clock += 1
            if items[key] != nil {
                items[key]!.used = clock
                return items[key]!.picture
            }
            return shown.object(forKey: key as NSString)
        }
    }

    func add(_ picture: NSImage, _ key: String) {
        lock.withLock {
            drop(key)
            clock += 1
            let bytes = Int(picture.size.width * picture.size.height * 4)
            items[key] = Item(picture: picture, bytes: bytes, used: clock)
            shown.setObject(picture, forKey: key as NSString)
            total += bytes
            trim()
        }
    }

    func remove(_ key: String) {
        lock.withLock {
            drop(key)
            shown.removeObject(forKey: key as NSString)
        }
    }

    func removeAll() {
        lock.withLock {
            items = [:]
            total = 0
        }
    }

    func forgetAll() {
        removeAll()
        lock.withLock { shown.removeAllObjects() }
    }

    private func drop(_ key: String) { if let old = items.removeValue(forKey: key) { total -= old.bytes } }

    /// Down to a little under the limit, so that not every picture that comes has another looked for.
    private func trim() {
        guard total > most else { return }
        for (key, _) in items.sorted(by: { $0.value.used < $1.value.used }) where total > most * 4 / 5 { drop(key) }
    }
}
