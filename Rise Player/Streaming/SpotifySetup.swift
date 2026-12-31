import AppKit
import WebKit

/// Sets up Spotify's own player, the second half of signing in to Spotify: the listener's own key, and then picking
/// this Mac in Spotify on a phone. The key comes from Spotify's page, whose terms are shown here; the page itself only
/// appears when it wants something else.
final class SpotifySetupView: NSView {
    struct Step: Decodable {
        var stage: String
        var terms: [Block]
        var action: String
        var key: String
    }

    struct Block: Decodable {
        struct Part: Decodable { var text: String; var isBold: Bool; var link: String? }
        var heading: Int
        var id: String
        var indent: Int
        var marker: String
        var parts: [Part]
    }

    private struct KeyPage: Decodable { var url: String; var script: String; var look: String }

    private let done: () -> Void
    private let cancelled: () -> Void
    private let status = StatusView()
    private let web = SignInSheet.makeWeb()
    private let pageHolder = NSView()
    private let termsHolder = NSView()
    private let terms = NSTextView.scrollableTextView()
    private let accepts = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var accept: ActionButton!
    private var action = ""
    private var page: KeyPage?
    private var keyTimer: Timer?
    private var statusTimer: Timer?
    private var isLooking = false
    private var isStopped = false

    init(done: @escaping () -> Void, cancelled: @escaping () -> Void) {
        self.done = done
        self.cancelled = cancelled
        super.init(frame: .zero)
        makePage()
        makeTerms()
        add(pageHolder, termsHolder, status)
        for panel in [pageHolder, termsHolder, status] { panel.fill(self) }
        show(panel: status)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makePage() {
        let words = label("Spotify needs one more thing.", 13, .medium)
        let go = ActionButton(title: "Continue", image: nil) { [weak self] in self?.openPage() }
        go.bezelStyle = .push
        pageHolder.add(words, web, go)
        activate(words.topAnchor.constraint(equalTo: pageHolder.topAnchor), words.leadingAnchor.constraint(equalTo: pageHolder.leadingAnchor, constant: 20),
                 go.centerYAnchor.constraint(equalTo: words.centerYAnchor), go.trailingAnchor.constraint(equalTo: pageHolder.trailingAnchor, constant: -20),
                 web.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 12), web.leadingAnchor.constraint(equalTo: pageHolder.leadingAnchor),
                 web.trailingAnchor.constraint(equalTo: pageHolder.trailingAnchor), web.bottomAnchor.constraint(equalTo: pageHolder.bottomAnchor))
    }

