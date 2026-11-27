import AVFoundation
import SwiftUI
import UIKit

struct LabScreen: View {
    @ObservedObject private var character = FloatingCharacter.shared
    @ObservedObject private var lab = Lab.shared
    @ObservedObject private var tracker = ScreenTracker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                CharacterStage()
                    .frame(width: 112, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Label(character.isFloating ? "Floating" : "In the app", image: "character")
                        .font(.title3.weight(.semibold))
                    Text(character.isPossible ? "Leave the app and the character follows you." : "The floating window isn't ready.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button(character.isFloating ? "Bring back" : "Float now") {
                        character.isFloating ? character.land() : character.float()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.851, green: 0.467, blue: 0.341))
                    .disabled(!character.isPossible && !character.isFloating)
                }
            }

            Picker("Window controls", selection: $character.controlsStyle) {
                Text("All").tag(0)
                Text("Minimal").tag(1)
                Text("None").tag(2)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                Button(tracker.isBroadcasting ? "Stop watching the screen" : "Watch the screen") {
                    BroadcastControl.shared.press()
                }
                .buttonStyle(.borderedProminent)
                .tint(tracker.isBroadcasting ? .gray : Color(red: 0.851, green: 0.467, blue: 0.341))

                BroadcastButton()
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemBackground), in: Circle())

                if let drop = tracker.drop {
                    Text("Last drop \(Int(drop.x)), \(Int(drop.y))")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Menu items") { character.installMenuItems() }
                    Button("Stash") { character.setStashed(true) }
                    Button("Unstash") { character.setStashed(false) }
                    Button("Report") { character.reportCapabilities() }
                    Button("Clear") { character.setTransparent(true) }
                    Button("Tile") { character.setTransparent(false) }
                    Button("Say") { character.say("How about: \u{201C}Sounds good, see you at 7!\u{201D}") }
                    Button("Shrink") { character.shrink(ratio: 6) }
                    Button("Summon in 5 s") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { character.summonApp() }
                    }
                    Button("Open Safari in 3 s") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { AppSwitcher.open("com.apple.mobilesafari") }
                    }
                }
                .buttonStyle(.bordered)
                .font(.footnote)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(lab.lines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                }
                .onChange(of: lab.lines.count) { _, count in
                    proxy.scrollTo(count - 1, anchor: .bottom)
                }
            }
            .padding(8)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(16)
    }
}

/// Shows the character's video layer inside the app.
struct CharacterStage: UIViewRepresentable {
    func makeUIView(context: Context) -> StageView {
        StageView()
    }

    func updateUIView(_ view: StageView, context: Context) {}

    final class StageView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.addSublayer(FloatingCharacter.shared.displayLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            FloatingCharacter.shared.displayLayer.frame = bounds
        }
    }
}
