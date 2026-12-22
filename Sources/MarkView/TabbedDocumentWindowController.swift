import Cocoa

class TabbedDocumentWindowController: NSWindowController {
    override init(window: NSWindow?) {
        super.init(window: window)
        window?.tabbingMode = .preferred
        window?.tabbingIdentifier = "MarkViewDocuments"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func showWindow(_ sender: Any?) {
        if let window, (window.tabbedWindows?.count ?? 0) < 2,
           let anchor = NSApp.orderedWindows.first(where: {
               $0 !== window && $0.windowController is TabbedDocumentWindowController && $0.isVisible
           }) ?? NSApp.windows.first(where: {
               $0 !== window && $0.windowController is TabbedDocumentWindowController && $0.isMiniaturized
           }) {
            if anchor.isMiniaturized { anchor.deminiaturize(sender) }
            anchor.addTabbedWindow(window, ordered: .above)
        }
        super.showWindow(sender)
    }

    /// Opens the file's folder in Finder with the file selected.
    @objc func openInFinder(_ sender: Any?) {
        guard let url = (document as? NSDocument)?.fileURL,
              FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func configureFinderItem(_ item: NSToolbarItem) {
        let button = NSButton(title: "Open in Finder",
                              image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil)!,
                              target: self, action: #selector(openInFinder(_:)))
        button.imagePosition = .imageLeading
        button.bezelStyle = .toolbar
        button.toolTip = "Show the file selected in its Finder folder (⌥⌘R)"
        item.view = button
        item.label = "Open in Finder"
    }

    func flashCopied(_ button: NSButton?, title: String, symbol: String) {
        guard let button else { return }
        button.title = "Copied"
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak button] in
            button?.title = title
            button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }

    func updateAppearanceItem(_ item: NSToolbarItem?) {
        let dark = AppearanceSettings.isDark
        let label = dark ? "Light Mode" : "Dark Mode"
        item?.image = NSImage(systemSymbolName: dark ? "sun.max" : "moon", accessibilityDescription: label)
        item?.label = label
        item?.toolTip = dark ? "Switch to light mode" : "Switch to dark mode"
    }

    @objc func toggleAppearance(_ sender: Any?) {
        AppearanceSettings.toggle()
    }
}
