import AppKit

/// Converting files to other formats, with the core's converter.
@MainActor
enum Convert {
    struct Choice {
        let name: String
        let ext: String
        let codec: String
        let isVideo: Bool
        let isLossless: Bool
        let profile: JSON
    }

    /// What the core can convert to.
    static func choices(video: Bool) -> [Choice] {
        (askCore("convert.choices", ["isVideo": video]) as? [JSON] ?? []).compactMap { one in
            let codec = one["audioCodec"] as? String ?? ""
            let name = one["name"] as? String ?? ""
            return Choice(name: names[name] ?? name, ext: one["extension"] as? String ?? "", codec: codec,
                          isVideo: one["isVideoOutput"] as? Bool ?? false, isLossless: one["isLossless"] as? Bool ?? false, profile: one)
        }
    }

    private static let names = ["Video_H264_Aac_Mp4": "Video – H.264 + AAC (MP4)", "Video_H264_Mp3_Mp4": "Video – H.264 + MP3 (MP4)",
                                "Video_Vp9_Opus_Webm": "Video – VP9 + Opus (WebM)", "Video_H264_Aac_Mkv": "Video – H.264 + AAC (MKV)", "Audio_Mp3": "Audio – MP3",
                                "Audio_Aac_M4a": "Audio – AAC (M4A)", "Audio_Flac": "Audio – FLAC (Lossless)", "Audio_Opus": "Audio – Opus", "Audio_Ogg_Vorbis": "Audio – Ogg Vorbis", "Audio_Wav_Pcm": "Audio – WAV (PCM)"]

    static func canConvert(_ path: String) -> Bool {
        !path.contains("://") && Core.isMedia(URL(fileURLWithPath: path)) && FileManager.default.fileExists(atPath: path)
    }

    static func ask(_ paths: [String]) {
        let files = paths.filter(canConvert)
        guard !files.isEmpty, let window = ToolWindows.main else {
            Notices.show("Nothing to convert", "Only files on this Mac can be converted.", symbol: "arrow.triangle.2.circlepath")
            return
        }
        ConvertSheet(files).show(on: window)
    }

    /// Where a converted file goes: next to what it is made from, or in `folder`. Nothing is written over.
    nonisolated static func destination(_ source: String, _ ext: String, marked: Bool, folder: String?, taken: Set<String> = []) -> String {
        var path = askCore("convert.destination", ["source": source, "extension": ext, "withSuffix": marked]) as? String
            ?? (source as NSString).deletingPathExtension + "." + ext
        if let folder { path = (folder as NSString).appendingPathComponent((path as NSString).lastPathComponent) }
        return free(path, taken)
    }

    /// The path, with a number after its name when there is such a file already.
    nonisolated static func free(_ path: String, _ taken: Set<String> = []) -> String {
        let base = (path as NSString).deletingPathExtension, ext = (path as NSString).pathExtension
        var free = path, number = 2
        while taken.contains(free) || FileManager.default.fileExists(atPath: free) {
            free = "\(base) \(number)" + (ext.isEmpty ? "" : "." + ext)
            number += 1
        }
        return free
    }

    /// Converts one file. `progress` gets hundredths, and ends it by answering false. Not on the main thread.
    nonisolated static func run(_ source: String, to target: String, _ profile: JSON, quality: Int, deinterlace: Bool, progress: @escaping (Double) -> Bool) throws {
        guard let library = Engine.libraryPath else { throw CoreError(status: 2, message: "A part of Rise Player is missing. Install the app again.") }
        // Opus and Vorbis take only so many kbps for a file's channels and rate, and refuse more. With a video, some
        // of its pictures are done by then.
        let choosy = ["libopus", "libvorbis"].contains(profile["audioCodec"] as? String ?? "")
        for quality in [quality] + (choosy ? [71, 50, 35, 20].filter { $0 < quality } : []) {
            do {
                try attempt(library, source, target, profile, quality, deinterlace, progress: progress)
                break
            } catch let error as CoreError {
                guard choosy, quality > 20, !error.isCancelled, error.message.contains("audio output initialization failed") else { throw error }
            }
        }
        _ = try? Core.call("tags.copy", ["source": source, "destination": target])
    }

