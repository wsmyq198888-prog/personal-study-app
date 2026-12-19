import SwiftUI

@main
struct PersonalStudyApp: App {
    @StateObject private var database = AppDatabase()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(database)
        }
    }
}
