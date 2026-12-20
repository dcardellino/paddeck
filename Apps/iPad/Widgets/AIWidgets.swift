import PadDeckKit
import SwiftUI

extension SessionState {
    var label: String {
        switch self {
        case .working: "Working"
        case .needsPermission: "Needs permission"
        case .waitingForInput: "Your turn"
        case .idle: "Idle"
        case .ended: "Ended"
        }
    }

    var color: Color {
        switch self {
        case .working: Theme.cpu
        case .needsPermission: Theme.ai
        case .waitingForInput: Theme.good
        case .idle, .ended: Theme.tertiary
        }
    }
}

/// Live coding-agent sessions on the Mac.
struct SessionsWidget: View {
    let size: CGSize
    @EnvironmentObject private var live: LiveSessions
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let snapshot = live.snapshot
        let active = snapshot.sessions.filter { $0.state != .ended }
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    WidgetHeader(title: "Claude Code", symbol: "sparkles", tint: Theme.ai)
                    if !active.isEmpty {
                        let working = active.filter { $0.state == .working }.count
                        let waiting = active.filter { $0.state == .waitingForInput || $0.state == .needsPermission }.count
                        Text("\(working) working · \(waiting) waiting")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Theme.tertiary)
                    }
                }
                if snapshot.sessions.isEmpty {
                    emptyState(hooksInstalled: snapshot.hooksInstalled)
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 10) {
                                ForEach(snapshot.sessions) { session in
                                    SessionRow(session: session, now: context.date, roomy: size.width > 480)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func emptyState(hooksInstalled: Bool) -> some View {
        Spacer()
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: hooksInstalled ? "moon.zzz" : "link.badge.plus")
                .font(.system(size: 28))
                .foregroundColor(Theme.tertiary)
            if !model.isConnected {
                Text("Not connected").font(.system(size: 17, weight: .semibold))
            } else if hooksInstalled {
                Text("No sessions yet").font(.system(size: 17, weight: .semibold))
                Text("Start Claude Code on the Mac; its sessions show up here.")
                    .font(.system(size: 14)).foregroundColor(Theme.secondary)
            } else {
                Text("Connect Claude Code").font(.system(size: 17, weight: .semibold))
                Text("On the Mac, run `paddeck-agent hooks install` (or use the menu-bar app) to see sessions and answer permission prompts here.")
                    .font(.system(size: 14)).foregroundColor(Theme.secondary)
            }
        }
        Spacer()
    }
}

struct SessionRow: View {
    let session: AISession
    let now: Date
    let roomy: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StatusDot(state: session.state)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(session.project).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    Text(session.state.label + (session.state == .working ? session.currentTool.map { " · \($0)" } ?? "" : ""))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(session.state.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(session.state.color.opacity(0.15)))
                    Spacer(minLength: 4)
                    Text(Format.relative(session.updatedAt, now: now))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundColor(Theme.tertiary)
                }
                if let text = session.lastMessage ?? session.lastPrompt {
                    Text(text)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.secondary)
                        .lineLimit(roomy ? 2 : 1)
                }
                if roomy, let model = session.model {
                    Text(model)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.tertiary)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.cardRaised))
        .opacity(session.state == .ended ? 0.55 : 1)
    }
}

struct StatusDot: View {
    let state: SessionState
    @State private var pulse = false

    var body: some View {
        ZStack {
            if state == .working || state == .needsPermission {
                Circle()
                    .fill(state.color.opacity(0.35))
                    .frame(width: 18, height: 18)
                    .scaleEffect(pulse ? 1.2 : 0.6)
                    .opacity(pulse ? 0 : 1)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulse)
            }
            Circle().fill(state.color).frame(width: 9, height: 9)
        }
        .frame(width: 18, height: 18)
        .onAppear { pulse = true }
    }
}

/// Claude Code is asking for permission: answer on the iPad, or hand it back to the Mac's terminal.
struct PermissionPrompt: View {
    let request: PermissionRequest
    let queued: Int
    @EnvironmentObject private var model: AppModel
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundColor(Theme.ai)
                Text("\(request.tool.displayName) · \(request.project)")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(Theme.secondary)
                Spacer()
                if queued > 1 {
                    Text("1 of \(queued)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.tertiary)
                }
            }
            Text("Allow \(request.toolName)?")
                .font(.system(size: 30, weight: .bold))
            ScrollView {
                Text(request.summary)
                    .font(.system(size: 17, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(height: summaryHeight)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.35)))

            if let detail = request.detail {
                Button(showDetail ? "Hide details" : "Show details") { showDetail.toggle() }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.ai)
                if showDetail {
                    ScrollView {
                        Text(detail)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(Theme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(maxHeight: 180)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.3)))
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = request.expiresAt.timeIntervalSince(context.date)
                Text(remaining > 0 ? "If you don't answer within \(Format.clock(remaining)), the Mac's terminal asks instead."
                     : "The Mac's terminal is asking now.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.tertiary)
            }

            HStack(spacing: 12) {
                answer("Deny", color: Theme.bad, behavior: .deny)
                answer("Ask on Mac", color: Color.white.opacity(0.14), behavior: .askOnMac)
                answer("Allow", color: Theme.good, behavior: .allow)
            }
        }
        .padding(28)
        .frame(maxWidth: 620)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.cardRaised))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.ai.opacity(0.5), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
        .padding(30)
    }

    /// Fits short commands, scrolls long ones.
    private var summaryHeight: CGFloat {
        let lines = request.summary.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + 1 + $1.count / 48 }
        return min(160, CGFloat(lines) * 22 + 30)
    }

    private func answer(_ title: String, color: Color, behavior: PermissionBehavior) -> some View {
        Button {
            model.decide(request, behavior)
        } label: {
            Text(title)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color))
        }
        .buttonStyle(PressableStyle())
        .accessibilityIdentifier("permission-\(behavior.rawValue)")
    }
}
