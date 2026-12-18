import SwiftUI
import SwiftData

@main
struct PersonalStudyApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: [
            StudyMaterial.self,
            MaterialPage.self,
            Mistake.self,
            ReviewLog.self,
            AICacheEntry.self,
            AIUsageLog.self,
            CourseLink.self,
            ExamPlan.self,
            StudyCheckIn.self
        ])
    }
}
