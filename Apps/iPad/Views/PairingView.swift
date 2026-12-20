import PadDeckKit
import SwiftUI
import UIKit

/// First run: scan the Mac's pairing code, or paste its link.
struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var problem: QRScanner.Problem?
    @State private var typedLink = ""

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            let layout = wide ? AnyLayoutBox.horizontal : AnyLayoutBox.vertical
            ScrollView(showsIndicators: false) {
                layout.stack {
                    instructions
                        .frame(maxWidth: 460, alignment: .leading)
                    scanner(side: min(wide ? geometry.size.height * 0.62 : geometry.size.width * 0.7, 520))
                }
                .padding(40)
                .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
            }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(Theme.ai)
                Text("PadDeck").font(.system(size: 34, weight: .bold, design: .rounded))
            }
            Text("Your Mac's stats, controls and coding sessions on this iPad.")
                .font(.system(size: 19, weight: .medium))
                .foregroundColor(Theme.secondary)
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Start the PadDeck agent on your Mac and choose **Pair iPad**, or run `paddeck-agent run --pair`.")
                step(2, "Point this iPad's camera at the code on the Mac's screen.")
                step(3, "No camera handy? Copy the link the Mac shows and paste it here.")
            }
            pasteRow
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(.black)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.ai))
            Text(text)
                .font(.system(size: 16))
                .foregroundColor(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pasteRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("paddeck://pair?…", text: $typedLink)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .font(.system(size: 15, design: .monospaced))
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
                    .onSubmit { use(typedLink) }
                Button("Pair") { use(typedLink) }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.ai))
                    .disabled(typedLink.isEmpty)
                    .opacity(typedLink.isEmpty ? 0.5 : 1)
            }
            if #available(iOS 16.0, *) {
                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first { use(first) }
                }
                .tint(Theme.ai)
                .labelStyle(.titleAndIcon)
            }
        }
    }

    private func scanner(side: CGFloat) -> some View {
        ZStack {
            if let problem {
                VStack(spacing: 14) {
                    Image(systemName: problem == .denied ? "camera.badge.ellipsis" : "camera")
                        .font(.system(size: 42))
                        .foregroundColor(Theme.tertiary)
                    Text(problem == .denied ? "PadDeck may not use the camera." : "No camera available.")
                        .font(.system(size: 17, weight: .semibold))
                    Text(problem == .denied ? "Allow it in Settings, or paste the link instead." : "Paste the pairing link instead.")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.secondary)
                    if problem == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") { UIApplication.shared.open(url) }
                            .foregroundColor(Theme.ai)
                    }
                }
                .padding(30)
            } else {
                QRScanner(onCode: { use($0) }, onProblem: { problem = $0 })
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Theme.ai.opacity(0.9), style: StrokeStyle(lineWidth: 3, dash: [26, 14]))
                    .padding(side * 0.12)
            }
        }
        .frame(width: side, height: side)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.card))
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.border))
    }

    private func use(_ text: String) {
        do {
            model.pendingLink = try PairingLink(string: text)
            typedLink = ""
        } catch {
            model.show("That isn't a PadDeck pairing link.", isError: true)
        }
    }
}

/// Side by side in landscape, stacked in portrait (iOS 15 has no `AnyLayout`).
enum AnyLayoutBox {
    case horizontal, vertical

    @ViewBuilder
    func stack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        switch self {
        case .horizontal: HStack(alignment: .center, spacing: 60) { content() }
        case .vertical: VStack(alignment: .center, spacing: 40) { content() }
        }
    }
}

/// Confirms a pairing link before the iPad trusts the Mac in it.
struct PairConfirmView: View {
    let link: PairingLink
    @EnvironmentObject private var model: AppModel
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 54, weight: .medium))
                .foregroundColor(Theme.ai)
                .padding(.top, 10)
            Text("Pair with “\(link.agentName)”?")
                .font(.system(size: 26, weight: .bold))
                .multilineTextAlignment(.center)
            Text("This iPad will show the Mac's stats and can control it. Only pair with your own Mac.")
                .font(.system(size: 16))
                .foregroundColor(Theme.secondary)
                .multilineTextAlignment(.center)
            Text(link.hosts.joined(separator: " · "))
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Theme.tertiary)
            if let current = model.mac, current.agentID != link.agentID {
                Label("This replaces the pairing with “\(current.name)”.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.warning)
            }
            if let error {
                Text(error)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.bad)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                Button {
                    model.pendingLink = nil
                } label: {
                    Text("Cancel").frame(maxWidth: .infinity).frame(height: 52)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1)))
                }
                Button {
                    Task { await pair() }
                } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView().tint(.black) }
                        Text(working ? "Pairing…" : "Pair")
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.ai))
                }
                .disabled(working)
                .accessibilityIdentifier("confirmPair")
            }
            .font(.system(size: 17, weight: .semibold))
            .buttonStyle(.plain)
        }
        .padding(32)
        .foregroundColor(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardRaised.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(working)
    }

    private func pair() async {
        working = true
        error = nil
        do {
            try await model.pair(using: link)
            model.show("Paired with \(link.agentName).")
        } catch {
            self.error = error.localizedDescription
        }
        working = false
    }
}
