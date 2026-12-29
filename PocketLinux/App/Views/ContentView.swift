import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vmManager: LinuxVMManager
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            TerminalView(onOpenMachines: { selectedTab = 1 })
                .tabItem {
                    Label("الطرفية", systemImage: "terminal.fill")
                }
                .tag(0)

            MachinesView(onLaunchVM: { profile in
                selectedTab = 0
                vmManager.start(profile: profile)
            })
            .tabItem {
                Label("الأنظمة", systemImage: "cpu.fill")
            }
            .tag(1)

            SettingsView()
                .tabItem {
                    Label("الإعدادات", systemImage: "slider.horizontal.3")
                }
                .tag(2)
        }
        .tint(vmManager.theme.accentColor)
    }
}
