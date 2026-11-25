import SwiftUI

@main
struct GrabItApp: App {
    @State private var selectedTab = "取片"

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                LoginView()
                    .tabItem { Label("登录", systemImage: "person.crop.circle") }
                    .tag("登录")
                ContentView()
                    .tabItem { Label("取片", systemImage: "sparkles.rectangle.stack.fill") }
                    .tag("取片")
            }
            .onChange(of: selectedTab) { _, _ in
                hapticTap(.light)
            }
        }
    }
}
