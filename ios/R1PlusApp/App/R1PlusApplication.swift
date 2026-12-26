import SwiftUI

@main
struct R1PlusApplication: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AppModel.live()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .environment(\.locale, Locale(identifier: Locale.preferredLanguages.first ?? "es"))
        }
        .onChange(of: scenePhase) { _, phase in
            Task {
                await model.lifecycle.scenePhaseChanged(phase)
                if phase == .active { await model.handlePendingAutomation() }
            }
        }
    }
}