    nonisolated private static func attempt(_ library: String, _ source: String, _ target: String, _ profile: JSON, _ quality: Int, _ deinterlace: Bool, progress: @escaping (Double) -> Bool) throws {
        let request: JSON = ["sourcePath": source, "destinationPath": target, "profile": profile, "qualityPercent": quality, "deinterlace": deinterlace]
        var job: OpaquePointer?
        try Core.check(rise_conversion_new(Core.text(request), &job))
        defer { rise_conversion_free(job) }
        final class Told { let progress: (Double) -> Bool; init(_ progress: @escaping (Double) -> Bool) { self.progress = progress } }
        let told = Told(progress)
        try withExtendedLifetime(told) {
            try Core.check(rise_conversion_run(job, library, { context, percent in
                Unmanaged<Told>.fromOpaque(context!).takeUnretainedValue().progress(percent)
            }, Unmanaged.passUnretained(told).toOpaque()))
        }
    }

    @discardableResult
    static func start(_ paths: [String], _ choice: Choice, quality: Int, deinterlace: Bool, marked: Bool, folder: String?) -> Task<[String], Never> {
        let one = paths.count == 1
        let job = Activity.shared.start(one ? "Converting “\((paths[0] as NSString).lastPathComponent)”" : "Converting \(paths.count) files", symbol: "arrow.triangle.2.circlepath")
        return Task {
            let (done, failed) = try! await away { () -> ([String], [(String, String)]) in
                var done: [String] = [], failed: [(String, String)] = []
                let began = Date()
                for (index, path) in paths.enumerated() where !job.isStopped {
                    let target = destination(path, choice.ext, marked: marked, folder: folder)
                    let name = (path as NSString).lastPathComponent
                    var least = Room.free(at: target) ?? .max
                    job.tell(one ? "Starting…" : name, one ? nil : Double(index) / Double(paths.count) * 100)
                    do {
                        try run(path, to: target, choice.profile, quality: quality, deinterlace: deinterlace) { percent in
                            least = min(least, Room.free(at: target) ?? .max)
                            let all = (Double(index) * 100 + percent) / Double(paths.count)
                            let left = remaining(all, since: began)
                            job.tell((one ? [left] : ["\(index + 1) of \(paths.count): \(name)", left]).filter { !$0.isEmpty }.joined(separator: " – "), all)
                            return !job.isStopped
                        }
                        done.append(target)
                    } catch let error as CoreError where error.isCancelled { break } catch {
                        // mpv only says that something happened. By now what it wrote is gone, and there is room again.
                        let why = Room.problem((target as NSString).deletingLastPathComponent) ?? (least < 4 << 20 ? "The disk is full." : error.localizedDescription)
                        failed.append((name, why))
                    }
                }
                return (done, failed)
            }
            if job.isStopped {
                job.finish(done.isEmpty ? "Cancelled" : "Cancelled after \(Format.count(done.count, "file"))", reveal: done)
            } else if let first = failed.first {
                job.fail(one ? first.1 : "\(failed.count) of \(paths.count) files could not be converted, starting with \(first.0): \(first.1)")
            } else {
                job.finish(one ? "Saved as “\((done.first.map { ($0 as NSString).lastPathComponent }) ?? "")”" : "Conversion finished", reveal: done)
            }
            if !done.isEmpty { Library.shared.scan() }
            return done
        }
    }

    nonisolated private static func remaining(_ percent: Double, since: Date) -> String {
        let elapsed = Date().timeIntervalSince(since)
        guard elapsed > 2, percent > 0, let left = (askCore("convert.secondsLeft", ["elapsedMs": elapsed * 1000, "percent": percent]) as? NSNumber)?.doubleValue else { return "" }
        return left < 1 ? "Almost done…" : "\(Format.time(Int64(left * 1000))) left"
    }
}

