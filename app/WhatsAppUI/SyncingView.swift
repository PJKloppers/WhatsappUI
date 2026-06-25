import SwiftUI

/// Shown right after pairing while the engine downloads message history from
/// WhatsApp. Driven by the engine's `sync` events (start / progress / done).
struct SyncingView: View {
    @EnvironmentObject var state: AppState
    @State private var pulse = false

    private var progress: Double? {
        guard state.syncTotal > 0 else { return nil }
        return min(1, Double(state.syncCount) / Double(state.syncTotal))
    }

    var body: some View {
        ZStack {
            // Desktop refracts through here too.
            LiquidGlassBackground(diffusion: 0)
                .ignoresSafeArea()
            LinearGradient(colors: [Theme.brandGreen.opacity(0.18), .clear],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 26) {
                logo
                VStack(spacing: 8) {
                    Text("Downloading your messages")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text("Keep WhatsApp open on your phone until this finishes.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }

                progressArea

                Text(countText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
            .padding(44)
            .frame(maxWidth: 460)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(.white.opacity(0.4), lineWidth: 1)
            )
            .padding(40)
        }
        .onAppear { pulse = true }
    }

    private var logo: some View {
        ZStack {
            Circle().fill(Theme.brandGreen.gradient)
                .frame(width: 86, height: 86)
                .shadow(color: Theme.brandGreen.opacity(0.4), radius: 16, y: 6)
                .scaleEffect(pulse ? 1.05 : 0.95)
                .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: pulse)
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(pulse ? 360 : 0))
                .animation(.linear(duration: 2.2).repeatForever(autoreverses: false), value: pulse)
        }
    }

    @ViewBuilder
    private var progressArea: some View {
        if let progress {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(Theme.brandGreen)
                .frame(width: 280)
        } else {
            ProgressView()
                .progressViewStyle(.linear)
                .tint(Theme.brandGreen)
                .frame(width: 280)
        }
    }

    private var countText: String {
        if state.syncTotal > 0 {
            return "\(state.syncCount) of ~\(state.syncTotal) messages"
        }
        if state.syncCount > 0 {
            return "\(state.syncCount) messages synced"
        }
        return "Starting sync…"
    }
}
