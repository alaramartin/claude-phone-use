import SwiftUI

/// One button that runs `ServiceProbe` and a list of what it found.
struct ServiceProbeView: View {
    @State private var probe = ServiceProbe()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(probe.hasRun ? "Run again" : "Run the test") { probe.run() }
                .disabled(probe.isRunning)

            Text(note)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(probe.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.98, green: 0.976, blue: 0.96).ignoresSafeArea())
    }

    private var note: String {
        if probe.isRunning {
            return "Running. It takes about 30 seconds."
        }
        if probe.localNetworkDenied {
            return "Local Network access was blocked, so the Bonjour part found nothing. Allow it in the prompt or in Settings, Privacy & Security, Local Network, then run the test again."
        }
        if probe.hasRun {
            return "Done. The same lines are in lab.log. If the phone just asked for Local Network access, run the test again now that it has an answer."
        }
        return "The first run makes the phone ask for Local Network access. Allow it, then run the test again."
    }
}
