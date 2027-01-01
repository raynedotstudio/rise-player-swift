import AppKit
import Combine

/// What the queue and the lyrics have at their top, for the other pages of the side panel: a heading, and buttons to pin and to close.
class SidebarPage: NSViewController {
    private let words: String
    private let extras: [NSView]
    private let close: () -> Void
    private var pin: IconButton!
    private var following: AnyCancellable?
    /// Where what the page is about goes.
    let body = NSView()

    init(_ words: String, buttons: [NSView] = [], close: @escaping () -> Void) {
        self.words = words
        self.close = close
        extras = buttons
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let heading = label(words, 18, .semibold)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        pin = IconButton("pin", "Pin to the side", side: 28, points: 12) { Settings.shared.set("Player.SidebarPinned", !Settings.shared.bool("Player.SidebarPinned")) }
        let hide = IconButton("xmark", "Close \(words.lowercased())", side: 28, points: 12) { [weak self] in self?.close() }
        let buttons = stack(.horizontal, 2, extras + [pin, hide])
        view.add(heading, buttons, body)
        activate(heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 4), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
                 heading.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
                 buttons.centerYAnchor.constraint(equalTo: heading.centerYAnchor), buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                 body.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10), body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 body.trailingAnchor.constraint(equalTo: view.trailingAnchor), body.bottomAnchor.constraint(equalTo: view.bottomAnchor))
        following = NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Player.SidebarPinned" { self?.showPin() }
        }
        showPin()
    }

    private func showPin() {
        let isPinned = Settings.shared.bool("Player.SidebarPinned")
        pin.set(isPinned ? "pin.fill" : "pin", isPinned ? "Unpin from the side" : "Pin to the side")
        pin.isOn = isPinned
    }
}

/// The settings beside what they change, one part of them at a time. The Settings window has the same ones.
final class SettingsPanel: SidebarPage, SettingsHost {
    /// In place of the panes while a page of one is open.
    private let heading = label("", 13, .semibold)
    private var back: IconButton!
    private let parts = NSPopUpButton()
    private var pane = SettingsPane.nowPlaying
    private var form: SettingsForm?

    init(close: @escaping () -> Void) {
        let whole = IconButton("macwindow", "Open the Settings window", side: 28, points: 12) {}
        super.init("Settings", buttons: [whole], close: close)
        whole.target = self
        whole.action = #selector(openWindow)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func openWindow() {
        SettingsWindow.show(pane)
    }

    override func loadView() {
        super.loadView()
        for pane in SettingsPane.shown {
            parts.addItem(withTitle: pane.title)
            parts.lastItem?.image = symbol(pane.symbol, 13)
            parts.lastItem?.representedObject = pane
        }
        parts.controlSize = .large
        parts.target = self
        parts.action = #selector(choose)
        parts.setAccessibilityLabel("Part of the settings")
        back = IconButton("chevron.left", "Back", side: 28, points: 12) { [weak self] in
            if let parent = self?.pane.parent { self?.show(parent) }
        }
        body.add(parts, back, heading)
        activate(back.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 10), back.centerYAnchor.constraint(equalTo: parts.centerYAnchor),
                 heading.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 4), heading.centerYAnchor.constraint(equalTo: parts.centerYAnchor),
                 heading.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor, constant: -16))
        activate(parts.topAnchor.constraint(equalTo: body.topAnchor), parts.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16), parts.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16))
        // The part that is about what is on the screen.
        let isPlaying = RootViewController.current?.isShowingPlayer ?? false
        let last = SettingsPane(kept: Settings.shared.string(SettingsWindow.lastPane)) ?? .general
        if !isPlaying { show(last) } else if Player.shared.now?.isVideo == true { show(.playback, row: "Video") } else { show(.nowPlaying) }
    }

    @objc private func choose() {
        guard let pane = parts.selectedItem?.representedObject as? SettingsPane else { return }
        show(pane)
    }

    func show(_ pane: SettingsPane, row: String? = nil) {
        let pane = row.map(pane.holding) ?? pane
        // What it opens with was not chosen.
        if form != nil { SettingsWindow.remember(pane) }
        self.pane = pane
        parts.selectItem(withTitle: (pane.parent ?? pane).title)
        parts.isHidden = pane.parent != nil
        back.isHidden = pane.parent == nil
        heading.isHidden = pane.parent == nil
        heading.stringValue = pane.title
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        let made = SettingsForm(pane.groups() + SettingsExtras.groups(pane), footer: SettingsReset.footer(pane), margin: 16)
        form = made
        addChild(made)
        body.add(made.view)
        activate(made.view.topAnchor.constraint(equalTo: parts.bottomAnchor, constant: 8), made.view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                 made.view.trailingAnchor.constraint(equalTo: body.trailingAnchor), made.view.bottomAnchor.constraint(equalTo: body.bottomAnchor))
        Motion.appear(made.view)
        if let row { DispatchQueue.main.async { [weak made] in made?.reveal(row) } }
    }
}

/// The look of the video beside it.
final class VideoPanel: SidebarPage {
    init(close: @escaping () -> Void) { super.init("Video", close: close) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        super.loadView()
        let sliders = VideoAdjustments(), scroll = NSScrollView(), page = FlippedView()
        addChild(sliders)
        page.add(sliders.view)
        page.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = page
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        body.add(scroll)
        scroll.fill(body)
        sliders.view.fill(page)
        activate(page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor))
    }
}
