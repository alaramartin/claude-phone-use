import SwiftUI
import UIKit
import WebKit

/// Alara's claude.ai, full screen in the app, for signing in once. The
/// sign-in is copied to the chat card through the shared keychain item
/// (`ClaudeAccount`), so the card opens her chats without asking again.
struct ClaudeSignInScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SignInModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(model.signedIn ? "Signed in to Claude" : "Sign in to Claude")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if model.hasCopiedLink {
                    Button("Open copied link") { model.openCopiedLink() }
                        .font(.system(size: 15, weight: .semibold))
                }
                Button("Done") { dismiss() }
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(HomeScreen.ink)
            .tint(HomeScreen.orange)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Text(model.note)
                .font(.system(size: 13))
                .foregroundStyle(HomeScreen.ink.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)

            ClaudeWebView(webView: model.webView)
                .overlay {
                    if let popup = model.popup {
                        VStack(spacing: 0) {
                            HStack {
                                Spacer()
                                Button("Close") { model.closePopup() }
                                    .font(.system(size: 17, weight: .semibold))
                                    .tint(HomeScreen.orange)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            ClaudeWebView(webView: popup)
                        }
                        .background(HomeScreen.cream)
                    }
                }
        }
        .background(HomeScreen.cream.ignoresSafeArea())
        .onAppear { model.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.lookForCopiedLink()
        }
    }
}

@MainActor
private final class SignInModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var signedIn = false
    @Published var hasCopiedLink = false
    /// A sign-in provider's pop-up window, such as Google's. It reports back
    /// to the claude.ai page that opened it, so it has to be a window of its
    /// own rather than a navigation of the page.
    @Published var popup: WKWebView?
    @Published var note = "Use Continue with email. claude.ai sends a code to type here. If the email has a link instead, copy the link and tap Open copied link."

    let webView: WKWebView
    private var watching: Task<Void, Never>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.customUserAgent = ClaudeAccount.userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        webView.isInspectable = true
        #endif
    }

    func start() {
        guard watching == nil else { return }
        lookForCopiedLink()
        Task {
            let store = webView.configuration.websiteDataStore.httpCookieStore
            let restored = await ClaudeAccount.restore(into: store)
            Lab.log("claude: shared session restored=\(restored)")
            webView.load(URLRequest(url: restored ? ClaudeAccount.home : ClaudeAccount.signIn))
        }
        watching = Task {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    deinit { watching?.cancel() }

    /// Copies the session to the card as soon as claude.ai sets it.
    private func check() async {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let saved = await ClaudeAccount.save(from: store)
        if saved != signedIn {
            signedIn = saved
            Lab.log("claude: signed in=\(saved), shared with the card")
            if saved { note = "The chat card uses this sign-in. You can close this." }
        }
    }

    /// Whether something that may be the email's sign-in link is on the
    /// pasteboard. Checking the kind doesn't show the paste prompt; only
    /// reading it does.
    func lookForCopiedLink() {
        hasCopiedLink = UIPasteboard.general.hasURLs || UIPasteboard.general.hasStrings
    }

    func openCopiedLink() {
        guard let url = UIPasteboard.general.url ?? UIPasteboard.general.string.flatMap(URL.init(string:)),
            let host = url.host, ClaudeAccount.isClaude(host)
        else {
            note = "The copied text isn't a claude.ai link."
            return
        }
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView { Lab.log("claude: page \(webView.url?.path ?? "")") }
        Task { await check() }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let window = WKWebView(frame: .zero, configuration: configuration)
        window.customUserAgent = ClaudeAccount.userAgent
        window.navigationDelegate = self
        window.uiDelegate = self
        popup = window
        Lab.log("claude: pop-up opened for \(action.request.url?.host ?? "a blank page")")
        return window
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard webView === popup else { return }
        Lab.log("claude: pop-up closed itself")
        popup = nil
        Task { await check() }
    }

    func closePopup() {
        popup = nil
    }
}

private struct ClaudeWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
