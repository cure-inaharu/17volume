import AppKit
import SwiftUI

@available(macOS 14.2, *)
private final class AutoSizingHostingController<Content: View>: NSHostingController<Content> {
    weak var popover: NSPopover?

    override func viewDidLayout() {
        super.viewDidLayout()
        let size = view.fittingSize
        guard size.width > 0, size.height > 0, let popover else { return }
        if abs(popover.contentSize.width - size.width) > 0.5 ||
            abs(popover.contentSize.height - size.height) > 0.5 {
            popover.contentSize = size
        }
    }
}

@available(macOS 14.2, *)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var mixer: AudioMixerManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mixerManager = AudioMixerManager()
        self.mixer = mixerManager

        let hostingController = AutoSizingHostingController(
            rootView: MixerPopoverView(mixer: mixerManager)
        )
        hostingController.sizingOptions = .preferredContentSize
        hostingController.popover = popover

        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(
                systemSymbolName: "slider.horizontal.3",
                accessibilityDescription: "17Volume"
            )
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        self.statusItem = item
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillShow(_ notification: Notification) {
        mixer?.setPopoverOpen(true)
    }

    func popoverDidClose(_ notification: Notification) {
        mixer?.setPopoverOpen(false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        mixer?.teardownAll()
    }
}

@available(macOS 14.2, *)
@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
