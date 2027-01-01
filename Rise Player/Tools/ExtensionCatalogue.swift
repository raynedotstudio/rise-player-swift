import AppKit

/// The extensions there are to install, and newer versions of those that are, in a sheet over Settings.
final class ExtensionCatalogue: NSViewController {
    private let column = stack(.vertical, 0, [])
    private let said = label("", 13, .regular, .secondaryLabelColor)
    private let spinner = NSProgressIndicator()
    private var work: Task<Void, Never>?

    static func show() {
        if SettingsWindow.host == nil { SettingsWindow.show(.components) }
        guard let window = SettingsWindow.host, window.attachedSheet == nil else { return }
        window.contentViewController?.presentAsSheet(ExtensionCatalogue())
    }

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    override func loadView() {
        view = SheetView { [weak self] in self?.dismiss(nil) }
        let heading = label("Extensions", 15, .semibold)
        let words = label("Extensions add to what Rise Player can do. Only install those you trust.", 12, .regular, .secondaryLabelColor)
        let list = FlippedView(), scroll = NSScrollView(), box = FillView(.quaternarySystemFill, corners: 10)
        list.add(column)
        column.fill(list)
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        list.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        said.alignment = .center
        said.maximumNumberOfLines = 3
        said.lineBreakMode = .byWordWrapping
        said.preferredMaxLayoutWidth = 360
        let middle = stack(.vertical, 8, [spinner, said])
        middle.alignment = .centerX
        box.add(scroll, middle)
        scroll.fill(box)
        box.size(480, 280)
        let done = LibrarySettings.push("Done") { [weak self] _ in self?.dismiss(nil) }
        done.keyEquivalent = "\r"
        let row = stack(.horizontal, 8, [NSView(), done])
        let all = stack(.vertical, 12, [stack(.vertical, 3, [heading, words]), box, row])
        view.add(all)
        all.fill(view, 20)
        activate(row.widthAnchor.constraint(equalTo: box.widthAnchor), list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                 list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                 middle.centerXAnchor.constraint(equalTo: box.centerXAnchor), middle.centerYAnchor.constraint(equalTo: box.centerYAnchor))
        load()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        work?.cancel()
    }

    private func load() {
        say("Looking for extensions…", isBusy: true)
        work = Task { [weak self] in
            let found = await Extensions.shared.offers(withMissing: true)
            guard !Task.isCancelled else { return }
            self?.list(found)
        }
    }

    private func say(_ words: String, isBusy: Bool = false) {
        said.stringValue = words
        said.isHidden = words.isEmpty
        isBusy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
    }

    private func list(_ offers: [Extensions.Offer]) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        say(offers.isEmpty ? (Streaming.isOnline ? "There are no extensions to install right now." : "Connect to the internet to see the extensions.") : "")
        let installed = Set(Extensions.shared.installed.map(\.id))
        for offer in offers {
            let row = line(offer, isUpdate: installed.contains(offer.listing.id))
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }

    private func line(_ offer: Extensions.Offer, isUpdate: Bool) -> NSView {
        let view = NSView(), one = offer.listing
        let picture = NSImageView(image: one.icon.flatMap(NSImage.init(contentsOfFile:)) ?? symbol("puzzlepiece.extension", 16))
        picture.contentTintColor = .secondaryLabelColor
        let words = stack(.vertical, 1, [label(one.name), label("Version \(shownVersion(one.version))", 11, .regular, .secondaryLabelColor)])
        let title = isUpdate ? "Update" : "Install"
        let button = LibrarySettings.push(title) { button in
            button.isEnabled = false
            button.title = isUpdate ? "Updating…" : "Installing…"
            Task {
                let isDone = await Extensions.shared.install(offer)
                button.title = isDone ? "Installed" : title
                button.isEnabled = !isDone
            }
        }
        button.setAccessibilityLabel("\(title) \(one.name)")
        view.add(picture, words, button)
        view.size(nil, 48)
        picture.size(26, 26)
        activate(picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12), picture.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10), words.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -10),
                 button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12), button.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        return view
    }
}
