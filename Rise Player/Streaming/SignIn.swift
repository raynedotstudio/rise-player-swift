import AppKit
import WebKit

/// A service's own sign-in page, in a sheet. The core says what to open and what each look at it means; what the
/// listener types goes to the service alone.
final class SignInSheet: NSViewController, WKNavigationDelegate, WKUIDelegate {
    enum Stage: Equatable { case connecting, page, checking, planUnknown, alreadySignedIn, needsPremium, failed(String) }

    struct Page: Decodable {
        var url: String
        var script: String
        var probe: String
        var cookiesOf: String
        var sites: [String]
    }

    private struct Step: Decodable { var stage: String }

    private let service: Service
    private let web: WKWebView
    private var popup: WKWebView?
    private let status = StatusView()
    private let content = NSView()
    private var page: Page?
    private var session: Any?
    private var timer: Timer?
    private(set) var stage = Stage.connecting
    private var isLooking = false
    private var isClosed = false
    /// The page that is being left still has the old account, so nothing is read before the next one is there.
    private var isLeaving = false
    private var setup: SpotifySetupView?
    private var isDone = false

    private static var wasShown = false

    /// As above, for what earlier versions left. Who is signed in is kept elsewhere.
    static func tidy() {
        guard !wasShown, !Folders.isAside, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first, let id = Bundle.main.bundleIdentifier else { return }
        let folder = caches.appendingPathComponent(id).appendingPathComponent("WebKit")
        DispatchQueue.global(qos: .background).async { try? FileManager.default.removeItem(at: folder) }
    }

    static func show(_ service: Service, from window: NSWindow? = nil) {
        wasShown = true
        guard let host = window ?? RootViewController.current?.view.window else { return }
        let sheet = SignInSheet(service)
        host.beginSheet(NSWindow(contentViewController: sheet))
        sheet.start()
    }

    init(_ service: Service) {
        self.service = service
        web = Self.makeWeb()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// It keeps who is signed in where the services' players look.
    static func makeWeb() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        configuration.websiteDataStore = .default()
        return WKWebView(frame: .zero, configuration: configuration)
    }

