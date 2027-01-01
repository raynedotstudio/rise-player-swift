import AppKit
import Combine
import ImageCaptureCore

/// A device: what it is, how full it is, and what is on it.
final class DevicePage: SongListPage {
    private struct Shelf { var media: [Entry] = []; var photos: [String] = []; var audio: Int64 = 0; var video: Int64 = 0; var pictures: Int64 = 0 }
    private enum Showing: Int { case music, videos, photos }

    private let id: String
    private var shelf = Shelf()
    private var showing = Showing.music
    private var hardware: JSON = [:]
    private var isRead = false
    private var turn = 0
    private let heading = label("", 32, .semibold)
    private let about = label("", 13, .regular, .secondaryLabelColor)
    private let picture = NSImageView()
    private let storage = StorageBar()
    private let facts = stack(.horizontal, 28, [])
    private let kinds = NSSegmentedControl()
    private var copyIn: NSButton!
    private var copyOut: NSButton!
    private var camera: CameraReader?
    private var follow: Set<AnyCancellable> = []

    init(_ id: String) {
        self.id = id
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var findsIn: String? { device?.folder == nil ? nil : "Device" }
    private var device: Device? { Devices.shared.all.first { $0.id == id } }

    override func loadView() {
        guard let device else { return super.loadView() }
        picture.image = symbol(device.symbol, 54, .light)
        picture.contentTintColor = .secondaryLabelColor
        copyIn = commandButton("Add Files…", "plus", primary: true) { [weak self] in self?.chooseFiles() }
        copyOut = commandButton("Copy to Mac…", "square.and.arrow.down") { [weak self] in self?.fetch() }
        var buttons: [NSView] = device.folder == nil ? [copyOut] : device.takesFiles ? [copyIn, copyOut] : [copyOut]
        if device.folder != nil {
            weak var place: NSView?
            let more = commandButton("", "ellipsis") { [weak self] in if let place { self?.more.drop(from: place) } }
            place = more
            more.imagePosition = .imageOnly
            more.toolTip = "More"
            more.setAccessibilityLabel("More")
            buttons += [commandButton("Eject", "eject") { [weak self] in if let device = self?.device { Devices.shared.eject(device) } }, more]
        }
        kinds.trackingMode = .selectOne
        kinds.target = self
        kinds.action = #selector(choose)
        kinds.segmentCount = 3
        for (index, name) in ["Music", "Videos", "Photos"].enumerated() { kinds.setLabel(name, forSegment: index) }
        kinds.selectedSegment = 0
        kinds.setAccessibilityLabel("Kind of media")
        let words = stack(.vertical, 4, [heading, about, stack(.horizontal, 8, buttons)])
        words.setCustomSpacing(12, after: about)
        let holder = NSView()
        holder.add(picture, words, storage, facts, kinds)
        picture.size(56, 84)
        activate(picture.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 24), picture.centerYAnchor.constraint(equalTo: words.centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 14), words.topAnchor.constraint(equalTo: holder.topAnchor, constant: 4),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -24),
                 storage.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 28), storage.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -28),
                 storage.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 22), storage.heightAnchor.constraint(equalToConstant: device.folder == nil ? 0 : 58),
                 facts.leadingAnchor.constraint(equalTo: storage.leadingAnchor), facts.topAnchor.constraint(equalTo: storage.bottomAnchor, constant: 14),
                 facts.trailingAnchor.constraint(lessThanOrEqualTo: storage.trailingAnchor),
                 kinds.leadingAnchor.constraint(equalTo: storage.leadingAnchor), kinds.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -10))
        storage.isHidden = device.folder == nil
        kinds.isHidden = device.folder == nil
        setHeader(holder, height: device.folder == nil ? 200 : 310)
        super.loadView()
        table.makeMenu = { [weak self] in self?.menu() }
        // Around the list, so that files dropped anywhere here go to the device and not to the library.
        let list = view, area = DropArea()
        area.dropped = { [weak self] urls in if let device = self?.device { Devices.shared.copy(urls, to: device) } }
        area.takes = { [weak self] in self?.device?.takesFiles ?? false }
        area.add(list)
        list.fill(area)
        view = area
        NotificationCenter.default.publisher(for: .devicesChanged).receive(on: RunLoop.main).sink { [weak self] _ in self?.reload() }.store(in: &follow)
    }

    override func reload() {
        guard let device else { return }
        turn += 1
        let turn = turn
        heading.stringValue = device.name
        about.stringValue = [device.kindName, device.maker].filter { !$0.isEmpty && $0 != device.name }.joined(separator: " · ")
        present()
        Task {
            let read = try? await away { Self.read(device) }
            guard turn == self.turn, let read else { return }
            isRead = true
            (shelf, hardware) = read
            if let name = hardware["deviceName"] as? String, !name.isEmpty { heading.stringValue = name }
            if let type = hardware["deviceType"] as? String, !type.isEmpty { about.stringValue = [type, hardware["generation"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }
            storage.show(device.folder, audio: shelf.audio, video: shelf.video, photos: shelf.pictures)
            showFacts(device)
            present()
        }
        if device.folder == nil, camera == nil {
            // Asks the Mac's own image capture, and only while this page is open.
            camera = CameraReader(device) { [weak self] in self?.present() }
        }
    }

    private nonisolated static func read(_ device: Device) -> (Shelf, JSON) {
        var shelf = Shelf()
        var clues: JSON = ["name": device.name, "model": device.model, "usbProduct": device.hardwareId, "serial": device.serial]
        var asked: JSON = [:]
        if let folder = device.folder {
            clues["rootPath"] = folder
            let found = askCore("devices.library", ["path": folder]) as? JSON ?? [:]
            let number = { (name: String) in (found[name] as? NSNumber)?.int64Value ?? 0 }
            shelf.media = (found["media"] as? [JSON] ?? []).map { one in
                Entry(title: one["title"] as? String ?? "", album: "", artist: one["subtitle"] as? String ?? "", genre: "", year: 0, trackNumber: 0, trackCount: 0, createdMs: 0, modifiedMs: 0,
                      durationMs: (one["durationMs"] as? NSNumber)?.int64Value ?? 0, rating: nil, fileName: "", paths: [one["path"] as? String ?? ""], isVideo: one["category"] as? String != "music")
            }
            shelf.photos = (found["photos"] as? [JSON] ?? []).compactMap { $0["path"] as? String }
            (shelf.audio, shelf.video, shelf.pictures) = (number("audioBytes"), number("videoBytes"), number("photoBytes"))
        } else if let udid = device.udid {
            asked = askCore("devices.ask", ["udid": udid]) as? JSON ?? [:]
            clues["udid"] = udid
            clues["model"] = asked["productType"] ?? device.model
            clues["firmware"] = asked["productVersion"]
            clues["colour"] = asked["deviceColor"]
        }
        guard device.kind == .appleDevice || device.isIpod else { return (shelf, asked) }
        let known = askCore("devices.identify", ["clues": clues]) as? JSON ?? [:]
        return (shelf, known.merging(asked) { a, _ in a })
    }

    private func showFacts(_ device: Device) {
        facts.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let text = { [hardware] (name: String) in hardware[name] as? String ?? "" }
        let all = [("Model", device.isIpod || device.kind == .appleDevice ? text("modelNumber") : device.model == device.name ? "" : device.model), ("Colour", text("color")),
                   ("Software version", text("softwareVersion")), ("Serial number", text("serialNumber").isEmpty ? device.serial : text("serialNumber")), ("Location", device.folder ?? "")]
        for (name, value) in all where !value.isEmpty {
            let words = label(value, 12)
            words.isSelectable = true
            if name == "Location" {
                // The one that can be long gives way to the others.
                words.lineBreakMode = .byTruncatingMiddle
                words.toolTip = value
            } else {
                words.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            }
            let heading = label(name, 11, .regular, .secondaryLabelColor)
            heading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            facts.addArrangedSubview(stack(.vertical, 1, [heading, words]))
        }
    }

    @objc private func choose() {
        showing = Showing(rawValue: kinds.selectedSegment) ?? .music
        present()
    }

    private var photos: [Entry] {
        shelf.photos.map { path in
            Entry(title: (path as NSString).lastPathComponent, album: "", artist: "", genre: "", year: 0, trackNumber: 0, trackCount: 0, createdMs: 0, modifiedMs: 0, durationMs: 0, rating: nil, fileName: "", paths: [path], isVideo: false)
        }
    }

    private func present() {
        guard let device else { return }
        if device.folder == nil {
            let count = camera?.count ?? 0
            copyOut.isEnabled = count > 0
            let words = camera?.state ?? "Looking for photos and videos…"
            return show([], empty: EmptyView(count > 0 ? "photo.on.rectangle" : device.symbol, count > 0 ? Format.count(count, "item") : "No photos or videos yet", words))
        }
        let list = showing == .photos ? photos : shelf.media.filter { $0.isVideo == (showing == .videos) }
        copyOut.isEnabled = !list.isEmpty
        let name = ["music", "videos", "photos"][showing.rawValue]
        show(list, empty: isRead ? EmptyView(device.symbol, "No \(name) on this device", device.takesFiles ? "Drop files here to copy them to “\(device.name)”." : "")
            : EmptyView(device.symbol, "Reading “\(device.name)”", "What is on it appears here in a moment."))
    }

    /// Pictures open in their own app.
    override func play(from index: Int) {
        if showing == .photos { NSWorkspace.shared.open(URL(fileURLWithPath: paths[index])) } else { super.play(from: index) }
    }

    private func menu() -> NSMenu? {
        guard let row = index(table.clickedRow) else { return nil }
        let chosen = (selected.contains(row) ? selected : [row]).map { songs[$0] }
        let paths = chosen.compactMap(\.paths.first)
        var items: [NSMenuItem] = showing == .photos ? [ActionItem("Open", "photo") { paths.forEach { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) } }] : [
            ActionItem("Play", Icon.play) { [weak self] in chosen.count == 1 ? self?.play(from: row) : Player.shared.play(paths) },
            ActionItem("Play Next", Icon.playNext) { Player.shared.enqueue(paths, next: true) },
            submenu("Add To", Icon.addTo, Actions.addToMenu(paths)), .separator(), ActionItem("Get Info", Icon.info) { InfoWindow.show(paths) },
        ]
        items += [.separator(), ActionItem("Copy to Mac…", Icon.toMac) { [weak self] in self?.fetch(chosen) },
                  ActionItem("Show in Finder", Icon.finder) { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }]
        return .brief(items)
    }

    private var more: NSMenu {
        guard let device, let folder = device.folder else { return NSMenu() }
        let rename = ActionItem("Rename…", Icon.edit) { Devices.shared.rename(device) }
        rename.isEnabled = !device.isReadOnly
        return .brief([rename, ActionItem("Show in Finder", Icon.finder) { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }])
    }

    private func chooseFiles() {
        guard let device, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Copy"
        panel.beginSheetModal(for: window) { if $0 == .OK { Devices.shared.copy(panel.urls, to: device) } }
    }

    /// Without a choice, what is selected or else all of the list.
    private func fetch(_ chosen: [Entry]? = nil) {
        guard let device, let window = view.window else { return }
        let picked = selected.map { songs[$0] }
        let list = chosen ?? (picked.isEmpty ? songs : picked)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        let isPictures = device.folder == nil || showing == .photos
        panel.directoryURL = FileManager.default.urls(for: isPictures ? .picturesDirectory : showing == .videos ? .moviesDirectory : .musicDirectory, in: .userDomainMask).first
        panel.prompt = "Copy"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            if device.folder == nil { self?.camera?.copy(to: url) } else { Devices.shared.fetch(list, from: device, into: url.path) }
        }
    }
}

