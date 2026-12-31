import AppKit
import Combine

/// The bands of the equaliser, and the ways to set them that come with it.
final class EqualiserWindow: NSViewController {
    static let window = ToolWindow("Equaliser", size: NSSize(width: 460, height: 300)) { EqualiserWindow() }
    static var isShown: Bool { window.isShown }
    static func toggle() { window.toggle() }

    private var follow: Set<AnyCancellable> = []

    override func loadView() {
        let sound = Sound.shared
        view = NSView()
        let on = ClosureSwitch("Equaliser", sound.isOn) { sound.setOn($0) }
        let profiles = ChoiceButton("Preset") {
            (Sound.profiles + [(Sound.own, "Custom")]).map { name, title in ActionItem(title, on: sound.profile == name) { sound.choose(name) } }
        }
        let reset = ActionButton(title: "Reset", image: nil) { for band in Sound.bands.indices { sound.setBand(band, 0) } }
        reset.bezelStyle = .push
        let head = stack(.horizontal, 10, [on, label("Preset", 13), profiles, NSView(), reset])
        profiles.size(170, nil)

        var sliders: [NSSlider] = [], values: [NSTextField] = []
        let columns = Sound.bands.enumerated().map { index, name -> NSView in
            let slider = ClosureSlider("\(name) hertz", -Sound.loudest ... Sound.loudest, sound.gains[index], step: 0.5) { sound.setBand(index, $0) }
            slider.isVertical = true
            slider.numberOfTickMarks = 5
            slider.size(28, 150)
            let value = label("0", 10, .regular, .secondaryLabelColor)
            value.font = Typeface.digits(10, .regular)
            sliders.append(slider)
            values.append(value)
            let column = stack(.vertical, 6, [value, slider, label(name, 11)])
            column.alignment = .centerX
            return column
        }
        let bands = stack(.horizontal, 0, columns)
        bands.distribution = .fillEqually
        let hint = label("Decibels at each frequency in hertz. Moving a band makes the preset your own.", 11, .regular, .secondaryLabelColor)
        view.add(head, bands, hint)
        view.size(460, 300)
        activate(head.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), head.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), head.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 bands.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 18), bands.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), bands.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                 hint.centerXAnchor.constraint(equalTo: view.centerXAnchor), hint.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14))

        let show = {
            on.state = sound.isOn ? .on : .off
            if sound.isOn { profiles.refresh() }
            // Off keeps what it was, only dimmed.
            let gains = sound.gains
            for (index, slider) in sliders.enumerated() {
                if !slider.isHighlighted { slider.doubleValue = gains[index] }
                slider.isEnabled = sound.isOn
                values[index].stringValue = gains[index] == 0 ? "0" : String(format: "%+.1f", gains[index])
            }
        }
        sound.objectWillChange.receive(on: RunLoop.main).sink { show() }.store(in: &follow)
        show()
    }
}
