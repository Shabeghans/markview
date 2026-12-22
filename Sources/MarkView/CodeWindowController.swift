import Cocoa

final class CodeWindowController: TabbedDocumentWindowController, NSWindowDelegate, NSTextViewDelegate, NSDraggingDestination, NSMenuItemValidation, NSToolbarDelegate {
    private let scrollView = NSTextView.scrollableTextView()
    private var editor: NSTextView { scrollView.documentView as! NSTextView }
    private var textDocument: MarkdownDocument? { document as? MarkdownDocument }
    private var syntax: CodeSyntax?
    private var appearanceObservation: NSKeyValueObservation?
    private weak var appearanceItem: NSToolbarItem?
    private weak var copyPathButton: NSButton?
    private weak var copyTextButton: NSButton?

    private static let appearanceID = NSToolbarItem.Identifier("appearance")
    private static let reloadID = NSToolbarItem.Identifier("reload")
    private static let finderID = NSToolbarItem.Identifier("openInFinder")
    private static let copyPathID = NSToolbarItem.Identifier("copyPath")
    private static let copyTextID = NSToolbarItem.Identifier("copyText")
    private var size: CGFloat = 13
    private var isJSON: Bool { textDocument?.fileURL?.pathExtension.lowercased() == "json" }
    private var wrapsJSON: Bool { UserDefaults.standard.bool(forKey: "wrapJSONLines") }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.contentView = scrollView
        windowFrameAutosaveName = "MarkViewCode"
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.textContainerInset = NSSize(width: 10, height: 12)
        editor.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        editor.delegate = self
        scrollView.verticalRulerView = LineNumbers(scrollView: scrollView, editor: editor)
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        window.makeFirstResponder(editor)
        window.registerForDraggedTypes([.fileURL])
        let toolbar = NSToolbar(identifier: "MarkViewCodeToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.updateAppearanceItem(self.appearanceItem)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func reload() {
        guard let textDocument else { return }
        let selection = editor.selectedRange()
        let origin = scrollView.contentView.bounds.origin
        configureWrapping()
        editor.string = textDocument.text
        let length = (editor.string as NSString).length
        let start = min(selection.location, length)
        editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        textDocument.undoManager?.removeAllActions()
        syntax = CodeSyntax(editor: editor, url: textDocument.fileURL)
        refresh()
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { textDocument?.undoManager }

    func textDidChange(_ notification: Notification) {
        textDocument?.textDidChangeInEditor(editor.string)
        refresh()
    }

    private func refresh() {
        (scrollView.verticalRulerView as? LineNumbers)?.invalidateLines()
        syntax?.refresh()
    }

    private func configureWrapping() {
        guard isJSON, let container = editor.textContainer else { return }
        let wraps = wrapsJSON
        scrollView.hasHorizontalScroller = !wraps
        editor.isHorizontallyResizable = !wraps
        editor.autoresizingMask = wraps ? [.width] : []
        container.widthTracksTextView = wraps
        container.containerSize.width = wraps ? scrollView.contentSize.width : CGFloat.greatestFiniteMagnitude
        editor.setFrameSize(NSSize(width: scrollView.contentSize.width, height: editor.frame.height))
    }

    @objc func toggleJSONWrapping(_ sender: Any?) {
        guard isJSON else { return }
        UserDefaults.standard.set(!wrapsJSON, forKey: "wrapJSONLines")
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            for case let controller as CodeWindowController in document.windowControllers {
                controller.configureWrapping()
            }
        }
    }

