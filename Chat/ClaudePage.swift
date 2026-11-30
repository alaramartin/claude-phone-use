import UIKit
import WebKit

/// Alara's claude.ai, loaded in the chat card. `claude-card.js` covers the
/// page with the card's thread and drives claude.ai's composer; this class
/// loads the page with her sign-in, passes questions and the screenshot to the
/// script, and reports back what the page does.
@MainActor
final class ClaudePage: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    enum State: Equatable {
        case loading
        case ready
        /// claude.ai isn't usable here: not signed in, or it didn't load.
        case unavailable(String)
    }

    let webView: WKWebView
    private(set) var state: State = .loading {
        didSet {
            guard state != oldValue else { return }
            if oldValue == .loading {
                let waiting = waiters
                waiters = []
                for waiter in waiting { waiter.resume(returning: state) }
            }
            onState?(state)
        }
    }

    var onState: ((State) -> Void)?
    /// The height of the card's thread inside the page.
    var onHeight: ((CGFloat) -> Void)?
    /// A finished answer: its index, the question and the answer's text.
    var onAnswer: ((Int, String, String) -> Void)?
    var onCopy: ((Int, String) -> Void)?
    var onAction: ((Int) -> Void)?
    /// "Do it" under answer `index`, with its question and answer.
    var onDoIt: ((Int, String, String) -> Void)?
    var onOpen: ((URL) -> Void)?
    /// claude.ai gave no answer to a question.
    var onFailed: ((Int, String) -> Void)?

    private let world = WKContentWorld.world(name: "card")
    private var started = Date()
    /// How long the page gets to show the composer.
    private let loadLimit: TimeInterval = 15
    private var waiters: [CheckedContinuation<State, Never>] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.suppressesIncrementalRendering = false
        configuration.allowsInlineMediaPlayback = true
        let controller = WKUserContentController()
        configuration.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        if let url = Bundle.main.url(forResource: "claude-card", withExtension: "js"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        {
            controller.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        } else {
            cardLog("PhoneUseChat claude-card.js is missing from the bundle")
        }
        controller.add(WeakHandler(self), contentWorld: world, name: "card")

        webView.customUserAgent = ClaudeAccount.userAgent
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.98, green: 0.976, blue: 0.96, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.isScrollEnabled = false
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        #endif
    }

    /// Puts the shared sign-in into this card's store and loads claude.ai.
    /// Without a stored session it says so straight away.
    func load() {
        started = Date()
        Task {
            let store = webView.configuration.websiteDataStore.httpCookieStore
            let shared = await ClaudeAccount.restore(into: store)
            let own = ClaudeAccount.hasSession(await store.allCookies())
            cardLog("PhoneUseChat claude.ai session: shared %@, card's own %@", shared ? "yes" : "no", own ? "yes" : "no")
            var test = false
            #if DEBUG
            test = ClaudeAccount.testPage != nil
            #endif
            guard shared || own || test else {
                state = .unavailable("not signed in")
                return
            }
            webView.load(URLRequest(url: ClaudeAccount.home))
            try? await Task.sleep(nanoseconds: UInt64(loadLimit * 1_000_000_000))
            if state == .loading {
                cardLog("PhoneUseChat claude.ai showed no composer within %.0f s", loadLimit)
                state = .unavailable("claude.ai didn't load")
            }
        }
    }

    /// The page's state once it is settled, waiting while it loads.
    func settled() async -> State {
        if state != .loading { return state }
        return await withCheckedContinuation { waiters.append($0) }
    }

    /// Attaches the screenshot to the message being written. Returns how it
    /// was attached, or what went wrong.
    func attach(_ image: Data, name: String, type: String) async -> (ok: Bool, detail: String) {
        do {
            let result = try await webView.callAsyncJavaScript(
                "return await window.__card.attach(data, name, type)",
                arguments: ["data": image.base64EncodedString(), "name": name, "type": type],
                in: nil, contentWorld: world)
            let reply = result as? [String: Any] ?? [:]
            let ok = reply["ok"] as? Bool ?? false
            let detail = ok ? (reply["how"] as? String ?? "") : (reply["why"] as? String ?? "no reply")
            return (ok, detail)
        } catch {
            return (false, "script error: \(error.localizedDescription)")
        }
    }

    /// Goes after the first question of each card chat, in the message sent
    /// to claude.ai. The card's thread shows only the question.
    static let firstMessageNote = "Answer in at most three short sentences, plainly."

    /// Sends `question` from claude.ai's composer, with `note` after it, or
    /// `firstMessageNote` when it starts the chat. Returns nil when it went, or why it
    /// didn't.
    func ask(_ question: String, first: Bool, note: String? = nil) async -> String? {
        do {
            let result = try await webView.callAsyncJavaScript(
                "return await window.__card.ask(text, note)",
                arguments: ["text": question, "note": note ?? (first ? Self.firstMessageNote : "")], in: nil, contentWorld: world)
            let reply = result as? [String: Any] ?? [:]
            if reply["ok"] as? Bool == true {
                cardLog("PhoneUseChat question typed into claude.ai by %@", reply["how"] as? String ?? "")
                return nil
            }
            return reply["why"] as? String ?? "no reply"
        } catch {
            return "script error: \(error.localizedDescription)"
        }
    }

    /// Puts the action button with `label` next to Copy under answer `index`.
    func setAction(_ label: String, at index: Int) {
        webView.callAsyncJavaScript(
            "window.__card.setAction(index, label)", arguments: ["index": index, "label": label], in: nil,
            in: world, completionHandler: nil)
    }

    /// Writes this card's claude.ai cookies back to the shared item, so a
    /// session claude.ai refreshed here reaches the app too.
    private func shareCookies() {
        Task {
            let saved = await ClaudeAccount.save(from: webView.configuration.websiteDataStore.httpCookieStore)
            cardLog("PhoneUseChat claude.ai cookies shared back: %@", saved ? "yes" : "no session")
        }
    }

    private func settle(_ new: State) {
        if state == .loading { state = new }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "log":
            cardLog("PhoneUseChat page: %@", body["text"] as? String ?? "")
        case "state":
            let page = body["state"] as? String ?? ""
            cardLog("PhoneUseChat page state %@ at %@ after %.2f s", page, body["path"] as? String ?? "",
                Date().timeIntervalSince(started))
            if page == "ready" {
                settle(.ready)
                shareCookies()
            } else if page == "signedOut" {
                state = .unavailable("not signed in")
            }
        case "report":
            let parts = body.filter { $0.key != "type" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            cardLog("PhoneUseChat page report %@", parts.joined(separator: " "))
        case "height":
            if let height = body["height"] as? Double { onHeight?(CGFloat(height)) }
        case "answered":
            let index = body["index"] as? Int ?? 0
            onAnswer?(index, body["question"] as? String ?? "", body["text"] as? String ?? "")
            shareCookies()
        case "copy":
            onCopy?(body["index"] as? Int ?? 0, body["text"] as? String ?? "")
        case "act":
            onAction?(body["index"] as? Int ?? 0)
        case "doit":
            onDoIt?(body["index"] as? Int ?? 0, body["question"] as? String ?? "", body["text"] as? String ?? "")
        case "open":
            if let link = body["url"] as? String, let url = URL(string: link) { onOpen?(url) }
        case "failed":
            onFailed?(body["index"] as? Int ?? 0, body["why"] as? String ?? "")
        default:
            break
        }
    }

    /// Keeps the web view on claude.ai and its sign-in. Links elsewhere open
    /// in their own app.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url, let host = url.host else { return decisionHandler(.allow) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        if !mainFrame || ClaudeAccount.isClaude(host) || host == ClaudeAccount.home.host || action.navigationType == .other {
            return decisionHandler(.allow)
        }
        cardLog("PhoneUseChat page wanted to leave for %@", host)
        onOpen?(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        cardLog("PhoneUseChat page failed: %@", error.localizedDescription)
        settle(.unavailable("claude.ai didn't load"))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        cardLog("PhoneUseChat page failed to start: %@", error.localizedDescription)
        settle(.unavailable("claude.ai didn't load"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        cardLog("PhoneUseChat page loaded %@ after %.2f s", webView.url?.path ?? "", Date().timeIntervalSince(started))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        cardLog("PhoneUseChat page's web process ended")
        state = .unavailable("claude.ai stopped")
    }
}

/// Holds the page weakly, since the content controller keeps its handlers.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
