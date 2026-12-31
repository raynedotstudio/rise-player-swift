import Foundation

/// What the core tells of the desktop. It tells one listener only, so all who want to know ask here.
@MainActor
enum Desktop {
    private static var listeners: [String: [(JSON) -> Void]] = [:]
    private static var isListening = false

    /// `event` is `key`, `button`, `casting`, `placeAccess` or `placeAnswer`.
    static func on(_ event: String, _ then: @escaping (JSON) -> Void) {
        listeners[event, default: []].append(then)
        guard !isListening else { return }
        isListening = true
        _ = rise_desktop_listen({ _, text in
            guard let text else { return }
            let data = Data(bytes: text, count: strlen(text))
            DispatchQueue.main.async { MainActor.assumeIsolated { Desktop.tell(data) } }
        }, nil)
    }

    private static func tell(_ data: Data) {
        guard let told = Core.object(data) as? JSON, let event = told["event"] as? String else { return }
        listeners[event]?.forEach { $0(told) }
    }
}
