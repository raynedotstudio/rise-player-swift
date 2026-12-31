import AppKit
import Combine
import DiskArbitration
import IOKit
import IOKit.usb

/// A player, phone, camera or drive that is plugged in.
struct Device: Equatable {
    enum Kind: String { case mediaPlayer, appleDevice, zune, phone, camera, audioRecorder, drive }

    var id: String
    var name: String
    var kind: Kind
    var maker = ""
    var model = ""
    var serial = ""
    /// The number that is on the product, for telling models apart: maker and product.
    var hardwareId = ""
    /// Where the Mac shows its files. An iPhone has no such place.
    var folder: String?
    var isReadOnly = false

    var page: String { "device:" + id }
    /// An iPod plays what is in a database of its own, which the Finder keeps.
    var isIpod: Bool { folder.map { FileManager.default.fileExists(atPath: $0 + "/iPod_Control") } ?? false }
    var takesFiles: Bool { folder != nil && !isReadOnly && !isIpod }

    var symbol: String {
        switch kind {
        case .mediaPlayer, .zune: "ipod"
        case .appleDevice: model.contains("iPad") ? "ipad" : model.contains("iPod") ? "ipod" : "iphone"
        case .phone: "candybarphone"
        case .camera: "camera"
        case .audioRecorder: "recordingtape"
        case .drive: "externaldrive"
        }
    }

    var kindName: String {
        switch kind {
        case .mediaPlayer: isIpod ? "iPod" : "Media player"
        case .zune: "Zune"
        case .appleDevice: model.isEmpty ? "Apple device" : model
        case .phone: "Phone"
        case .camera: "Camera"
        case .audioRecorder: "Audio recorder"
        case .drive: "Drive"
        }
    }

    /// The identifier an iPhone goes by, from its number on USB.
    var udid: String? {
        guard kind == .appleDevice, folder == nil else { return nil }
        let text = serial.filter { $0.isHexDigit }
        return text.count == 24 ? text.prefix(8) + "-" + text.dropFirst(8) : text.count == 40 ? text : nil
    }
}

/// What is plugged in. The system tells when something comes or goes; nothing is asked in between.
@MainActor
final class Devices {
    static let shared = Devices()
    private(set) var all: [Device] = []
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var follow: Set<AnyCancellable> = []
    private var pending: DispatchWorkItem?
    private static let work = DispatchQueue(label: "studio.rayne.rise.devices", qos: .utility)

