import SwiftUI
import AppKit

@main
struct LocalMindApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        Window("LocalMind", id: "main") {
            MainWindowView()
                .environment(appState)
                .task { await appState.boot() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    let state = appState
                    Task { await state.shutdown() }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1220, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "chat.new")) {
                    Task {
                        appState.sidebarSection = .chats
                        await appState.newConversation()
                    }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Paleta de comandos y búsqueda") {
                    appState.showCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
                .environment(appState)
        }
    }
}
