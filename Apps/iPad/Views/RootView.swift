import PadDeckKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            LinearGradient(gradient: Gradient(colors: [Theme.backgroundTop, Theme.background]),
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            if model.mac == nil {
                PairingView()
            } else {
                PanelView()
            }

            PermissionLayer()

            if let toast = model.toast {
                VStack {
                    Spacer()
                    ToastView(toast: toast)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.toast)
            }
        }
        .foregroundColor(.white)
        .statusBar(hidden: true)
        .modifier(HideHomeIndicator())
        .sheet(isPresented: Binding(get: { model.pendingLink != nil },
                                    set: { if !$0 { model.pendingLink = nil } })) {
            if let link = model.pendingLink {
                PairConfirmView(link: link).environmentObject(model)
            }
        }
    }
}

/// Shows the oldest open permission prompt over everything else.
struct PermissionLayer: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sessions: LiveSessions

    var body: some View {
        let prompts = model.openPrompts(in: sessions.snapshot)
        ZStack {
            if let request = prompts.first {
                Color.black.opacity(0.6).ignoresSafeArea()
                PermissionPrompt(request: request, queued: prompts.count)
                    .id(request.id)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: prompts.first?.id)
    }
}

private struct HideHomeIndicator: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.persistentSystemOverlays(.hidden)
        } else {
            content
        }
    }
}
