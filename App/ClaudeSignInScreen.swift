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
        Task { await check() }
    }

    /// Sign-in providers open their page as a pop-up. It loads in this view.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = action.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }
}

private struct ClaudeWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