    @objc func formatJSON(_ sender: Any?) {
        guard isJSON else { return }
        do {
            let source = editor.string
            let formatted = try JSONFormatting.pretty(source)
            guard formatted != source else { return }
            let scroll = scrollView.contentView.bounds.origin
            let selection = editor.selectedRange()
            let undo = textDocument?.undoManager
            undo?.beginUndoGrouping()
            editor.insertText(formatted, replacementRange: NSRange(location: 0, length: (source as NSString).length))
            undo?.setActionName("Format JSON")
            undo?.endUndoGrouping()
            let start = min(selection.location, (formatted as NSString).length)
            editor.setSelectedRange(NSRange(location: start, length: 0))
            scrollView.contentView.scroll(to: scroll)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } catch {
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = "JSON couldn’t be formatted"
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copyText(_:)):
            item.title = "Copy Text"
            return true
        case #selector(openInFinder(_:)): return textDocument?.fileURL != nil
        case #selector(formatJSON(_:)): return isJSON
        case #selector(toggleJSONWrapping(_:)):
            item.state = isJSON && wrapsJSON ? .on : .off
            return isJSON
        default: return true
        }
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard isJSON, !textView.hasMarkedText() else { return false }
        let selection = textView.selectedRange()
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            textView.insertText(JSONFormatting.indent, replacementRange: selection)
            return true
        }
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let text = textView.string as NSString
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let prefix = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let base = String(prefix.prefix { $0 == " " || $0 == "\t" })
        let closer = NSMaxRange(selection) < text.length
            ? UnicodeScalar(text.character(at: NSMaxRange(selection))) : nil
        let last = prefix.last(where: { !$0.isWhitespace })
        let deeper = last == "{" || last == "["
        let newline = text.range(of: "\r\n").location == NSNotFound ? "\n" : "\r\n"
        let insertion = newline + base + (deeper ? JSONFormatting.indent : "")
        if deeper, let closer, (last == "{" && closer == "}") || (last == "[" && closer == "]") {
            textView.insertText(insertion + newline + base, replacementRange: selection)
            textView.setSelectedRange(NSRange(location: selection.location + (insertion as NSString).length, length: 0))
        } else {
            textView.insertText(insertion, replacementRange: selection)
        }
        return true
    }

    @objc func reloadDocument(_ sender: Any?) { textDocument?.reloadFromDisk(window: window) }
    @objc func findAction(_ sender: NSMenuItem) { editor.performTextFinderAction(sender) }
    @objc func copyFilePath(_ sender: Any?) {
        guard let path = textDocument?.fileURL?.path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        flashCopied(copyPathButton, title: "Copy Path", symbol: "link")
    }

    // Share the Copy Markdown menu shortcut with non-Markdown documents.
    @objc(copyMarkdown:) func copyText(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(editor.string, forType: .string)
        flashCopied(copyTextButton, title: "Copy Text", symbol: "doc.on.doc")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.appearanceID, Self.reloadID, Self.finderID, Self.copyPathID, Self.copyTextID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.target = self
        switch identifier {
        case Self.appearanceID:
            item.action = #selector(toggleAppearance(_:))
            appearanceItem = item
            updateAppearanceItem(item)
        case Self.reloadID:
            item.label = "Reload"
            item.toolTip = "Reload the file from disk (⌘R)"
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")
            item.action = #selector(reloadDocument(_:))
        case Self.finderID:
            configureFinderItem(item)
        case Self.copyPathID, Self.copyTextID:
            let isPath = identifier == Self.copyPathID
            let title = isPath ? "Copy Path" : "Copy Text"
            let symbol = isPath ? "link" : "doc.on.doc"
            let action = isPath ? #selector(copyFilePath(_:)) : #selector(copyText(_:))
            let button = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!,
                                  target: self, action: action)
            button.bezelStyle = .toolbar
            button.imagePosition = .imageLeading
            button.toolTip = isPath ? "Copy the file’s full path (⌥⌘C)" : "Copy the entire document (⇧⌘C)"
            item.label = title
            item.view = button
            if isPath { copyPathButton = button } else { copyTextButton = button }
        default:
            return nil
        }
        return item
    }

    @objc func zoomIn(_ sender: Any?) { zoom(size + 1) }
    @objc func zoomOut(_ sender: Any?) { zoom(size - 1) }
    @objc func actualSize(_ sender: Any?) { zoom(13) }

    private func zoom(_ value: CGFloat) {
        size = min(max(value, 8), 36)
        editor.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        refresh()
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { FileDrop.operation(sender) }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool { FileDrop.open(sender) }
}

private final class LineNumbers: NSRulerView {
    private weak var editor: NSTextView?
    private var starts: [Int]?

    init(scrollView: NSScrollView, editor: NSTextView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = editor
        ruleThickness = 52
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func invalidateLines() {
        starts = nil
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor, let layout = editor.layoutManager, let container = editor.textContainer else { return }
        let text = editor.string as NSString
        if starts == nil {
            var lines = [0]
            var offset = 0
            while offset < text.length {
                var end = 0
                var contentsEnd = 0
                text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
                if contentsEnd < end { lines.append(end) }
                offset = end
            }
            starts = lines
        }
        guard let starts else { return }
        let visible = editor.visibleRect.offsetBy(dx: -editor.textContainerOrigin.x, dy: -editor.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0
        var high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= chars.location { low = mid + 1 } else { high = mid }
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        for index in max(0, low - 1)..<starts.count {
            let offset = starts[index]
            if offset > NSMaxRange(chars) { break }
            let line = offset < text.length
                ? layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil)
                : layout.extraLineFragmentRect
            let point = convert(NSPoint(x: 0, y: line.minY + editor.textContainerOrigin.y), from: editor)
            let label = "\(index + 1)" as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attributes).width - 6, y: point.y),
                       withAttributes: attributes)
        }
    }
}
