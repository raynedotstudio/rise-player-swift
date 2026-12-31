import AppKit

/// Which visualiser, its colours, and what can be changed about it. The core knows what that is for each.
@MainActor
enum VisualiserSettings {
    private static let key = "Player.Visualisation"
    private static let kept = "Player.VisualiserTweaks"
    private static let own = "Player.CustomVisualiserColours"

    struct Tweak: Decodable { let key: String; let least: Int; let most: Int; let step: Int; let usual: Int }
    private struct Answer: Decodable { let tweaks: [Tweak]; let values: [String: Int] }

    private static func answer(_ id: String) -> Answer? {
        try? Core.decode(Answer.self, Core.call("visualiser.tweaks", ["id": id, "kept": Settings.shared.string(kept)]))
    }

    private static func set(_ id: String, _ tweak: String?, _ value: Int?) {
        var args: JSON = ["id": id, "kept": Settings.shared.string(kept)]
        args["key"] = tweak ?? NSNull()
        args["value"] = value ?? NSNull()
        if let text = (try? Core.call("visualiser.setTweak", args)).flatMap(Core.object) as? String { Settings.shared.set(kept, text) }
    }

    private static let names = ["sensitivity": ("Sensitivity", "How strongly it reacts to the music"), "speed": ("Speed", "How fast it moves"),
                                "brightness": ("Brightness", "Turn it down if it’s too bright"), "zoom": ("Zoom", "Pull the picture in or push it out"),
                                "turn": ("Spin", "Turn the picture left or right"), "warp": ("Ripple", "How much the picture bends"),
                                "detail": ("Detail", "Higher is sharper, but uses more power")]

    static var groups: [SettingsGroup] {
        let chosen = { Visuals.shared.chosen }
        // One row for each thing that any built-in one has; those the chosen one lacks are left out.
        let rows = (answer("Ambience")?.tweaks ?? []).map { tweak -> SettingsRow in
            let (title, details) = names[tweak.key] ?? (tweak.key.capitalized, "")
            return SettingsRow(title: title, details: details, keys: [kept]) {
                let slider = NSSlider(value: Double(tweak.usual), minValue: Double(tweak.least), maxValue: Double(tweak.most), target: nil, action: nil)
                slider.size(170, nil)
                let words = label("", 12, .regular, .secondaryLabelColor)
                words.alignment = .right
                words.size(72, nil)
                slider.act { [unowned slider] in
                    let value = Int((slider.doubleValue / Double(tweak.step)).rounded()) * tweak.step
                    if answer(chosen())?.values[tweak.key] != value { set(chosen(), tweak.key, value) }
                }
                return (stack(.horizontal, 8, [slider, words]), {
                    let value = answer(chosen())?.values[tweak.key] ?? tweak.usual
                    words.stringValue = "\(value)%"
                    if abs(slider.doubleValue - Double(value)) >= Double(tweak.step) { slider.integerValue = value }
                })
            }.shown { answer(chosen())?.tweaks.contains { $0.key == tweak.key } ?? false }
        }
        return [SettingsGroup("", [
            .toggle("Player.VisualiserMode", "Show visualiser", "In place of the cover in Now Playing"),
            .choice(key, "Visualiser", Visuals.effects + [("Custom", "Downloaded or Imported")]),
            .button("More visualisers", "Choose…") { _ in VisualiserPicker.show() },
        ]), SettingsGroup("Colours", [
            .choice("Player.VisualiserColourSource", "Colours", [("AlbumArt", "Album art"), ("SystemAccent", "macOS accent colour"), ("BuiltIn", "Original colours"), ("Custom", "Custom")]),
            colours.shown { Settings.shared.string("Player.VisualiserColourSource") == "Custom" },
        ]), SettingsGroup("Adjustments", rows + [
            .button("Adjustments of this visualiser", "Reset") { _ in set(chosen(), nil, nil) }.shown { answer(chosen())?.tweaks.isEmpty == false },
        ])]
    }

    private static var colours: SettingsRow {
        SettingsRow(title: "Your colours", details: "Up to 8", keys: [own]) {
            let wells = stack(.horizontal, 5, [])
            let now = { Settings.shared.strings(own) }
            let set = { (colours: [String]) in Settings.shared.set(own, colours) }
            // The colours have this in their menus, so it must not hold on to them.
            let remove = { [weak wells] (index: Int) in
                var changed = now()
                guard changed.count > 1, changed.indices.contains(index) else { return }
                wells?.arrangedSubviews.forEach { ($0 as? NSColorWell)?.deactivate() }
                changed.remove(at: index)
                set(changed)
            }
            // The one being changed goes, or else the last.
            let fewer = IconButton("minus", "Remove the selected colour, or the last", side: 24, points: 11) {
                remove(wells.arrangedSubviews.firstIndex { ($0 as? NSColorWell)?.isActive == true } ?? now().count - 1)
            }
            let more = IconButton("plus", "Add a colour", side: 24, points: 11) { set(now() + [now().last ?? "#FF3B30"]) }
            return (stack(.horizontal, 6, [wells, fewer, more]), {
                let colours = now()
                if wells.arrangedSubviews.count != colours.count {
                    wells.arrangedSubviews.forEach { $0.removeFromSuperview() }
                    for index in colours.indices {
                        let well = NSColorWell(style: .default)
                        well.supportsAlpha = false
                        well.size(30, 24)
                        well.setAccessibilityLabel("Colour \(index + 1)")
                        well.act { [unowned well] in
                            var changed = now()
                            guard changed.indices.contains(index) else { return }
                            changed[index] = well.color.hex
                            set(changed)
                        }
                        let menu = NSMenu()
                        menu.autoenablesItems = false
                        let item = ActionItem("Remove Colour") { remove(index) }
                        item.isEnabled = colours.count > 1
                        menu.addItem(item)
                        well.menu = menu
                        wells.addArrangedSubview(well)
                    }
                }
                for (well, colour) in zip(wells.arrangedSubviews.compactMap { $0 as? NSColorWell }, colours) where well.color.hex != colour {
                    well.color = NSColor(hex: colour) ?? .white
                }
                fewer.isHidden = colours.count < 2
                more.isHidden = colours.count > 7
            })
        }
    }
}
