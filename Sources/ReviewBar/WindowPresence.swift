import AppKit
import SwiftUI

/// Dock icon and ⌘-Tab while any ReviewBar window (main or Settings) is open; menu-bar-only otherwise.
/// Keyed by window name so repeated appear/close events can't drift a counter.
@MainActor
enum WindowPresence {
    private static var open: Set<String> = []

    static func update(_ window: String, isOpen: Bool) {
        if isOpen { open.insert(window) } else { open.remove(window) }
        NSApp.setActivationPolicy(open.isEmpty ? .accessory : .regular)
    }
}

/// Tracks a window's presence for `WindowPresence`, including closes that skip `onDisappear`.
struct WindowPresenceTracker: ViewModifier {
    let name: String

    func body(content: Content) -> some View {
        content
            .background(WindowCloseObserver(onClose: { WindowPresence.update(name, isOpen: false) }))
            .onAppear {
                WindowPresence.update(name, isOpen: true)
                NSApp.activate(ignoringOtherApps: true)
            }
            .onDisappear { WindowPresence.update(name, isOpen: false) }
    }
}

extension View {
    func tracksWindowPresence(_ name: String) -> some View { modifier(WindowPresenceTracker(name: name)) }
}

/// Calls `onClose` when the hosting window closes; `onDisappear` alone isn't guaranteed to fire.
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView { ObservingView(onClose: onClose) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class ObservingView: NSView {
        let onClose: () -> Void
        private var observer: NSObjectProtocol?

        init(onClose: @escaping () -> Void) {
            self.onClose = onClose
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            let onClose = onClose
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in onClose() }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

// MARK: - Opening Settings from code

private struct OpenSettingsKey: EnvironmentKey {
    /// macOS 13: the AppKit action the app menu uses. macOS 14+ replaces this via the environment.
    static let defaultValue: () -> Void = {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

extension EnvironmentValues {
    var openReviewBarSettings: () -> Void {
        get { self[OpenSettingsKey.self] }
        set { self[OpenSettingsKey.self] = newValue }
    }
}

@available(macOS 14.0, *)
private struct InstallOpenSettings: ViewModifier {
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.environment(\.openReviewBarSettings, { openSettings() })
    }
}

extension View {
    /// Makes `\.openReviewBarSettings` use SwiftUI's `openSettings` where available (macOS 14+).
    @ViewBuilder
    func installsSettingsOpener() -> some View {
        if #available(macOS 14.0, *) {
            modifier(InstallOpenSettings())
        } else {
            self
        }
    }
}

/// Opens Settings on `tab` and brings the app forward.
@MainActor
func showSettings(_ tab: SettingsTab, store: ReviewStore, open: () -> Void) {
    store.settingsTab = tab
    open()
    NSApp.activate(ignoringOtherApps: true)
}
