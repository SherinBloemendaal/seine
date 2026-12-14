import AppKit
import SeineKit
import SwiftUI

@main
struct SeineApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        Window(L("Seine"), id: "main") {
            ContentView(app: appDelegate.app)
                .frame(minWidth: 860, minHeight: 540)
                .tint(Theme.accent)
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(L("Check for Updates…")) { appDelegate.updater.checkForUpdates() }
                    .disabled(!appDelegate.updater.canCheckForUpdates)
            }
            MenuCommands(app: appDelegate.app)
        }

        Settings {
            SettingsView(app: appDelegate.app, updater: appDelegate.updater, notifier: appDelegate.notifier)
        }

        MenuBarExtra(isInserted: menuBarItemShown) {
            MenuBarView(app: appDelegate.app)
                .tint(Theme.accent)
        } label: {
            MenuBarLabel(app: appDelegate.app)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarItemShown: Binding<Bool> {
        Binding(
            get: { appDelegate.app.settings.showsMenuBarItem },
            set: { appDelegate.app.settings.showsMenuBarItem = $0 }
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Started at launch, so the daily check runs even before a window opens.
    let updater = AppUpdater()
    let app = AppModel(storage: Demo.isOn ? DemoStorage() : NetworkFiles())
    let notifier = Notifier()

    func applicationDidFinishLaunching(_ notification: Notification) {
        notifier.start()
        notifier.view = { [app] id in
            if let device = app.device(id) { app.open(device) }
            NSApp.activate()
            MainWindow.show()
        }
        notifier.markKnown = { [app] id in app.markKnown(id) }
        app.scanFinished = { [app, notifier] outcome in
            // A scan the user is looking at needs no banner: the list shows it.
            guard outcome.wasBackground || !NSApp.isActive else { return }
            notifier.report(outcome, settings: app.settings)
        }
        app.start()
        if Demo.isOn {
            if Demo.isDark { NSApp.appearance = NSAppearance(named: .darkAqua) }
            NSApp.activate()
        }
    }

    /// With the menu bar item the app lives on after its window closes, so the background
    /// scan and the notifications keep working.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !app.settings.showsMenuBarItem
    }
}

/// Brings the main window back, from the menu bar or a notification.
enum MainWindow {
    static func show() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

/// The menu items of the app: the scan and the screens.
struct MenuCommands: Commands {
    @Bindable var app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandMenu(L("Scan")) {
            Button(app.progress?.isBackground == false ? L("Stop Scan") : L("Scan Network")) {
                if app.progress?.isBackground == false { app.stopScan() } else { app.startScan() }
            }
            .keyboardShortcut("r")
            .disabled(app.availability == .disconnected || app.availability == .denied)
            Button(L("Other Range…")) {
                app.show(.all)
                app.isAskingForRange = true
            }
            Divider()
            Button(L("Mark All as Known")) { app.markAllKnown() }
                .disabled(app.newDevices.isEmpty)
        }
        CommandGroup(before: .sidebar) {
            Button(L("All Devices")) { app.show(.all) }.keyboardShortcut("1")
            Button(L("Online")) { app.show(.online) }.keyboardShortcut("2")
            Button(L("Offline")) { app.show(.offline) }.keyboardShortcut("3")
            Button(L("New")) { app.show(.new) }.keyboardShortcut("4")
            Divider()
            Button(L("Network Info")) { go(.networkInfo) }.keyboardShortcut("5")
            Button(L("Ping")) { go(.ping) }.keyboardShortcut("6")
            Button(L("Traceroute")) { go(.traceroute) }.keyboardShortcut("7")
            Button(L("DNS Lookup")) { go(.dns) }.keyboardShortcut("8")
            Button(L("Wake-on-LAN")) { go(.wake) }.keyboardShortcut("9")
            Divider()
        }
    }

    private func go(_ screen: Screen) {
        app.openedDeviceID = nil
        app.screen = screen
    }
}