    override func loadView() {
        view = NSView()
        let title = label(service == .spotify ? service.name : "Sign in to \(service.name)", 15, .semibold)
        let cancel = ActionButton(title: "Cancel", image: nil) { [weak self] in self?.close() }
        cancel.bezelStyle = .push
        cancel.keyEquivalent = "\u{1b}"
        let logo = NSImageView(image: ServiceLogo.image(service.rawValue, 24) ?? NSImage())
        logo.setAccessibilityElement(false)
        view.add(logo, title, content, cancel)
        activate(logo.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), logo.centerYAnchor.constraint(equalTo: title.centerYAnchor))
        content.add(web, status)
        web.fill(content)
        status.fill(content)
        web.navigationDelegate = self
        web.uiDelegate = self
        // The pages are tall, but the sheet stays within a small window.
        let room = (RootViewController.current?.view.window?.frame.height ?? 700) - 60
        activate(view.widthAnchor.constraint(equalToConstant: 560), view.heightAnchor.constraint(equalToConstant: min(660, max(440, room))),
                 title.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), title.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 8),
                 content.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12), content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 content.trailingAnchor.constraint(equalTo: view.trailingAnchor), content.bottomAnchor.constraint(equalTo: cancel.topAnchor, constant: -12),
                 cancel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20), cancel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16))
        show(.connecting)
    }

    // MARK: What is shown

    func show(_ stage: Stage) {
        self.stage = stage
        let name = service.name
        web.isHidden = stage != .page
        status.isHidden = stage == .page
        let other = ("Use Another Account", { [weak self] in self?.useOtherAccount() ?? () })
        switch stage {
        case .connecting: status.show("Connecting to \(name)…")
        case .page: break
        case .checking: status.show("Checking your account…")
        case .planUnknown: status.show("Checking your account…", "Couldn’t check your Spotify plan yet. Trying again in a moment.")
        case .alreadySignedIn:
            status.show("You’re still signed in to \(name)", symbol: "person.crop.circle.badge.checkmark",
                        buttons: [("Continue", { [weak self] in self?.finish() }), other])
        case .needsPremium:
            status.show("This account needs Spotify Premium", "Spotify songs only play with a Premium account.", symbol: "info.circle", buttons: [other])
        case .failed(let why):
            status.show("Couldn’t connect to \(name)", why, symbol: "exclamationmark.triangle", buttons: [("Try Again", { [weak self] in self?.start() })])
        }
    }

    // MARK: The page

    func start() {
        guard Streaming.isOnline else { return show(.failed(OnlinePlayback.unreachable)) }
        if page == nil {
            guard let found = Streaming.shared.call(Page.self, "beginSignIn", ["provider": service.rawValue]) else {
                return show(.failed("The streaming services can’t be reached."))
            }
            page = found
            if !found.script.isEmpty {
                web.configuration.userContentController.addUserScript(WKUserScript(source: found.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            }
        }
        openPage()
    }

    private func openPage() {
        guard let page, let url = URL(string: page.url) else { return }
        isLeaving = true
        stopLooking()
        show(.connecting)
        web.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === web else { return }
        // The old page is gone from here on, and with it the old account.
        if isLeaving {
            isLeaving = false
            session = nil
            Streaming.shared.call("leaveSignInPage")
        }
        guard timer == nil, setup == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A redirect cancels what it replaces.
        guard webView === web, (error as NSError).code != NSURLErrorCancelled, (error as NSError).domain == NSURLErrorDomain else { return }
        stopLooking()
        show(.failed(OnlinePlayback.unreachable))
    }

    /// Some ways to sign in open a window of their own, which is shown over the page.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        popup?.removeFromSuperview()
        let made = WKWebView(frame: .zero, configuration: configuration)
        made.uiDelegate = self
        content.add(made)
        made.fill(content)
        popup = made
        return made
    }

    func webViewDidClose(_ webView: WKWebView) {
        webView.removeFromSuperview()
        if webView === popup { popup = nil }
    }

    private func stopLooking() {
        timer?.invalidate()
        timer = nil
    }

    private var isWaiting: Bool {
        switch stage {
        case .alreadySignedIn, .needsPremium, .failed: true
        default: false
        }
    }

    /// Hands what the page has to the core, which says what to do next.
    private func look() {
        guard !isLooking, !isLeaving, !isClosed, setup == nil, !isWaiting, let page else { return }
        isLooking = true
        Task {
            defer { isLooking = false }
            let found = try? await web.evaluateJavaScript(page.probe) as? String
            let look: JSON = ["url": web.url?.absoluteString ?? "", "found": found ?? NSNull(), "cookies": await cookies(of: page.cookiesOf)]
            guard let data = try? await Streaming.shared.ask("lookAtSignIn", ["provider": service.rawValue, "look": look]),
                  !isLeaving, !isClosed, !isWaiting else { return }
            follow(data)
        }
    }

    func follow(_ data: Data) {
        guard let step = try? Core.decode(Step.self, data) else { return }
        session = (Core.object(data) as? JSON)?["session"].flatMap { $0 is NSNull ? nil : $0 }
        switch step.stage {
        case "page": if stage != .page { show(.page) }
        case "checking": if stage != .checking { show(.checking) }
        case "planUnknown": show(.planUnknown)
        case "needsPremium":
            stopLooking()
            show(.needsPremium)
        case "alreadySignedIn":
            stopLooking()
            show(.alreadySignedIn)
        case "signedIn": finish()
        default: break
        }
    }

    private func cookies(of address: String) async -> [String: String] {
        guard let host = URL(string: address)?.host else { return [:] }
        var found: [String: String] = [:]
        for cookie in await web.configuration.websiteDataStore.httpCookieStore.allCookies() where Self.belongs(cookie.domain, to: host) {
            found[cookie.name] = cookie.value
        }
        return found
    }

    static func belongs(_ domain: String, to host: String) -> Bool {
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        return host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare))
    }

    /// Signs the service's page out, so that it asks who to sign in.
    private func useOtherAccount() {
        guard let page else { return }
        isLeaving = true
        show(.connecting)
        Task {
            let store = web.configuration.websiteDataStore
            let hosts = page.sites.compactMap { URL(string: $0)?.host }
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            // Records go by the site's plain name, as `spotify.com`.
            let records = await store.dataRecords(ofTypes: types).filter { record in hosts.contains { $0 == record.displayName || $0.hasSuffix("." + record.displayName) } }
            await store.removeData(ofTypes: types, for: records)
            if !isClosed { openPage() }
        }
    }

    // MARK: The end

    /// Nobody is signed in to Spotify until its player is set up too.
    private func finish() {
        stopLooking()
        guard session != nil else { return }
        let needsSetup = service == .spotify && Streaming.shared.call("soloist.status") as? String != "unsupported"
        guard needsSetup else { return keep() }
        guard setup == nil else { return }
        // Left open, its page would show up in Spotify as another device to play on.
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        web.isHidden = true
        status.isHidden = true
        let setup = SpotifySetupView(done: { [weak self] in self?.keep() }, cancelled: { [weak self] in self?.close() })
        self.setup = setup
        content.add(setup)
        setup.fill(content)
        setup.start()
    }

    private func keep() {
        guard let session else { return }
        isDone = true
        Streaming.shared.call("signIn", ["session": session])
        close()
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        stopLooking()
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        setup?.stop()
        // What its pages left to load faster the next time takes more room than all else, and is seldom of use again.
        web.configuration.websiteDataStore.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {}
        // Half a setup is of no use.
        if setup != nil, !isDone { Streaming.shared.call("soloist.forget") }
        if let window = view.window { window.sheetParent?.endSheet(window) }
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

/// A line of what goes on, with what can be done about it.
final class StatusView: NSView {
    private let wheel = NSProgressIndicator()
    private let picture = NSImageView()
    private let title = label("", 17, .semibold)
    private let words = label("", 13, .regular, .secondaryLabelColor)
    private let buttons = stack(.horizontal, 8, [])
    let more = stack(.vertical, 10, [])

    init() {
        super.init(frame: .zero)
        wheel.style = .spinning
        wheel.isDisplayedWhenStopped = false
        picture.contentTintColor = .secondaryLabelColor
        for field in [title, words] {
            field.alignment = .center
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 4
            field.preferredMaxLayoutWidth = 400
        }
        let column = stack(.vertical, 12, [wheel, picture, title, words, more, buttons])
        column.alignment = .centerX
        column.detachesHiddenViews = true
        add(column)
        activate(column.centerXAnchor.constraint(equalTo: centerXAnchor), column.centerYAnchor.constraint(equalTo: centerYAnchor),
                 column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, _ message: String = "", symbol name: String? = nil, buttons actions: [(String, () -> Void)] = []) {
        if title.stringValue != text {
            title.stringValue = text
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text])
        }
        words.stringValue = message
        words.isHidden = message.isEmpty
        picture.isHidden = name == nil
        picture.image = name.map { symbol($0, 40, .light) }
        wheel.isHidden = name != nil
        name == nil ? wheel.startAnimation(nil) : wheel.stopAnimation(nil)
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, action) in actions.enumerated().reversed() {
            let button = ActionButton(title: action.0, image: nil, handler: action.1)
            button.bezelStyle = .push
            if index == 0 { button.keyEquivalent = "\r" }
            buttons.addArrangedSubview(button)
        }
        buttons.isHidden = actions.isEmpty
        more.isHidden = more.arrangedSubviews.isEmpty
    }
}