    private func makeTerms() {
        let text = terms.documentView as! NSTextView
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 14, height: 12)
        terms.drawsBackground = false
        terms.borderType = .noBorder
        accepts.target = self
        accepts.action = #selector(ticked)
        accept = ActionButton(title: "Accept", image: nil) { [weak self] in self?.acceptTerms() }
        accept.bezelStyle = .push
        accept.keyEquivalent = "\r"
        termsHolder.add(terms, accepts, accept)
        activate(terms.topAnchor.constraint(equalTo: termsHolder.topAnchor), terms.leadingAnchor.constraint(equalTo: termsHolder.leadingAnchor, constant: 6),
                 terms.trailingAnchor.constraint(equalTo: termsHolder.trailingAnchor), terms.bottomAnchor.constraint(equalTo: accept.topAnchor, constant: -12),
                 accepts.leadingAnchor.constraint(equalTo: termsHolder.leadingAnchor, constant: 20), accepts.centerYAnchor.constraint(equalTo: accept.centerYAnchor),
                 accept.trailingAnchor.constraint(equalTo: termsHolder.trailingAnchor, constant: -20), accept.bottomAnchor.constraint(equalTo: termsHolder.bottomAnchor))
    }

    @objc private func ticked() { accept.isEnabled = accepts.state == .on }

    private func show(panel: NSView) {
        for view in [pageHolder, termsHolder, status] { view.isHidden = view !== panel }
    }

    // MARK: Going on

    func start() {
        if Streaming.shared.call("soloist.status") as? String ?? "off" == "off" { return begin() }
        // It may not have been needed yet.
        Streaming.shared.call("soloist.retry")
        followStatus()
    }

    func stop() {
        isStopped = true
        [keyTimer, statusTimer].forEach { $0?.invalidate() }
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    private func begin() {
        say("Connecting to Spotify…")
        if page == nil {
            guard let found = Streaming.shared.call(KeyPage.self, "soloist.keyPage") else { return trouble("Couldn’t reach Spotify. Check your connection.") }
            page = found
            web.configuration.userContentController.addUserScript(WKUserScript(source: found.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        openPage()
    }

    private func openPage() {
        guard let page, let url = URL(string: page.url) else { return }
        say("Connecting to Spotify…")
        web.load(URLRequest(url: url))
        followPage()
    }

    private func followPage() {
        keyTimer?.invalidate()
        keyTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    private func leavePage() {
        keyTimer?.invalidate()
        keyTimer = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    private func look() {
        guard !isLooking, !isStopped, let page else { return }
        isLooking = true
        Task {
            defer { isLooking = false }
            // The page can be on its way elsewhere. The next look comes soon.
            guard let found = try? await web.evaluateJavaScript(page.look), JSONSerialization.isValidJSONObject(found),
                  let step = await Streaming.shared.ask(Step.self, "soloist.lookAtKey", ["look": Core.text(found)]),
                  !isStopped, keyTimer?.isValid == true else { return }
            follow(step)
        }
    }

    func follow(_ step: Step) {
        switch step.stage {
        case "page": show(panel: pageHolder)
        case "developerTerms", "spotifyTerms":
            keyTimer?.invalidate()
            action = step.action
            accepts.title = step.stage == "developerTerms" ? "I accept the Spotify Developer Terms" : "I accept the Spotify Terms of Use"
            accepts.state = .off
            accept.isEnabled = false
            let text = terms.documentView as! NSTextView
            text.textStorage?.setAttributedString(Self.text(of: step.terms))
            text.scrollToBeginningOfDocument(nil)
            show(panel: termsHolder)
        case "working": web.evaluateJavaScript(step.action)
        case "needsPremium":
            leavePage()
            trouble("You need Spotify Premium.")
        case "ready":
            leavePage()
            setUp(step.key)
        default: say("Connecting to Spotify…")
        }
    }

    /// The terms as Spotify's page has them, in the app's own type.
    static func text(of blocks: [Block]) -> NSAttributedString {
        let all = NSMutableAttributedString()
        for block in blocks {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = block.indent > 0 ? 6 : 10
            style.paragraphSpacingBefore = block.heading > 1 ? 10 : 0
            let left = CGFloat(block.indent) * 24
            style.headIndent = left
            style.firstLineHeadIndent = max(0, left - 24)
            style.tabStops = [NSTextTab(textAlignment: .left, location: left)]
            let size: CGFloat = [1: 20, 2: 16, 3: 14][block.heading] ?? (block.heading > 0 ? 13 : 13)
            func attributes(_ bold: Bool) -> [NSAttributedString.Key: Any] {
                [.font: Typeface.font(size, bold || block.heading > 0 ? .semibold : .regular), .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
            }
            if block.indent > 0 { all.append(NSAttributedString(string: block.marker + "\t", attributes: attributes(false))) }
            for part in block.parts {
                var look = attributes(part.isBold)
                // Those to another place in the text have nowhere to go here.
                if let link = part.link.flatMap(URL.init(string:)), link.scheme == "https", link.fragment == nil { look[.link] = link }
                all.append(NSAttributedString(string: part.text, attributes: look))
            }
            all.append(NSAttributedString(string: "\n", attributes: attributes(false)))
        }
        return all
    }

    /// Ticks the same box on Spotify's page, and presses the button there.
    private func acceptTerms() {
        guard accepts.state == .on else { return }
        say("Connecting to Spotify…")
        web.evaluateJavaScript(action) { [weak self] _, _ in MainActor.assumeIsolated { if self?.isStopped == false { self?.followPage() } } }
    }

    private func setUp(_ key: String) {
        say("Downloading…")
        Task {
            let answer = try? await Streaming.shared.ask("soloist.setUp", ["key": key])
            guard !isStopped else { return }
            let problem = answer.map { Core.object($0) as? String } ?? "run"
            switch problem {
            case nil: followStatus()
            case "unsupported": trouble("Spotify doesn’t support this Mac.")
            case "download": trouble("Couldn’t download it. Check your connection.")
            case "run": trouble("Spotify couldn’t start.")
            default: trouble("Something went wrong. Try again.")
            }
        }
    }

    private func followStatus() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lookAtStatus() } }
        lookAtStatus()
    }

    private func lookAtStatus() { show(status: Streaming.shared.call("soloist.status") as? String ?? "failed") }

    func show(status now: String) {
        let again = ("Start Again", { [weak self] in
            self?.statusTimer?.invalidate()
            self?.begin()
        } as () -> Void)
        switch now {
        case "ready":
            statusTimer?.invalidate()
            done()
        case "pairing":
            guard status.more.arrangedSubviews.isEmpty else { return }
            for (index, words) in ["Play a song in Spotify on your phone", "Tap the devices button", "Choose Rise Media Player"].enumerated() {
                let row = stack(.horizontal, 10, [NSImageView(image: symbol("\(index + 1).circle.fill", 18)), label(words)])
                status.more.addArrangedSubview(row)
            }
            show(panel: status)
            status.show("Choose this Mac on your phone", "Your phone and Mac need to be on the same network.", symbol: "iphone.gen3.radiowaves.left.and.right", buttons: [again])
        case "off":
            statusTimer?.invalidate()
            trouble("Something went wrong. Try again.")
        case "failed":
            statusTimer?.invalidate()
            say("Something went wrong", "Try setting it up again.", symbol: "exclamationmark.triangle", buttons: [again])
        default: say("Starting…")
        }
    }

    private func say(_ title: String, _ message: String = "", symbol: String? = nil, buttons: [(String, () -> Void)] = []) {
        status.more.arrangedSubviews.forEach { $0.removeFromSuperview() }
        show(panel: status)
        status.show(title, message, symbol: symbol, buttons: buttons)
    }

    private func trouble(_ why: String) {
        say("Couldn’t set up Spotify", why, symbol: "exclamationmark.triangle", buttons: [("Try Again", { [weak self] in self?.begin() })])
    }
}
