import SwiftUI

@main
struct PocketLinuxApp: App {
    @StateObject private var vmManager = LinuxVMManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(vmManager)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
    }
}
