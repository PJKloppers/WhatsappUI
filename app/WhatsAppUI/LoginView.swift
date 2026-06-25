import SwiftUI
import CoreImage.CIFilterBuiltins

/// Dedicated login screen, shown while the engine is unauthenticated. Modeled on
/// the macOS "About This Mac" panel: a compact, light, content-sized window with
/// a transparent title bar (the floating traffic lights ride over the content).
/// Renders the live WhatsApp linked-device QR payload emitted by the engine
/// (`qr` event) as a scannable code, with the linking steps below.
struct LoginView: View {
    @EnvironmentObject var state: AppState

    // Appearance-independent palette so the panel always reads as the light
    // About-window look regardless of the system theme.
    private let brandGreen = Color(hex: 0x25D366)
    private let titleColor = Color(hex: 0x111111)
    private let subtitleColor = Color(hex: 0x8A8A8E)

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 22) {
                header
                qrCard
                steps
            }
            .padding(.horizontal, 36)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The window itself is the panel (white, rounded, shadowed); see
        // WindowStyle.apply(login:) in WindowEffects.swift.
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("WhatsApp")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(brandGreen)
            Text("Link a device")
                .font(.system(size: 15))
                .foregroundStyle(subtitleColor)
        }
    }

    @ViewBuilder
    private var qrCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.white)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
                .frame(width: 232, height: 232)
                .shadow(color: .black.opacity(0.06), radius: 8, y: 3)

            cardContent
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: state.pairingSucceeded)
        .animation(.easeInOut(duration: 0.25), value: state.qrCode)
    }

    @ViewBuilder
    private var cardContent: some View {
        if state.pairingSucceeded {
            // Reaction shown the moment the phone scans the code.
            VStack(spacing: 14) {
                PairedCheck(color: brandGreen)
                Text("Linked!")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(brandGreen)
            }
        } else if let code = state.qrCode, let image = Self.qrImage(from: code) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: 200, height: 200)
        } else {
            VStack(spacing: 16) {
                SpinnerRing(color: brandGreen)
                Text(statusText)
                    .font(.system(size: 13))
                    .foregroundStyle(subtitleColor)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
        }
    }

    private var statusText: String {
        switch state.auth {
        case .connecting: return "Connecting to WhatsApp…"
        case .loggedOut: return "Session ended. Generating a new code…"
        default: return "Waiting for QR code…"
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            step(1, "Open WhatsApp on your phone")
            step(2, "Tap Menu, then Linked Devices")
            step(3, "Tap Link a Device and scan this code")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text("\(n)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(brandGreen))
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(subtitleColor)
        }
    }

    /// Renders a QR payload string into a crisp CGImage.
    static func qrImage(from string: String) -> CGImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        return context.createCGImage(scaled, from: scaled.extent)
    }
}

/// Continuously rotating arc — the indeterminate loading animation shown while
/// waiting for / generating a QR code and while connecting.
private struct SpinnerRing: View {
    let color: Color
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(
                AngularGradient(colors: [color.opacity(0.1), color], center: .center),
                style: StrokeStyle(lineWidth: 4, lineCap: .round)
            )
            .frame(width: 42, height: 42)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
    }
}

/// Spring-animated success checkmark, the reaction played when the phone scans
/// the code and pairing succeeds.
private struct PairedCheck: View {
    let color: Color
    @State private var shown = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.15))
                .frame(width: 92, height: 92)
                .scaleEffect(shown ? 1 : 0.5)
                .opacity(shown ? 1 : 0)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 60, weight: .semibold))
                .foregroundStyle(color)
                .scaleEffect(shown ? 1 : 0.3)
                .opacity(shown ? 1 : 0)
        }
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) { shown = true }
        }
    }
}
