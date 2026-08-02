import SwiftUI

enum AppIdentity {
    static let name = "LLM Usage"
    static let bundleIdentifier = "com.biswajitbastia.LLMUsage"
    static let minimumSystemVersion = "13.0"
}

@main
struct LLMUsageApp: App {
    var body: some Scene {
        MenuBarExtra(AppIdentity.name, systemImage: "chart.bar.fill") {
            Text("Native migration in progress")
                .padding()
        }
        .menuBarExtraStyle(.window)
    }
}
