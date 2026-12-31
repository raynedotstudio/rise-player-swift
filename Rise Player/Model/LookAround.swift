import AppKit
import Combine

/// Where the viewer looks in a 360° or 180° video. The core knows how a view turns.
@MainActor
final class LookAround: ObservableObject {
    static let shared = LookAround()

    struct View: Codable, Equatable {
        var yaw, pitch, fov: Double
        var layout: String

        var json: JSON { ["yaw": yaw, "pitch": pitch, "fov": fov, "layout": layout] }
    }

    static let layouts = [("full", "360°"), ("fullTopBottom", "360° 3D, Top and Bottom"), ("fullSideBySide", "360° 3D, Side by Side"), ("half", "180°"),
                          ("halfSideBySide", "180° 3D, Side by Side"), ("fisheyeSideBySide", "180° 3D, Fisheye"), ("cubemap", "360° Cubemap (YouTube)")]

    @Published private(set) var layout: String?
    private(set) var view: View?
    private var target: View?
    private var last = 0.0
    var isOn: Bool { view != nil }

    /// Most of these videos say what they are.
    func began(_ item: NowPlaying) {
        choose(nil)
        guard item.isVideo else { return }
        Task {
            let found = await Task.detached { (try? Core.call("sphere.layoutOf", ["path": item.path])).flatMap(Core.object) as? String }.value
            let online = (Player.shared.engine?.call("online") as? JSON)?["layout"] as? String
            guard Player.shared.now?.path == item.path, let layout = found ?? online else { return }
            choose(layout)
        }
    }

    func choose(_ layout: String?) {
        guard layout != self.layout else { return }
        self.layout = layout
        view = layout.flatMap { ask("front", ["layout": $0]) }
        target = view
        Picture.shared.applyFit()
    }

    private func ask(_ what: String, _ args: JSON) -> View? {
        (try? Core.call("sphere." + what, args)).flatMap { try? JSONDecoder().decode(View.self, from: $0) }
    }

    func drag(across: Double, down: Double, width: Double) {
        guard let view else { return }
        self.view = ask("drag", ["view": view.json, "across": across, "down": down, "width": width])
        target = self.view
    }

    /// Goes on for a moment after the picture was let go of.
    func toss(across: Double, down: Double, width: Double) {
        guard let view else { return }
        glide(to: ask("drag", ["view": view.json, "across": across, "down": down, "width": width]))
    }

    func turn(right: Double, up: Double) { if let target { glide(to: ask("turn", ["view": target.json, "right": right, "up": up])) } }
    func widen(_ degrees: Double) { if let target { glide(to: ask("widen", ["view": target.json, "degrees": degrees])) } }

    func pinch(_ scale: Double) {
        guard let view, scale > 0 else { return }
        self.view = ask("widen", ["view": view.json, "degrees": view.fov / scale - view.fov])
        target = self.view
    }

    func reset() { if let layout { glide(to: ask("front", ["layout": layout])) } }

    private func glide(to view: View?) {
        guard let view else { return }
        target = view
        if !Motion.isOn { self.view = view }
        last = CACurrentMediaTime()
    }

    /// Asked for each picture that is drawn.
    func now() -> View? {
        guard let view, let target, view != target else { return view }
        let time = CACurrentMediaTime()
        self.view = ask("glide", ["view": view.json, "target": target.json, "seconds": min(time - last, 0.1)]) ?? target
        last = time
        return self.view
    }
}
