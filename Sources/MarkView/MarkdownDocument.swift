import Cocoa

@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument {
    /// The current document text (including unsaved edits).
    var text = ""
    static var autoSaveEnabled: Bool { UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? true }
    private var pendingSave: DispatchWorkItem?
    private var savedBytes: Data?
    private var format = TextFileEncoding()
    private var conflict = false
    private var overwrite = false
    private var watcher: FileWatcher?

    // Auto Save uses the same checked write as an explicit save.
    override class var autosavesInPlace: Bool { false }

    override func makeWindowControllers() {
        if fileType == "public.text" {
            let controller = CodeWindowController()
            addWindowController(controller)
            controller.reload()
        } else {
            let controller = DocumentWindowController()
            addWindowController(controller)
            controller.loadInitialContent()
        }
        restartWatcher()
    }

    // MARK: Reading & writing

    override func read(from url: URL, ofType typeName: String) throws {
        try load(Data(contentsOf: url), declared: TextFileEncoding.declaredEncoding(at: url))
    }

    override func read(from data: Data, ofType typeName: String) throws {
        try load(data, declared: nil)
    }

    private func load(_ data: Data, declared: String.Encoding?) throws {
        let decoded = try TextFileEncoding.read(data, declared: declared)
        (text, format) = decoded
        savedBytes = data
        conflict = false
        for case let controller as CodeWindowController in windowControllers {
            controller.reload()
        }
        for case let controller as DocumentWindowController in windowControllers {
            controller.documentTextDidReload()
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        try format.encode(text)
    }

    override func writeSafely(to url: URL, ofType typeName: String,
                              for operation: NSDocument.SaveOperationType) throws {
        let isOriginal = url.standardizedFileURL == fileURL?.standardizedFileURL
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: self).coordinate(writingItemAt: url, options: .forReplacing,
                                                          error: &coordinationError) { target in
            do {
                if isOriginal, !overwrite, let savedBytes,
                   (try? Data(contentsOf: target)) != savedBytes {
                    conflict = true
                    throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                                  userInfo: [NSLocalizedDescriptionKey: "The file changed on disk. Your edits are still open."])
                }
                let bytes = try data(ofType: typeName)
                try super.writeSafely(to: target, ofType: typeName, for: operation)
                switch operation {
                case .saveOperation, .saveAsOperation, .autosaveInPlaceOperation:
                    savedBytes = bytes
                    conflict = false
                default:
                    break
                }
            } catch {
                writeError = error
            }
        }
        if let error = writeError ?? coordinationError { throw error }
    }

    func scheduleAutoSave() {
        pendingSave?.cancel()
        guard Self.autoSaveEnabled, fileURL != nil, !conflict else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.textDiffersFromDisk else { return }
            self.save(nil)
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: work)
    }

    private var textDiffersFromDisk: Bool { (try? format.encode(text)) != savedBytes }

    override func save(_ sender: Any?) {
        pendingSave?.cancel()
        guard let url = fileURL, let type = fileType else {
            super.save(sender)
            return
        }
        save(to: url, ofType: type, for: .saveOperation) { [weak self] error in
            guard let self, let error else { return }
            if self.conflict {
                self.showConflict()
            } else {
                self.presentError(error)
            }
        }
    }

    private func showConflict() {
        conflict = true
        pendingSave?.cancel()
        guard let window = windowForSheet, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "The file changed on disk"
        alert.informativeText = "Your edits are still open. Auto Save is paused for this file."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Reload from Disk")
        alert.addButton(withTitle: "Save My Edits as a Copy")
        alert.addButton(withTitle: "Overwrite Disk Version")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response.rawValue {
            case 1001:
                if let url = self.fileURL, let type = self.fileType {
                    self.revertQuietly(url: url, type: type, beepOnFailure: true)
                }
            case 1002: self.saveTo(nil)
            case 1003:
                guard let url = self.fileURL, let type = self.fileType else { return }
                self.overwrite = true
                self.save(to: url, ofType: type, for: .saveOperation) { error in
                    self.overwrite = false
                    if let error { self.presentError(error) }
                }
            default: break
            }
        }
    }

    static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        var converted: NSString?
        _ = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        return (converted as String?) ?? String(decoding: data, as: UTF8.self)
    }

    /// The edited/unedited state is tracked by the document's undo manager,
    /// which the editor's text view uses, so undoing back to the saved text
    /// clears the "Edited" marker.
    func textDidChangeInEditor(_ newText: String) {
        text = newText
        scheduleAutoSave()
    }

    // MARK: Reloading

    /// ⌘R: reload from disk, asking first if there are unsaved edits.
    func reloadFromDisk(window: NSWindow?) {
        guard let url = fileURL, let type = fileType else { return }
        if isDocumentEdited, let window {
            pendingSave?.cancel()
            let alert = NSAlert()
            alert.messageText = "Discard your unsaved changes?"
            alert.informativeText = "Reloading replaces your edits with the version on disk."
            alert.addButton(withTitle: "Reload")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.revertQuietly(url: url, type: type, beepOnFailure: true)
                } else {
                    self?.scheduleAutoSave()
                }
            }
            return
        }
        revertQuietly(url: url, type: type, beepOnFailure: true)
    }

    /// Called by the file watcher when the file changes on disk.
    private func fileChangedOnDisk() {
        // Never clobber unsaved edits; the user can press ⌘R to reload explicitly.
        guard let url = fileURL, let type = fileType else { return }
        let data = try? Data(contentsOf: url)
        guard data != savedBytes else { return }
        if textDiffersFromDisk {
            if !conflict { showConflict() }
            return
        }
        guard data != nil else { return }
        revertQuietly(url: url, type: type, beepOnFailure: false)
    }

    private func revertQuietly(url: URL, type: String, beepOnFailure: Bool) {
        do {
            try revert(toContentsOf: url, ofType: type)
        } catch {
            if beepOnFailure { NSSound.beep() }
        }
    }

    // MARK: Watching

    override var fileURL: URL? {
        didSet {
            guard oldValue != fileURL, !windowControllers.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in self?.restartWatcher() }
        }
    }

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let url = fileURL else { return }
        watcher = FileWatcher(url: url) { [weak self] in self?.fileChangedOnDisk() }
    }

    override func close() {
        pendingSave?.cancel()
        watcher?.stop()
        watcher = nil
        super.close()
    }
}
