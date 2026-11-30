import SwiftUI
import UIKit
import UserNotifications

/// The app's only screen: what it does, how to set up the shortcut, and a
/// button that shows the chat card for this screen.
struct HomeScreen: View {
    static let cream = Color(red: 0.98, green: 0.976, blue: 0.96)
    static let ink = Color(red: 0.16, green: 0.15, blue: 0.14)
    static let orange = Color(red: 0.851, green: 0.467, blue: 0.341)

    private let steps = [
        "Get Current App",
        "If Current App's Bundle Identifier has any value",
        "Open App: Current App",
        "Otherwise: Go to Home Screen",
        "After End If: Take Screenshot",
        "Ask Claude about a screenshot",
        "Add it to Control Center: +, Add a Control, Shortcut, choose Ask Claude",
    ]

    private let keyboardSteps = [
        "Settings, General, Keyboard, Keyboards, Add New Keyboard, Claude Phone",
        "In any text field, tap the globe key until Claude Phone shows",
        "Tap Insert to type Claude's latest answer",
    ]

    @State private var notifications = "Checking notifications"
    @State private var trying = false
    @State private var probing = false
    @State private var linking = false
    @State private var signingIn = false

    var body: some View {
        ScrollView {
            setup
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: 520, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { tryBar }
        .foregroundStyle(Self.ink)
        .background(Self.cream.ignoresSafeArea())
        .task {
            if !ClaudeAccount.hasSession(ClaudeAccount.storedCookies()) { signingIn = true }
            await checkNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await checkNotifications() }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Character()
                    .frame(width: 64, height: 64)
                Text("Claude Phone")
                    .font(.system(size: 28, weight: .bold))
            }
            .padding(.top, 12)

            Text("Ask about whatever is on your screen. Claude reads it and answers in a card over the app you're in.")
                .font(.system(size: 17))
                .foregroundStyle(Self.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)

            Text("Set it up")
                .font(.system(size: 20, weight: .semibold))
                .padding(.top, 30)
            Text("In Shortcuts, make a shortcut called Ask Claude with these actions:")
                .font(.system(size: 15))
                .foregroundStyle(Self.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            stepList(steps)
                .padding(.top, 14)

            Text("Type answers anywhere")
                .font(.system(size: 20, weight: .semibold))
                .padding(.top, 26)
            Text("The Claude Phone keyboard types Claude's latest answer into any text field.")
                .font(.system(size: 15))
                .foregroundStyle(Self.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            stepList(keyboardSteps)
                .padding(.top, 14)

            Text("Your Claude account")
                .font(.system(size: 20, weight: .semibold))
                .padding(.top, 26)
            Text("Signed in, the card is your claude.ai chat, with the screenshot attached to the first message. Signed out, Apple's on-device model answers.")
                .font(.system(size: 15))
                .foregroundStyle(Self.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Button("Sign in to Claude") { signingIn = true }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Self.orange)
                .padding(.top, 12)
                .fullScreenCover(isPresented: $signingIn) { ClaudeSignInScreen() }

            Button("Developer services test") { probing = true }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Self.orange)
                .padding(.top, 26)
                .sheet(isPresented: $probing) { ServiceProbeView() }

            Button("Phone link") { linking = true }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Self.orange)
                .padding(.top, 14)
                .sheet(isPresented: $linking) { PhoneLinkScreen() }
        }
    }

    private var tryBar: some View {
        VStack(spacing: 0) {
            Button(action: tryTheCard) {
                Text(trying ? "Reading the screen…" : "Try the card")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Self.orange, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .disabled(trying)

            Text("\(notifications). \(Brain.modelStatus.prefix(1).uppercased() + Brain.modelStatus.dropFirst()).")
                .font(.system(size: 13))
                .foregroundStyle(Self.ink.opacity(0.5))
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(Self.cream.ignoresSafeArea())
    }

    private func stepList(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1).")
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Self.orange)
                        .frame(width: 22, alignment: .trailing)
                    Text(step)
                        .font(.system(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func checkNotifications() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifications = "Notifications are allowed"
        case .denied: notifications = "Notifications are off in Settings"
        default: notifications = "Notifications haven't been allowed yet"
        }
    }

    /// Takes a picture of this screen and raises the chat banner for it, the
    /// same way the shortcut does.
    private func tryTheCard() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
        else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let png = image.pngData() else { return }
        trying = true
        Task {
            await Ask.about(png)
            trying = false
        }
    }
}

/// The animated character, drawn without its tile.
private struct Character: UIViewRepresentable {
    func makeUIView(context: Context) -> CharacterView {
        let view = CharacterView(frame: .zero)
        view.showsTile = false
        return view
    }

    func updateUIView(_ view: CharacterView, context: Context) {}
}
