import AppKit
import Combine

/// What plays, small in a corner of the visualiser: its cover, its name, who made it and where it plays.
final class TrackCard: NSView {
    private static let side: CGFloat = 88
    private let glass = GlassView()
    let cover = CoverView()
    private let title = label("", 16, .semibold, .controlInk)
    private let album = label("", 13, .regular, Theme.ink(0.72))
    private let artist = label("", 13, .regular, Theme.ink(0.72))
    private let device = label("", 12)
    private let logos = ServiceLogos()
    private var path: String?
    private var follow: Set<AnyCancellable> = []
    static let corners: CGFloat = 8

    init() {
        super.init(frame: .zero)
        cover.pictureSize = .large
        wantsLayer = true
        let inside = NSView(), words = stack(.vertical, 3, [title, album, artist, device])
        words.detachesHiddenViews = true
        glass.cornerRadius = 20
        cover.corners = Self.corners
        inside.add(cover, logos, words)
        glass.show(inside)
        add(glass)
        glass.fill(self)
        cover.size(Self.side, Self.side)
        activate(cover.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 12), cover.topAnchor.constraint(equalTo: inside.topAnchor, constant: 12), cover.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -12),
                 logos.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 6), logos.topAnchor.constraint(equalTo: cover.topAnchor, constant: 6), logos.widthAnchor.constraint(equalToConstant: 40), logos.heightAnchor.constraint(equalToConstant: 16),
                 words.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 14), words.centerYAnchor.constraint(equalTo: cover.centerYAnchor), words.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -18),
                 widthAnchor.constraint(lessThanOrEqualToConstant: 420), widthAnchor.constraint(greaterThanOrEqualToConstant: 240))
        for one in [title, album, artist, device] { one.setContentCompressionResistancePriority(.init(400), for: .horizontal) }
        Player.shared.$castsTo.map { _ in () }.merge(with: Player.shared.$now.map { _ in () }, NotificationCenter.default.publisher(for: .spotifyDevicesChanged).map { _ in () }, NotificationCenter.default.publisher(for: .outputsChanged).map { _ in () }).receive(on: RunLoop.main).sink { [weak self] in
            let name = Player.shared.elsewhere
            self?.device.stringValue = name.map { "Playing on \($0)" } ?? ""
            self?.device.isHidden = name == nil
            self?.device.textColor = Theme.accentForWords
        }.store(in: &follow)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ now: NowPlaying) {
        let isOther = path != nil && path != now.path
        path = now.path
        if isOther { [title, album, artist].forEach { Motion.crossfade($0, seconds: 0.25) } }
        title.stringValue = now.title
        album.stringValue = now.album
        album.isHidden = now.album.isEmpty
        artist.stringValue = now.artist
        artist.isHidden = now.artist.isEmpty
        cover.show(now.path)
        logos.show(Library.shared.recent()?.rows(for: [now.path]).first?.source ?? 0)
        setAccessibilityLabel(["Now playing", now.title, now.album, now.artist].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}
