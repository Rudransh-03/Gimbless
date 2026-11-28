import SwiftUI

@main
struct FollowCamApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RecordView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}
