import PadDeckKit
import SwiftUI

@main
struct PadDeckApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.stats)
                .environmentObject(model.media)
                .environmentObject(model.sessions)
                .preferredColorScheme(.dark)
                .onOpenURL { model.handleOpenURL($0) }
                // Also connect at launch, in case the scene starts out active and `onChange` never fires.
                .onAppear { model.becameActive() }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active: model.becameActive()
            case .background: model.wentToBackground()
            default: break
            }
        }
    }
}