    func watch() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator = io_iterator_t()
            let told: IOServiceMatchingCallback = { _, iterator in
                Devices.empty(iterator)
                MainActor.assumeIsolated { Devices.shared.lookSoon() }
            }
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), told, nil, &iterator) == KERN_SUCCESS else { continue }
            // It only tells of the next one once these are taken.
            Self.empty(iterator)
            iterators.append(iterator)
        }
        let centre = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            centre.publisher(for: name).sink { [weak self] _ in MainActor.assumeIsolated { self?.lookSoon() } }.store(in: &follow)
        }
        lookSoon()
    }

    private nonisolated static func empty(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    /// A device appears piece by piece: itself, what it can do, then its drive.
    private func lookSoon() {
        pending?.cancel()
        let look = DispatchWorkItem {
            let found = Devices.find()
            DispatchQueue.main.async { MainActor.assumeIsolated { Devices.shared.show(found) } }
        }
        pending = look
        Self.work.asyncAfter(deadline: .now() + 0.8, execute: look)
    }

    func show(_ found: [Device]) {
        guard found != all else { return }
        let gone = all.filter { old in !found.contains { $0.id == old.id } }
        all = found
        let pages = found.map { device in CustomPage(id: device.page, title: device.name, symbol: device.symbol) { DevicePage(device.id) } }
        // Pages are told apart by their ids only, so another name needs the list made anew.
        if pages == Places.devices { Places.devices = [] }
        Places.devices = pages
        NotificationCenter.default.post(name: .devicesChanged, object: nil)
        if case .custom(let page) = RootViewController.current?.page, gone.contains(where: { $0.page == page.id }) { RootViewController.current?.go(.home, remember: false) }
    }

    // MARK: Finding

    private nonisolated static func text(_ service: io_registry_entry_t, _ name: String, parents: Bool = false) -> Any? {
        let options = parents ? IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively) : 0
        return IORegistryEntrySearchCFProperty(service, kIOServicePlane, name as CFString, kCFAllocatorDefault, options)
    }

    /// What USB says of a device, or of what a drive is part of.
    private nonisolated static func usb(_ service: io_registry_entry_t, parents: Bool) -> (id: String, vendor: Int, product: Int, name: String, maker: String, serial: String)? {
        guard let vendor = text(service, "idVendor", parents: parents) as? Int, let product = text(service, "idProduct", parents: parents) as? Int else { return nil }
        let word = { (name: String) in (text(service, name, parents: parents) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let place = text(service, "locationID", parents: parents) as? Int ?? 0
        return (String(format: "usb-%04x-%04x-%x", vendor, product, place), vendor, product, word("USB Product Name"), word("USB Vendor Name"), word("USB Serial Number"))
    }

    private nonisolated static func classify(_ device: Device, isDrive: Bool, isCamera: Bool) -> Device.Kind? {
        let about: JSON = ["id": device.id, "name": device.name, "manufacturer": device.maker, "model": device.model,
                           "hardwareIds": [device.hardwareId], "compatibleIds": isCamera ? ["USB\\Class_06"] : [String](),
                           "isMassStorage": isDrive, "hasIpodControl": device.isIpod]
        return (askCore("devices.classify", ["device": about]) as? String).flatMap(Device.Kind.init)
    }

    nonisolated static func find(volumes: [URL]? = nil) -> [Device] {
        var found: [Device] = [], drives: Set<String> = []
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeLocalizedNameKey, .volumeIsRootFileSystemKey]
        let session = DASessionCreate(nil)
        for url in volumes ?? FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [] {
            guard let session, let facts = try? url.resourceValues(forKeys: Set(keys)), facts.volumeIsLocal == true, facts.volumeIsRootFileSystem != true,
                  let disk = DADiskCreateFromVolumePath(nil, session, url as CFURL), let about = DADiskCopyDescription(disk) as? [String: Any] else { continue }
            let bus = about[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
            // Discs have pages of their own, and an open disk image is no device.
            guard about[kDADiskDescriptionMediaKindKey as String] as? String == "IOMedia", !bus.contains("Virtual"), !bus.contains("Image") else { continue }
            let media = DADiskCopyIOMedia(disk)
            defer { IOObjectRelease(media) }
            let usb = usb(media, parents: true)
            let name = facts.volumeLocalizedName ?? url.lastPathComponent
            var device = Device(id: usb.map { $0.id + "-" + name } ?? "disk-" + url.path, name: name, kind: .drive)
            device.maker = usb?.maker ?? about[kDADiskDescriptionDeviceVendorKey as String] as? String ?? ""
            device.model = usb?.name ?? about[kDADiskDescriptionDeviceModelKey as String] as? String ?? ""
            device.serial = usb?.serial ?? ""
            device.hardwareId = usb.map { String(format: "USB\\VID_%04X&PID_%04X", $0.vendor, $0.product) } ?? ""
            device.folder = url.path
            device.isReadOnly = facts.volumeIsReadOnly == true
            if let known = classify(device, isDrive: true, isCamera: false) { device.kind = known }
            // Of plain drives only sticks and cards. Hard disks are part of how somebody works.
            else if about[kDADiskDescriptionMediaRemovableKey as String] as? Bool != true { continue }
            // A camera's card in a reader shows what it is by its folder of pictures.
            if device.kind == .drive, FileManager.default.fileExists(atPath: url.path + "/DCIM") { device.kind = .camera }
            if let usb { drives.insert(usb.id) }
            found.append(device)
        }
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return found }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let usb = usb(service, parents: false), !drives.contains(usb.id) else { continue }
            var device = Device(id: usb.id, name: usb.name, kind: .phone, maker: usb.maker, model: usb.name, serial: usb.serial)
            device.hardwareId = String(format: "USB\\VID_%04X&PID_%04X", usb.vendor, usb.product)
            guard let kind = classify(device, isDrive: false, isCamera: hasPictures(service)) else { continue }
            device.kind = kind
            found.append(device)
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether one of its parts is for fetching pictures.
    private nonisolated static func hasPictures(_ device: io_registry_entry_t) -> Bool {
        var parts = io_iterator_t()
        guard IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &parts) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parts) }
        while case let part = IOIteratorNext(parts), part != 0 {
            defer { IOObjectRelease(part) }
            if IORegistryEntryCreateCFProperty(part, "bInterfaceClass" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int == 6 { return true }
        }
        return false
    }

    // MARK: Doing

    /// The device whose page is open.
    var chosen: Device? {
        guard case .custom(let page) = RootViewController.current?.page else { return nil }
        return all.first { $0.page == page.id }
    }

    private(set) var busy: Set<String> = []

    func eject(_ device: Device) {
        guard let folder = device.folder else { return }
        guard !busy.contains(device.id) else {
            Notices.show("Files are still being copied", "Eject “\(device.name)” once that is done.", symbol: "externaldrive")
            return
        }
        if let now = Player.shared.now?.path, now.hasPrefix(folder + "/") { Player.shared.stop() }
        Task {
            do {
                try await away { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: folder)) }
                Notices.show("“\(device.name)” was ejected", "It is safe to disconnect this device.", symbol: "eject")
            } catch { Notices.show("Couldn’t eject “\(device.name)”", error.localizedDescription, symbol: "exclamationmark.triangle") }
        }
    }

    func rename(_ device: Device) {
        guard let folder = device.folder else { return }
        Actions.ask("Rename “\(device.name)”", "This changes its name in the Finder too.", value: device.name, placeholder: "Name", confirm: "Rename") { name in
            Task {
                do { _ = try await away { try Core.call("devices.rename", ["path": folder, "name": name]) } } catch {
                    Notices.show("Couldn’t rename “\(device.name)”", error.localizedDescription, symbol: "exclamationmark.triangle")
                }
            }
        }
    }

    /// Copies files onto a device, each into the folder for its kind.
    @discardableResult
    func copy(_ urls: [URL], to device: Device) -> Task<Int, Never>? {
        guard let folder = device.folder, device.takesFiles else {
            Notices.show("“\(device.name)” can’t take files", device.isIpod ? "Songs are put on an iPod with the Finder." : "It doesn’t let the Mac write to it.", symbol: device.symbol)
            return nil
        }
        return start("Copying to “\(device.name)”", device, reveal: false) {
            Self.files(in: urls).map { file, inside in
                let place = Self.place(for: file, on: folder)
                return (file, inside.isEmpty ? place : (place as NSString).appendingPathComponent(inside), file.lastPathComponent)
            }
        }
    }

    /// Copies what is on a device to the Mac. An iPod's files have made-up names, so theirs come from the songs.
    @discardableResult
    func fetch(_ songs: [Entry], from device: Device, into folder: String) -> Task<Int, Never>? {
        start("Copying from “\(device.name)”", device, reveal: true) {
            songs.compactMap { song in
                guard let path = song.paths.first else { return nil }
                let url = URL(fileURLWithPath: path)
                let name = device.isIpod ? [song.artist, song.title].filter { !$0.isEmpty }.joined(separator: " - ").replacingOccurrences(of: "/", with: "-") + "." + url.pathExtension : url.lastPathComponent
                return (url, folder, name)
            }
        }
    }

    private func start(_ title: String, _ device: Device, reveal: Bool, _ plan: @escaping () -> [(URL, String, String)]) -> Task<Int, Never> {
        let job = Activity.shared.start(title, symbol: device.symbol)
        busy.insert(device.id)
        return Task {
            defer { busy.remove(device.id) }
            do {
                let done = try await away { () -> [String] in try Self.copy(plan(), job) }
                if job.isStopped { job.finish("Cancelled after \(Format.count(done.count, "file"))") }
                else if done.isEmpty { job.fail("There is nothing here that Rise Player knows.") }
                else { job.finish("\(Format.count(done.count, "file")) copied", reveal: reveal ? done : []) }
                NotificationCenter.default.post(name: .devicesChanged, object: nil)
                if reveal { Library.shared.scan() }
                return done.count
            } catch {
                job.fail(error.localizedDescription)
                NotificationCenter.default.post(name: .devicesChanged, object: nil)
                return 0
            }
        }
    }

    /// The media among files and folders, with the folders they are in.
    private nonisolated static func files(in urls: [URL]) -> [(URL, String)] {
        urls.flatMap { url -> [(URL, String)] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return isFit(url) ? [(url, "")] : [] }
            let base = url.deletingLastPathComponent().standardizedFileURL.path
            let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            return (inside?.allObjects as? [URL] ?? []).filter(isFit).map { file in
                let folder = file.deletingLastPathComponent().standardizedFileURL.path
                return (file, String(folder.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
        }
    }

    private nonisolated static let pictures: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "tif", "tiff"]
    private nonisolated static func isFit(_ url: URL) -> Bool { Core.isMedia(url) || pictures.contains(url.pathExtension.lowercased()) }

    private nonisolated static func place(for file: URL, on root: String) -> String {
        let names = pictures.contains(file.pathExtension.lowercased()) ? ["Pictures", "Photos"] : Core.isVideo(file.path) ? ["Videos", "Movies", "Video"] : ["Music"]
        let there = names.first { FileManager.default.fileExists(atPath: root + "/" + $0) }
        return root + "/" + (there ?? names[0])
    }

    private nonisolated static func copy(_ plan: [(from: URL, folder: String, name: String)], _ job: Activity.Job) throws -> [String] {
        let size = { (url: URL) in Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let total = plan.reduce(0) { $0 + size($1.from) }
        if let folder = plan.first?.folder {
            let near = URL(fileURLWithPath: folder).pathComponents.prefix(3).joined(separator: "/").replacingOccurrences(of: "//", with: "/")
            if let free = try? URL(fileURLWithPath: near).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, Int64(free) < total {
                let words = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                throw CoreError(status: 1, message: "There isn’t enough room: \(words(total)) are needed, and \(words(Int64(free))) are free.")
            }
        }
        var done: [String] = [], written: Int64 = 0
        for (index, item) in plan.enumerated() where !job.isStopped {
            try FileManager.default.createDirectory(atPath: item.folder, withIntermediateDirectories: true)
            let wanted = (item.folder as NSString).appendingPathComponent(item.name)
            // The same file again needs no second copy.
            if size(URL(fileURLWithPath: wanted)) == size(item.from), isSame(item.from.path, wanted) {
                written += size(item.from)
                done.append(wanted)
                continue
            }
            let target = Convert.free(wanted)
            let whole = try copy(item.from, to: target) { more in
                written += more
                job.tell("\(index + 1) of \(plan.count): \(item.name)", total > 0 ? Double(written) / Double(total) * 100 : nil)
                return !job.isStopped
            }
            if whole { done.append(target) }
        }
        return done
    }

    /// Of the same size and name they may still be two pictures. A copy keeps the date, which saves reading most of them.
    private nonisolated static func isSame(_ one: String, _ other: String) -> Bool {
        let date = { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
        // Memory cards only count in steps of two seconds.
        if let first = date(one), let second = date(other), abs(first.timeIntervalSince(second)) <= 2 { return true }
        return FileManager.default.contentsEqual(atPath: one, andPath: other)
    }

    /// Copies in pieces, so that it can be told how far it is, and be stopped. Half a file is not left behind.
    private nonisolated static func copy(_ from: URL, to target: String, step: (Int64) -> Bool) throws -> Bool {
        let source = try FileHandle(forReadingFrom: from)
        defer { try? source.close() }
        guard FileManager.default.createFile(atPath: target, contents: nil) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target]) }
        do {
            let sink = try FileHandle(forWritingTo: URL(fileURLWithPath: target))
            defer { try? sink.close() }
            while let piece = try source.read(upToCount: 4 << 20), !piece.isEmpty {
                try sink.write(contentsOf: piece)
                guard step(Int64(piece.count)) else {
                    try? FileManager.default.removeItem(atPath: target)
                    return false
                }
            }
        } catch {
            try? FileManager.default.removeItem(atPath: target)
            throw error
        }
        if let date = try? FileManager.default.attributesOfItem(atPath: from.path)[.modificationDate] { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target) }
        return true
    }
}

extension Notification.Name {
    /// A device came, went, or has other files.
    static let devicesChanged = Notification.Name("RiseDevicesChanged")
}
