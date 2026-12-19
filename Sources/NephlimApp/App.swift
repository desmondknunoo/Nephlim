import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct NephlimApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Nephlim", id: "main") {
            ContentView()
                .environmentObject(state)
                .environmentObject(state.settings)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1080, height: 700)

        MenuBarExtra("Nephlim", systemImage: "waveform") {
            MenuBarContent()
                .environmentObject(state)
                .environmentObject(state.settings)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(state.settings)
        }
    }
}

private struct MenuBarContent: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        } label: {
            Label("Show Nephlim", systemImage: "waveform")
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])

        Button {
            state.captureScreen()
        } label: {
            Label("Capture screen preview", systemImage: "camera.viewfinder")
        }
        .disabled(state.isCapturing || state.isLoading)

        Divider()

        Button(role: .destructive) {
            state.emergencyStop()
        } label: {
            Label("Emergency stop", systemImage: "octagon.fill")
        }

        Divider()

        Button {
            openSettings()
        } label: {
            Label("Settings…", systemImage: "gearshape")
        }
        .keyboardShortcut(",", modifiers: [.command])

        Button {
            NSApp.terminate(nil)
        } label: {
            Label("Quit Nephlim", systemImage: "power")
        }
        .keyboardShortcut("q", modifiers: [.command])
    }
}
