import Foundation
import AppKit
import ApplicationServices
import Observation
import CoreDomain

/// Monitors the last active macOS application & window title (before switching to LocalMind)
/// with 0% CPU polling via `NSWorkspace.didActivateApplicationNotification`,
/// protected by a PrivacyShield blocklist for password managers & sensitive apps.
@MainActor
@Observable
public final class MacAwarenessMonitor {

    public static let blockedBundleIdentifiers: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
    ]

    public private(set) var latestSnapshot: MacContextSnapshot?
    private var observer: NSObjectProtocol?
    private let ownBundleID: String

    public init(ownBundleID: String = Bundle.main.bundleIdentifier ?? "com.localmind.app") {
        self.ownBundleID = ownBundleID
        startMonitoring()
    }

    public func startMonitoring() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor in
                self?.recordActivation(of: app)
            }
        }
    }

    private func recordActivation(of app: NSRunningApplication) {
        let bundleID = app.bundleIdentifier ?? ""
        guard bundleID != ownBundleID,
              !bundleID.isEmpty,
              !Self.blockedBundleIdentifiers.contains(bundleID.lowercased()),
              let name = app.localizedName,
              name != "LocalMind" else {
            return
        }

        let windowTitle = Self.readFocusedWindowTitle(pid: app.processIdentifier)
        latestSnapshot = MacContextSnapshot(
            appName: name,
            bundleIdentifier: bundleID,
            windowTitle: windowTitle,
            capturedAt: Date()
        )
    }

    /// Reads the focused window title via macOS Accessibility (`AXUIElement`) if permission is granted.
    public static func readFocusedWindowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindow: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindow
        )
        guard status == .success, let window = focusedWindow else { return nil }
        var titleValue: CFTypeRef?
        let titleStatus = AXUIElementCopyAttributeValue(
            window as! AXUIElement,
            kAXTitleAttribute as CFString,
            &titleValue
        )
        guard titleStatus == .success, let title = titleValue as? String, !title.isEmpty else {
            return nil
        }
        return title
    }
}
