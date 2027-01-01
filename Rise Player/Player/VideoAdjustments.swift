import AppKit
import Combine

/// The look of the video, as sliders that work while it plays.
final class VideoAdjustments: NSViewController {
    static let window = ToolWindow("Video Adjustments", size: NSSize(width: 340, height: 440)) { VideoAdjustments() }
    static var isShown: Bool { window.isShown }
    static func toggle() { window.toggle() }

    private var follow: Set<AnyCancellable> = []

    override func loadView() {
        let picture = Picture.shared
        view = NSView()
        let on = NSButton(checkboxWithTitle: "Adjust colours", target: self, action: #selector(turn))
        var sliders: [(Picture.Adjustment, ClosureSlider)] = []
        let colours = Picture.Adjustment.allCases.map { what -> (String, NSView) in
            let slider = ClosureSlider(what.title, -1 ... 1, picture.adjustments[what] ?? 0) { value in
                // The middle is easy to come back to.
                picture.adjust(what, abs(value) < 0.04 ? 0 : value)
            }
            slider.numberOfTickMarks = 3
            let wide = slider.widthAnchor.constraint(equalToConstant: 190).with(.init(600))
            activate(wide, slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 110))
            sliders.append((what, slider))
            return (what.title, slider)
        }
        let shape = ChoiceButton("Aspect ratio") { Self.items(PlaybackMenus.shape()) }
        let fit = ChoiceButton("Fit") { Self.items(PlaybackMenus.fit()) }
        let turned = ActionButton(title: "Rotate", image: symbol("rotate.right", 12)) { picture.rotate() }
        turned.bezelStyle = .push
        turned.imagePosition = .imageLeading
        let deinterlace = ClosureSwitch("Deinterlace", picture.deinterlaces) { picture.setDeinterlaces($0) }
        let deband = ClosureSwitch("Smooth colour steps", picture.debands) { picture.setDebands($0) }
        let subtitles = ClosureSlider("Subtitle delay", -3 ... 3, Sound.shared.delay(of: .subtitles), step: 0.05) { Sound.shared.setDelay(of: .subtitles, $0) }
        let audio = ClosureSlider("Audio delay", -3 ... 3, Sound.shared.delay(of: .audio), step: 0.05) { Sound.shared.setDelay(of: .audio, $0) }
        let grid = form(colours + [("Aspect ratio", shape), ("Fit", fit), ("Turn", turned), ("Deinterlace", deinterlace), ("Smooth colour steps", deband), ("Subtitle delay", subtitles), ("Audio delay", audio)])
        for control in [turned, deinterlace, deband] as [NSView] { grid.cell(for: control)?.xPlacement = .leading }
        grid.row(at: 5).topPadding = 8
        grid.row(at: 10).topPadding = 8
        let reset = ActionButton(title: "Reset All", image: nil) {
            picture.reset()
            Sound.shared.setDelay(of: .subtitles, 0)
            Sound.shared.setDelay(of: .audio, 0)
        }
        reset.bezelStyle = .push
        view.add(on, grid, reset)
        activate(on.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), on.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 grid.topAnchor.constraint(equalTo: on.bottomAnchor, constant: 12), grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 reset.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 16), reset.trailingAnchor.constraint(equalTo: grid.trailingAnchor), reset.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16))

        let show = {
            let isVideo = Player.shared.now?.isVideo ?? false
            on.state = picture.isAdjusting ? .on : .off
            for (what, slider) in sliders {
                if !slider.isHighlighted { slider.doubleValue = picture.adjustments[what] ?? 0 }
                slider.isEnabled = picture.isAdjusting && isVideo
            }
            shape.refresh()
            fit.refresh()
            deinterlace.state = picture.deinterlaces ? .on : .off
            deband.state = picture.debands ? .on : .off
            for (slider, kind) in [(subtitles, Sound.Kind.subtitles), (audio, .audio)] {
                let delay = Sound.shared.delay(of: kind)
                if !slider.isHighlighted { slider.doubleValue = delay }
                slider.toolTip = String(format: "%+.2f seconds", delay)
            }
            for control in [on, shape, fit, turned, deinterlace, deband, subtitles] as [NSControl] { control.isEnabled = isVideo }
        }
        Publishers.Merge3(picture.objectWillChange.map { _ in () }, Sound.shared.objectWillChange.map { _ in () }, Player.shared.$now.map { _ in () })
            .receive(on: RunLoop.main).sink { show() }.store(in: &follow)
        show()
    }

    @objc private func turn(_ sender: NSButton) { Picture.shared.setAdjusting(sender.state == .on) }

    private static func items(_ item: NSMenuItem) -> [NSMenuItem] {
        let items = item.submenu?.items ?? []
        item.submenu?.removeAllItems()
        return items
    }
}
