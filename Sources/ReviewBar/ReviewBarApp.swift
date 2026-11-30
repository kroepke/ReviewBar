import AppKit
import SwiftUI

struct ReviewBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ReviewStore()

    var body: some Scene {
        MenuBarExtra {
            ReviewPanel(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window) // rounded panel like Tailscale, not a classic NSMenu

        Window("ReviewBar", id: "main") {
            MainWindow(store: store)
        }
        .defaultSize(width: 1100, height: 720)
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

    var body: some View {
        let count = store.badge
        // Text with an interpolated Image renders reliably in the menu bar; an HStack often drops the text.
        if count > 0 {
            Text("\(Image(systemName: "arrow.triangle.pull")) \(count)")
        } else {
            Image(systemName: "arrow.triangle.pull")
        }
    }
}
