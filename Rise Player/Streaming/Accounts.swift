import AppKit

extension Notification.Name {
    /// What `StreamingAccounts` says is different now.
    static let accountsChanged = Notification.Name("RiseAccountsChanged")
}

/// Who is signed in to the streaming services, for the settings and for the sheet with the accounts.
@MainActor
enum StreamingAccounts {
    struct Account {
        var service: Service
        var isSignedIn: Bool
        /// How it stands with the account and its library, in a line.
        var state: String
        /// The library is being read.
        var isReading: Bool
        var status: ReadingStatus?
    }

    /// Who the listener is at a service. It may not know a name.
    struct Profile: Decodable, Equatable { var name: String; var handle: String?; var avatarUrl: String? }

    private(set) static var profiles: [Service: Profile] = [:]
    private(set) static var pictures: [Service: NSImage] = [:]
    private static var asked: Set<Service> = []

    /// The one to show where there is only room for one: of the first service that knows them.
    static var shown: Service? { signedIn.first { profiles[$0] != nil } }
    private(set) static var signedIn: [Service] = []

    /// Reads who is signed in. Unlocking what the keychain keeps can take a moment.
    static func read() {
        Task {
            let found = await Task.detached { Streaming.shared.services }.value
            signedIn = found
            profiles = profiles.filter { found.contains($0.key) }
            pictures = pictures.filter { found.contains($0.key) }
            NotificationCenter.default.post(name: .accountsChanged, object: nil)
            findProfiles()
        }
    }

    /// Somebody else may have signed in.
    static func forgetProfiles() {
        profiles = [:]
        pictures = [:]
    }

    static var accounts: [Account] {
        let statuses = Streaming.shared.statuses
        return Service.allCases.map { service in
            let status = statuses.first { $0.provider == service }
            return Account(service: service, isSignedIn: signedIn.contains(service), state: words(service, signedIn.contains(service), status),
                           isReading: status?.isReading ?? false, status: status)
        }
    }

    static func words(_ service: Service, _ isSignedIn: Bool, _ status: ReadingStatus?, named: Bool = true) -> String {
        guard isSignedIn else { return "Not signed in" }
        let who = named ? profiles[service].map { "Signed in as \($0.name)" } ?? "Signed in" : "Signed in"
        guard let status else { return who }
        if status.isReading { return StreamingNotices.reading(status, service) }
        if status.readFailed { return "Couldn’t update your library. Showing the last saved copy." }
        return status.songCount > 0 ? "\(who), \(Format.count(status.songCount, "song"))" : who
    }

    /// Asks each service who the listener is there, which is only shown.
    private static func findProfiles() {
        guard Streaming.isOn, Streaming.isOnline else { return }
        for service in signedIn where profiles[service] == nil && asked.insert(service).inserted {
            Task {
                defer { asked.remove(service) }
                guard let profile = await Streaming.shared.ask(Profile.self, "account", ["provider": service.rawValue]), !profile.name.isEmpty, signedIn.contains(service) else { return }
                await use(profile, of: service)
            }
        }
    }

    static func use(_ profile: Profile, of service: Service) async {
        profiles[service] = profile
        NotificationCenter.default.post(name: .accountsChanged, object: nil)
        guard let address = profile.avatarUrl, address.hasPrefix("https://"),
              let data = await Streaming.shared.file("download", ["url": address, "maxBytes": 4 << 20]), let picture = NSImage(data: data) else { return }
        show(picture, of: service, for: profile)
    }

    /// Somebody else may be signed in by the time their picture is there.
    static func show(_ picture: NSImage, of service: Service, for profile: Profile) {
        guard profiles[service] == profile else { return }
        pictures[service] = round(picture)
        NotificationCenter.default.post(name: .accountsChanged, object: nil)
    }

    #if DEBUG
    /// For tests, which have no accounts.
    static func pretend(_ services: [Service], _ people: [Service: Profile]) {
        (signedIn, profiles, pictures) = (services, people, [:])
        NotificationCenter.default.post(name: .accountsChanged, object: nil)
    }
    #endif

    private static func round(_ picture: NSImage) -> NSImage {
        NSImage(size: NSSize(width: 40, height: 40), flipped: false) { bounds in
            NSBezierPath(ovalIn: bounds).addClip()
            let side = min(picture.size.width, picture.size.height)
            picture.draw(in: bounds, from: NSRect(x: (picture.size.width - side) / 2, y: (picture.size.height - side) / 2, width: side, height: side), operation: .sourceOver, fraction: 1)
            return true
        }
    }

    /// `window` is where it was asked for: the settings, the sheet with the accounts, or else the main window.
    static func signIn(_ service: Service, from window: NSWindow? = nil) {
        guard Streaming.isOn else {
            return Notices.show("Streaming is turned off", "Turn it on in Settings to sign in to \(service.name).", symbol: "wifi.slash")
        }
        SignInSheet.show(service, from: window)
    }

    static func signOut(_ service: Service, from window: NSWindow? = nil) {
        guard let window = window ?? RootViewController.current?.view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Sign out of \(service.name)?"
        alert.informativeText = "Its songs leave your library here. Nothing changes in your \(service.name) account."
        alert.addButton(withTitle: "Sign Out")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertFirstButtonReturn { Streaming.shared.later("signOut", ["provider": service.rawValue]) }
        }
    }

    /// The accounts in a sheet of their own.
    static func show() {
        guard let window = RootViewController.current?.view.window else { return }
        let sheet = NSWindow(contentViewController: AccountsController())
        window.beginSheet(sheet)
    }
}

