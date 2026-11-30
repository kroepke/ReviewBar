import AppKit
import SwiftUI

struct ReviewBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ReviewStore()

    var body: some Scene {
        MenuBarExtra {
            ReviewPanel(store: store)
                .installsSettingsOpener()
        } label: {
            MenuBarLabel(store: store)
                .installsSettingsOpener()
        }
        .menuBarExtraStyle(.window) // rounded panel like Tailscale, not a classic NSMenu

        Window("ReviewBar", id: "main") {
            MainWindow(store: store)
                .installsSettingsOpener()
        }
        .defaultSize(width: 1100, height: 720)

        Settings {
            SettingsView(store: store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon even when started via `swift run` (the .app also sets LSUIElement).
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Don't leave `claude` children running after the app is gone.
        MainActor.assumeIsolated { ReviewStore.shared?.stopAllAsks() }
    }
}

struct MenuBarLabel: View {
    @ObservedObject var store: ReviewStore
    @Environment(\.openReviewBarSettings) private var openSettings
    /// First run opens Settings once per launch; the label is the one view that always exists.
    @MainActor private static var promptedThisLaunch = false

    var body: some View {
        let count = store.badge
        // Text with an interpolated Image renders reliably in the menu bar; an HStack often drops the text.
        Group {
            if count > 0 {
                Text("\(Image(systemName: "arrow.triangle.pull")) \(count)")
            } else {
                Image(systemName: "arrow.triangle.pull")
            }
        }
        .task {
            guard store.needsTeamSelection, !Self.promptedThisLaunch else { return }
            Self.promptedThisLaunch = true
            showSettings(.teams, store: store, open: openSettings)
        }
    }
}
