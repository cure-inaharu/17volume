import AppKit
import SwiftUI

@available(macOS 14.2, *)
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@available(macOS 14.2, *)
@main
struct SeventeenVolumeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var mixer = AudioMixerManager()

    var body: some Scene {
        MenuBarExtra("17Volume", systemImage: "slider.horizontal.3") {
            MixerPopoverView(mixer: mixer)
                .onAppear { [weak mixer] in
                    appDelegate.onTerminate = { [weak mixer] in
                        mixer?.teardownAll()
                    }
                }
        }
        .menuBarExtraStyle(.window)
    }
}
