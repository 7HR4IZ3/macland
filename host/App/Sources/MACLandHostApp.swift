// MACLand Host as a menu bar app (D27, D79): runs the host in-process and shows what it's doing. The
// icon is the streaming indicator; the menu pauses everything in one click, pairs a phone with a QR,
// lists paired devices and the permissions the host needs.

import AppKit
import MLHostCore
import SwiftUI

@main
struct MACLandHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = HostModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(model)
        } label: {
            // D27: the icon shows when anything is being streamed.
            Image(systemName: model.iconName)
                .symbolRenderingMode(.hierarchical)
                .accessibilityLabel(model.headline)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        setvbuf(stdout, nil, _IOLBF, 0)   // the host's log, line by line when run from Terminal
        HostModel.shared.start()
    }
    /// Resized Mac windows get their own size back before the app goes (D76).
    func applicationWillTerminate(_ notification: Notification) { HostModel.shared.host?.shutdown() }
}