/// How much of a device is taken, and by what.
final class StorageBar: NSView {
    private struct Part { var name: String; var bytes: Int64; var colour: NSColor }
    private var parts: [Part] = []
    private let words = label("", 12, .medium)
    private let names = stack(.horizontal, 16, [])
    private var bar = NSRect.zero

    init() {
        super.init(frame: .zero)
        add(words, names)
        activate(words.topAnchor.constraint(equalTo: topAnchor), words.leadingAnchor.constraint(equalTo: leadingAnchor), words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                 names.bottomAnchor.constraint(equalTo: bottomAnchor), names.leadingAnchor.constraint(equalTo: leadingAnchor), names.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Storage")
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ folder: String?, audio: Int64, video: Int64, photos: Int64) {
        guard let folder, let facts = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = facts.volumeTotalCapacity.map(Int64.init), let free = facts.volumeAvailableCapacity.map(Int64.init) else { return }
        let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        words.stringValue = "\(size(free)) available of \(size(total))"
        let other = max(0, total - free - audio - video - photos)
        parts = [Part(name: "Audio", bytes: audio, colour: .systemPink), Part(name: "Video", bytes: video, colour: .systemPurple), Part(name: "Photos", bytes: photos, colour: .systemOrange),
                 Part(name: "Other", bytes: other, colour: .systemGray), Part(name: "Free", bytes: free, colour: .quaternaryLabelColor)].filter { $0.bytes > 0 }
        names.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for part in parts {
            let dot = FillView(part.colour, corners: 4)
            dot.size(8, 8)
            names.addArrangedSubview(stack(.horizontal, 5, [dot, label("\(part.name) \(size(part.bytes))", 11, .regular, .secondaryLabelColor)]))
        }
        setAccessibilityValue(([words.stringValue] + parts.map { "\($0.name) \(size($0.bytes))" }).joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let total = parts.reduce(0) { $0 + $1.bytes }
        guard total > 0 else { return }
        let bar = NSRect(x: 0, y: bounds.midY - 4, width: bounds.width, height: 10)
        NSBezierPath(roundedRect: bar, xRadius: 5, yRadius: 5).addClip()
        var x = bar.minX
        for part in parts {
            // The smallest part can still be seen.
            let width = max(CGFloat(part.bytes) / CGFloat(total) * bar.width, 2)
            part.colour.setFill()
            NSRect(x: x, y: bar.minY, width: width, height: bar.height).fill()
            x += width
        }
    }
}

/// Takes the files that are dropped on it, and shows that it would.
final class DropArea: NSView {
    var dropped: ([URL]) -> Void = { _ in }
    var takes: () -> Bool = { true }
    private let edge = FillView()

    init() {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func aim(_ on: Bool) {
        edge.removeFromSuperview()
        guard on else { return }
        add(edge)
        edge.fill(self, 4)
        edge.layer?.borderWidth = 3
        edge.layer?.borderColor = NSColor.controlAccentColor.cgColor
        edge.corners = 12
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // What comes from this very list is there already.
        if let table = sender.draggingSource as? NSView, table.isDescendant(of: self) { return [] }
        guard takes(), !urls(sender).isEmpty else { return [] }
        aim(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { aim(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { aim(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropped(urls(sender))
        return true
    }
}

/// The photos and videos of a phone or camera that is no drive, through the Mac's image capture.
@MainActor
final class CameraReader: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate {
    private let browser = ICDeviceBrowser()
    private let device: Device
    private let changed: () -> Void
    private var camera: ICCameraDevice?
    private var files: [ICCameraFile] = []
    private(set) var state = "Looking for photos and videos…"
    private var job: Activity.Job?
    private var left: [ICCameraFile] = []
    private var target: URL?
    private var total = 0
    private var failed = 0
    var count: Int { files.count }

    init(_ device: Device, changed: @escaping () -> Void) {
        self.device = device
        self.changed = changed
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    /// The page keeps it, so it ends with the page, unless it still copies.
    deinit { browser.stop() }

    private func tell(_ words: String) {
        state = words
        changed()
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd found: ICDevice, moreComing: Bool) {
        MainActor.assumeIsolated {
            let digits = { (text: String?) in (text ?? "").filter(\.isHexDigit).lowercased() }
            guard camera == nil, let found = found as? ICCameraDevice, digits(found.serialNumberString) == digits(device.serial) || found.name == device.name else { return }
            camera = found
            found.delegate = self
            found.requestOpenSession()
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {}
    nonisolated func didRemove(_ device: ICDevice) {}

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        let words = error?.localizedDescription
        MainActor.assumeIsolated { if let words { tell(words) } }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        MainActor.assumeIsolated {
            files = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
            tell(files.isEmpty ? "There are none on this device." : "Copy them to your Mac to look at them.")
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { MainActor.assumeIsolated { tell("Looking for photos and videos…") } }
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        MainActor.assumeIsolated { tell("Unlock it, and tell it to trust this Mac.") }
    }

    func copy(to folder: URL) {
        guard job == nil, !files.isEmpty else { return }
        left = files
        total = files.count
        failed = 0
        target = folder
        job = Activity.shared.start("Copying from “\(device.name)”", symbol: device.symbol)
        next()
    }

    private func next() {
        guard let job, let camera, let target else { return }
        guard !job.isStopped, !left.isEmpty else {
            self.job = nil
            if job.isStopped { job.finish("Cancelled") } else if failed > 0 { job.fail("\(failed) of \(total) files could not be copied.") } else { job.finish("\(Format.count(total, "file")) copied", reveal: [target.path]) }
            return
        }
        let file = left.removeFirst()
        job.tell("\(total - left.count) of \(total): \(file.name ?? "")", Double(total - left.count - 1) / Double(total) * 100)
        camera.requestDownloadFile(file, options: [.downloadsDirectoryURL: target], downloadDelegate: self, didDownloadSelector: #selector(didDownloadFile(_:error:options:contextInfo:)), contextInfo: nil)
    }

    nonisolated func didDownloadFile(_ file: ICCameraFile, error: Error?, options: [String: Any] = [:], contextInfo: UnsafeMutableRawPointer?) {
        let isBad = error != nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if isBad { self.failed += 1 }
                self.next()
            }
        }
    }
}
