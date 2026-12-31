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
    }

    private static var names: [Service: String] = [:]
    private(set) static var signedIn: [Service] = []

    /// Reads who is signed in. Unlocking what the keychain keeps can take a moment.
    static func read() {
        Task {
            let found = await Task.detached { Streaming.shared.services }.value
            signedIn = found
            names = names.filter { found.contains($0.key) }
            NotificationCenter.default.post(name: .accountsChanged, object: nil)
        }
    }

    static var accounts: [Account] {
        let statuses = Streaming.shared.statuses
        return Service.allCases.map { service in
            let status = statuses.first { $0.provider == service }
            return Account(service: service, isSignedIn: signedIn.contains(service), state: words(service, signedIn.contains(service), status),
                           isReading: status?.isReading ?? false)
        }
    }

    static func words(_ service: Service, _ isSignedIn: Bool, _ status: ReadingStatus?) -> String {
        guard isSignedIn else { return "Not signed in" }
        let who = names[service].map { "Signed in as \($0)" } ?? "Signed in"
        guard let status else { return who }
        if status.isReading { return StreamingNotices.reading(status, service) }
        if status.readFailed { return "Couldn’t update your library. Showing the last saved copy." }
        return status.songCount > 0 ? "\(who), \(Format.count(status.songCount, "song"))" : who
    }

    /// Asks a service what the listener is called there, which is only shown.
    static func findNames() {
        struct Profile: Decodable { var name: String }
        for service in signedIn where names[service] == nil {
            Task {
                guard let profile = await Streaming.shared.ask(Profile.self, "account", ["provider": service.rawValue]), !profile.name.isEmpty else { return }
                names[service] = profile.name
                NotificationCenter.default.post(name: .accountsChanged, object: nil)
            }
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

    init(inset: CGFloat = 12) {
        self.inset = inset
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
        StreamingAccounts.findNames()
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
        let picture = NSImageView(image: symbol(service.symbol, 20, .medium))
        picture.contentTintColor = account.isSignedIn ? .controlAccentColor : .secondaryLabelColor
        picture.size(32, 32)
        let state = label(account.state, 11, .regular, .secondaryLabelColor)
        state.lineBreakMode = .byWordWrapping
        state.maximumNumberOfLines = 2
        let words = stack(.vertical, 2, [label(service.name, 13, .medium), state])
        words.setHuggingPriority(.init(1), for: .horizontal)
        let button = ActionButton(title: account.isSignedIn ? "Sign Out…" : "Sign In…", image: nil) { [weak self] in
            account.isSignedIn ? StreamingAccounts.signOut(service, from: self?.window) : StreamingAccounts.signIn(service, from: self?.window)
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
