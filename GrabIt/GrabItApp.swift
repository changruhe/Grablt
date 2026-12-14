import SwiftUI

@main
struct GrabItApp: App {
    @State private var selectedTab = ProcessInfo.processInfo.environment["GRABIT_OPEN_LOGIN"] != nil ? "设置" : "取片"

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                ContentView()
                    .tabItem { Label("取片", systemImage: "sparkles.rectangle.stack.fill") }
                    .tag("取片")
                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape") }
                    .tag("设置")
            }
            .onChange(of: selectedTab) { _, _ in
                hapticTap(.light)
            }
        }
    }
}
