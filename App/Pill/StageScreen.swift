import SwiftUI
import UIKit

/// What the app shows while the pill is open.
struct StageScreen: View {
    @ObservedObject private var stage = Stage.shared
    @State private var question = ""
    @FocusState private var typing: Bool

    private let pillWidth: CGFloat = 288
    private let windowSide: CGFloat = 124

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pillCenter = pillPosition(in: size)
            ZStack(alignment: .topLeading) {
                Color.black
                CharacterStage()
                    .frame(width: windowSide, height: windowSide)
                    .position(stage.anchor)
                if let backdrop = stage.backdrop {
                    Image(uiImage: backdrop)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                } else {
                    Color(.systemBackground)
                }
                CharacterSprite()
                    .frame(width: windowSide * 0.6, height: windowSide * 0.6)
                    .position(stage.anchor)

                VStack(alignment: .leading, spacing: 8) {
                    pill
                    if let reply = stage.reply {
                        Text(reply)
                            .font(.subheadline)
                            .foregroundStyle(Color(red: 0.16, green: 0.15, blue: 0.14))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(width: pillWidth, alignment: .leading)
                            .background(Color(red: 0.98, green: 0.976, blue: 0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                    }
                }
                .frame(width: pillWidth, alignment: .topLeading)
                .position(x: pillCenter.x, y: pillCenter.y)
            }
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
        .statusBarHidden()
        .onAppear {
            question = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { typing = true }
        }
    }

    private var pill: some View {
        HStack(spacing: 6) {
            TextField("Ask about this", text: $question)
                .focused($typing)
                .submitLabel(.send)
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.16, green: 0.15, blue: 0.14))
                .tint(Color(red: 0.851, green: 0.467, blue: 0.341))
                .onSubmit {
                    stage.ask(question)
                    question = ""
                    typing = true
                }
            Button {
                typing = false
                stage.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(red: 0.4, green: 0.38, blue: 0.36))
                    .frame(width: 24, height: 24)
                    .background(Color.black.opacity(0.07), in: Circle())
            }
            .accessibilityLabel("Close")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(width: pillWidth, height: 40)
        .background(Color(red: 0.98, green: 0.976, blue: 0.96), in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
    }

    /// Centre of the pill and its reply: just under the character, kept on
    /// screen and above the keyboard.
    private func pillPosition(in size: CGSize) -> CGPoint {
        let stackHeight: CGFloat = stage.reply == nil ? 40 : 120
        let x = min(max(stage.anchor.x, pillWidth / 2 + 12), size.width - pillWidth / 2 - 12)
        let lowest = size.height * 0.5 - stackHeight / 2
        var y = stage.anchor.y + 34 + stackHeight / 2
        if y > lowest {
            let above = stage.anchor.y - 34 - stackHeight / 2
            y = above > 70 && above <= lowest ? above : lowest
        }
        return CGPoint(x: x, y: max(y, 60 + stackHeight / 2))
    }
}

/// The character drawn on nothing, for use on the stage.
struct CharacterSprite: UIViewRepresentable {
    func makeUIView(context: Context) -> CharacterView {
        let view = CharacterView(frame: .zero)
        view.showsTile = false
        view.isSteady = true
        return view
    }

    func updateUIView(_ view: CharacterView, context: Context) {}
}