/// A row for each service, with its state and a button. The settings can show it as it is.
final class AccountsView: NSView {
    private let column = stack(.vertical, 0, [])
    private var seen: [Any] = []
    private let inset: CGFloat

    /// By the names and faces of the accounts, and not by the services.
    private let showsPeople: Bool
    /// Before something else is opened from here.
    var leave: () -> Void = {}

    init(inset: CGFloat = 12, showsPeople: Bool = false) {
        self.inset = inset
        self.showsPeople = showsPeople
        super.init(frame: .zero)
        add(column)
        column.fill(self)
        for name in [Notification.Name.accountsChanged, .readingChanged] {
            seen.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.show() }
            })
        }
        show()
        StreamingAccounts.read()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { seen.forEach(NotificationCenter.default.removeObserver) }

    private func show() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, account) in StreamingAccounts.accounts.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                column.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            }
            let row = row(account)
            column.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }

    private func row(_ account: StreamingAccounts.Account) -> NSView {
        let service = account.service
        let person = showsPeople ? StreamingAccounts.profiles[service] : nil
        let face = person == nil ? nil : StreamingAccounts.pictures[service]
        let picture = NSImageView(image: face ?? ServiceLogo.image(service.rawValue, person == nil ? 28 : 32) ?? NSImage())
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityElement(false)
        picture.size(showsPeople ? 40 : 32, showsPeople ? 40 : 32)
        let state = label(showsPeople ? StreamingAccounts.words(service, account.isSignedIn, account.status, named: false) : account.state, 11, .regular, .secondaryLabelColor)
        state.lineBreakMode = .byWordWrapping
        state.maximumNumberOfLines = 2
        let words = stack(.vertical, 2, [label(person?.name ?? service.name, 13, .medium), state])
        if let person {
            let handle = person.handle.map { " · @" + $0.drop { $0 == "@" } } ?? ""
            words.insertArrangedSubview(label(service.name + handle, 11, .regular, .secondaryLabelColor), at: 1)
        }
        words.setHuggingPriority(.init(1), for: .horizontal)
        let button = ActionButton(title: account.isSignedIn ? "Sign Out…" : "Sign In…", image: nil) { [weak self] in
            // A popover can't hold a sheet, so it goes and the main window has it.
            let window = self?.showsPeople == true ? nil : self?.window
            self?.leave()
            account.isSignedIn ? StreamingAccounts.signOut(service, from: window) : StreamingAccounts.signIn(service, from: window)
        }
        button.bezelStyle = .push
        button.setAccessibilityLabel((account.isSignedIn ? "Sign out of " : "Sign in to ") + service.name)
        let row = stack(.horizontal, 12, [picture, words])
        if account.isReading {
            let wheel = NSProgressIndicator()
            wheel.style = .spinning
            wheel.controlSize = .small
            wheel.startAnimation(nil)
            row.addArrangedSubview(wheel)
        }
        row.addArrangedSubview(button)
        row.edgeInsets = NSEdgeInsets(top: 10, left: inset, bottom: 10, right: inset)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        return row
    }
}

final class AccountsController: NSViewController {
    override func loadView() {
        view = NSView()
        let box = FillView(.quaternarySystemFill, corners: 10)
        let accounts = AccountsView()
        box.add(accounts)
        accounts.fill(box)
        let words = label("Sign in to play your own music, and to see new releases, radio and picks made for you. You sign in on the service’s own page; Rise Player never sees your password.", 12, .regular, .secondaryLabelColor)
        words.lineBreakMode = .byWordWrapping
        words.maximumNumberOfLines = 4
        words.preferredMaxLayoutWidth = 420
        let done = ActionButton(title: "Done", image: nil) { [weak self] in self?.close() }
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        view.add(box, words, done)
        let title = label("Streaming Accounts", 15, .semibold)
        view.add(title)
        activate(view.widthAnchor.constraint(equalToConstant: 460),
                 title.topAnchor.constraint(equalTo: view.topAnchor, constant: 20), title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 words.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6), words.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                 words.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 box.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 16), box.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                 box.trailingAnchor.constraint(equalTo: words.trailingAnchor),
                 done.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 16), done.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                 done.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20))
    }

    override func cancelOperation(_ sender: Any?) { close() }
    private func close() { if let window = view.window { window.sheetParent?.endSheet(window) } }
}

/// What the listener is told of the services' libraries while these are read.
@MainActor
enum StreamingNotices {
    private static var told = false

    static func reading(_ status: ReadingStatus, _ service: Service) -> String {
        status.total > 0
            ? "Reading your \(service.name) library… \(min(status.songCount, status.total).formatted()) of \(status.total.formatted()) songs"
            : "Loading your \(service.name) library… \(status.songCount.formatted()) songs so far"
    }

    /// Once for each time that a library is read, and only if the listener wants to know.
    static func follow() {
        guard let status = Streaming.shared.status, status.isReading, let service = status.provider else {
            told = false
            return
        }
        guard !told, Settings.shared.bool("Library.ReadingNotice") else { return }
        told = true
        Notices.show("Reading your library", "Your songs from \(service.name) appear as they are found.", symbol: "arrow.trianglehead.2.clockwise", action: "Accounts") {
            StreamingAccounts.show()
        }
    }
}