/// Asks for a format and where to put the files.
@MainActor
final class ConvertSheet: NSObject {
    private static var open: ConvertSheet?
    private let paths: [String]
    let choices: [Convert.Choice]
    let formats = NSPopUpButton()
    private let slider = NSSlider(value: 75, minValue: 1, maxValue: 100, target: nil, action: nil)
    private let qualityName = label("", 12, .regular, .secondaryLabelColor)
    private var deinterlace: CheckButton!
    private var marked: CheckButton!
    private let place = NSPopUpButton()
    private var folder: String?
    private(set) var panel: NSWindow!

    init(_ paths: [String]) {
        self.paths = paths
        choices = Convert.choices(video: paths.allSatisfy(Core.isVideo))
        super.init()
        let isVideo = paths.allSatisfy(Core.isVideo)
        formats.menu = NSMenu(choices.map { choice in ActionItem(choice.name) { [weak self] in self?.chosen() } })
        slider.target = self
        slider.action = #selector(moved)
        slider.isContinuous = true
        slider.setAccessibilityLabel("Quality")
        slider.toolTip = "Quality"
        deinterlace = CheckButton("Deinterlace", isOn: false) { _ in }
        marked = CheckButton("Add “-converted” to the filename", isOn: true) { _ in }
        listPlaces()

        let title = label(paths.count == 1 ? "Convert “\((paths[0] as NSString).lastPathComponent)”" : "Convert \(paths.count) files", 15, .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        let quality = stack(.horizontal, 8, [slider, qualityName])
        qualityName.widthAnchor.constraint(equalToConstant: 72).isActive = true
        var rows: [(String, NSView)] = [("Format", formats), ("Quality", quality)]
        if isVideo { rows.append(("", deinterlace)) }
        rows += [("Destination", place), ("", marked)]
        let grid = formGrid(rows, width: 80)
        let cancel = ActionButton(title: "Cancel", image: nil) { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1b}"
        let convert = ActionButton(title: "Convert", image: nil) { [weak self] in self?.convert() }
        convert.keyEquivalent = "\r"
        for button in [cancel, convert] {
            button.bezelStyle = .push
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        }
        let view = NSView()
        let buttons = stack(.horizontal, 10, [cancel, convert])
        view.add(title, grid, buttons)
        activate(view.widthAnchor.constraint(equalToConstant: 460),
                 title.topAnchor.constraint(equalTo: view.topAnchor, constant: 20), title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 title.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
                 grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18), grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 buttons.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 22), buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20))
        panel = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        chosen()
    }

    func show(on window: NSWindow) {
        Self.open = self
        window.beginSheet(panel) { _ in Self.open = nil }
    }

    private func close() { panel.sheetParent?.endSheet(panel) }

    private func listPlaces() {
        place.menu = NSMenu([ActionItem("Same Folder as the Original") { [weak self] in self?.folder = nil }]
            + (folder.map { [ActionItem(FileManager.default.displayName(atPath: $0), "folder") {}] } ?? [])
            + [.separator(), ActionItem("Other…") { [weak self] in self?.choosePlace() }])
        place.selectItem(at: folder == nil ? 0 : 1)
        place.setAccessibilityLabel("Destination")
    }

    private func choosePlace() {
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.canCreateDirectories = true
        open.prompt = "Choose"
        open.beginSheetModal(for: panel) { [weak self] answer in
            if answer == .OK, let url = open.url { self?.folder = url.path }
            self?.listPlaces()
        }
    }

    private var choice: Convert.Choice? { choices.indices.contains(formats.indexOfSelectedItem) ? choices[formats.indexOfSelectedItem] : nil }

    private func chosen() {
        guard let choice else { return }
        slider.isEnabled = !choice.isLossless
        deinterlace.isEnabled = choice.isVideo
        moved()
    }

    @objc private func moved() {
        let name = askCore("convert.qualityName", ["percent": slider.integerValue]) as? String ?? ""
        qualityName.stringValue = choice?.isLossless == true ? "Lossless" : name.replacingOccurrences(of: "_", with: " ").capitalized(with: nil)
        slider.setAccessibilityValueDescription(qualityName.stringValue)
    }

    private func convert() {
        guard let choice else { return }
        close()
        Convert.start(paths, choice, quality: slider.integerValue, deinterlace: deinterlace.state == .on && choice.isVideo, marked: marked.state == .on, folder: folder)
    }
}
