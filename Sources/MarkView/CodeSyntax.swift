import Cocoa

private struct SyntaxCapture {
    let range: NSRange
    let name: String
    let diagnostic: Int32
}

private final class SyntaxResults {
    var captures: [SyntaxCapture] = []
    var bracketDepth = 0

    func append(start: UInt32, end: UInt32, name: String, diagnostic: Int32) {
        var style = name
        if name == "json.open" {
            style = "json.bracket.\(bracketDepth % 3)"
            bracketDepth += 1
        } else if name == "json.close" {
            bracketDepth = max(0, bracketDepth - 1)
            style = "json.bracket.\(bracketDepth % 3)"
        }
        captures.append(SyntaxCapture(range: NSRange(location: Int(start), length: Int(end - start)),
                                      name: style, diagnostic: diagnostic))
    }
}

private typealias SyntaxCallback = @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32,
                                                   UnsafePointer<CChar>?, Int32) -> Void

private final class SyntaxLibrary {
    typealias Create = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> OpaquePointer?
    typealias Parse = @convention(c) (OpaquePointer, UnsafePointer<UInt16>?, UInt32,
                                      SyntaxCallback, UnsafeMutableRawPointer) -> Void
    typealias Free = @convention(c) (OpaquePointer) -> Void

    static let shared = SyntaxLibrary()
    let resources: URL
    let create: Create
    let parse: Parse
    let free: Free

    private init?() {
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("syntax"),
              let handle = dlopen(resources.appendingPathComponent("MarkViewSyntax.dylib").path, RTLD_NOW),
              let create = dlsym(handle, "mv_syntax_new"),
              let parse = dlsym(handle, "mv_syntax_parse"),
              let free = dlsym(handle, "mv_syntax_free") else { return nil }
        self.resources = resources
        self.create = unsafeBitCast(create, to: Create.self)
        self.parse = unsafeBitCast(parse, to: Parse.self)
        self.free = unsafeBitCast(free, to: Free.self)
    }
}

final class CodeSyntax {
    private static let queue = DispatchQueue(label: "MarkView syntax", qos: .userInitiated)
    private static let limit = 2 * 1024 * 1024
    private weak var editor: NSTextView?
    private let url: URL?
    private var pending: DispatchWorkItem?
    private var revision = 0
    private var toolTips: [NSView.ToolTipTag] = []
    private let parser = Parser()

    init(editor: NSTextView, url: URL?) {
        self.editor = editor
        self.url = url
    }

    deinit {
        pending?.cancel()
        if let editor {
            for tag in toolTips { editor.removeToolTip(tag) }
        }
    }

    func refresh() {
        guard let editor else { return }
        revision += 1
        let current = revision
        pending?.cancel()
        let text = editor.string
        guard text.utf8.count <= Self.limit else {
            editor.window?.subtitle = "Plain text · File exceeds 2 MiB"
            apply([])
            return
        }
        editor.window?.subtitle = ""
        guard let language = Self.language(url: url, text: text) else { return }
        let parser = self.parser
        let work = DispatchWorkItem { [weak self] in
            let captures = parser.parse(text, language: language)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.revision == current else { return }
                self.apply(captures)
            }
        }
        pending = work
        Self.queue.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func apply(_ captures: [SyntaxCapture]) {
        guard let editor, let layout = editor.layoutManager else { return }
        let length = (editor.string as NSString).length
        let full = NSRange(location: 0, length: length)
        for tag in toolTips { editor.removeToolTip(tag) }
        toolTips.removeAll(keepingCapacity: true)
        for key: NSAttributedString.Key in [.foregroundColor, .underlineStyle, .underlineColor, .toolTip] {
            layout.removeTemporaryAttribute(key, forCharacterRange: full)
        }
        applyBatch(captures, startingAt: 0, revision: revision)
    }

    private func applyBatch(_ captures: [SyntaxCapture], startingAt start: Int, revision current: Int) {
        guard revision == current, let editor, let layout = editor.layoutManager else { return }
        let text = editor.string as NSString
        let length = text.length
        let end = min(start + 1024, captures.count)
        for capture in captures[start..<end] where NSMaxRange(capture.range) <= length {
            if capture.diagnostic != 0 {
                guard length > 0 else { continue }
                let range = capture.range.length == 0
                    ? text.rangeOfComposedCharacterSequence(at: min(capture.range.location, length - 1))
                    : capture.range
                let message = capture.diagnostic == 2 ? "Expected \(capture.name)" : "Unexpected syntax"
                layout.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: NSColor.systemRed,
                    .toolTip: message
                ], forCharacterRange: range)
                if toolTips.count < 100, let container = editor.textContainer {
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
                        .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
                    if !rect.isEmpty {
                        toolTips.append(editor.addToolTip(rect, owner: message as NSString, userData: nil))
                    }
                }
            } else if let color = Self.color(capture.name), capture.range.length > 0 {
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: capture.range)
            }
        }
        if end < captures.count {
            DispatchQueue.main.async { [weak self] in
                self?.applyBatch(captures, startingAt: end, revision: current)
            }
        }
    }

    // Each pair has separate colors for light and dark editor backgrounds.
    private static let jsonPalette: [String: NSColor] = [
        "json.key": jsonColor(0x0057A8, 0x79C4FF),
        "json.string": jsonColor(0x14734A, 0x83DBA7),
        "json.number": jsonColor(0xA34908, 0xFFC17C),
        "json.boolean": jsonColor(0x772BB8, 0xD6A2FF),
        "json.null": jsonColor(0xAD3263, 0xF397B9),
        "json.escape": jsonColor(0x8B5900, 0xF5D576),
        "json.separator": .secondaryLabelColor,
        "json.bracket.0": jsonColor(0x805D03, 0xF0CF72),
        "json.bracket.1": jsonColor(0x6950A8, 0xCDB3FF),
        "json.bracket.2": jsonColor(0x126E84, 0x81D5E5)
    ]

    private static func color(_ capture: String) -> NSColor? {
        if let color = jsonPalette[capture] { return color }
        switch capture.split(separator: ".").first {
        case "comment": return .secondaryLabelColor
        case "string", "character", "escape": return .systemGreen
        case "keyword", "conditional", "repeat", "exception": return .systemPurple
        case "number", "float", "constant", "boolean": return .systemOrange
        case "function", "method", "constructor", "tag": return .systemBlue
        case "type", "property", "attribute", "label", "field": return .systemTeal
        case "operator": return .systemPink
        default: return nil
        }
    }

    private static func jsonColor(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }

    private static func language(url: URL?, text: String) -> String? {
        switch url?.pathExtension.lowercased() {
        case "py", "pyi", "pyw": return "python"
        case "js", "jsx", "mjs", "cjs": return "javascript"
        case "ts", "mts", "cts": return "typescript"
        case "tsx": return "tsx"
        case "json": return "json"
        case "sh", "bash": return "bash"
        case "swift": return "swift"
        case "yaml", "yml": return "yaml"
        case "toml": return "toml"
        case "html", "htm": return "html"
        case "css": return "css"
        case "c", "h": return "c"
        case "cc", "cpp", "cxx", "hh", "hpp", "hxx": return "cpp"
        case "sql": return "sql"
        default:
            guard url?.pathExtension.isEmpty != false, text.hasPrefix("#!") else { return nil }
            let line = String(text.prefix(256).prefix { !$0.isNewline })
            if line.contains("python") { return "python" }
            if line.contains("node") { return "javascript" }
            if line.contains("bash") || line.contains("/sh") || line.hasSuffix(" sh") { return "bash" }
            if line.contains("swift") { return "swift" }
            return nil
        }
    }

    private final class Parser {
        private var session: OpaquePointer?
        private var language: String?

        deinit {
            if let session { SyntaxLibrary.shared?.free(session) }
        }

        func parse(_ text: String, language: String) -> [SyntaxCapture] {
            guard let library = SyntaxLibrary.shared else { return [] }
            if self.language != language {
                if let session { library.free(session) }
                let url = library.resources.appendingPathComponent("queries/\(language).scm")
                session = (try? String(contentsOf: url, encoding: .utf8)).flatMap { library.create(language, $0) }
                self.language = language
            }
            guard let session else { return [] }
            let results = SyntaxResults()
            let units = Array(text.utf16)
            units.withUnsafeBufferPointer { buffer in
                library.parse(session, buffer.baseAddress, UInt32(buffer.count), { context, start, end, name, diagnostic in
                    guard let context, let name else { return }
                    Unmanaged<SyntaxResults>.fromOpaque(context).takeUnretainedValue()
                        .append(start: start, end: end, name: String(cString: name), diagnostic: diagnostic)
                }, Unmanaged.passUnretained(results).toOpaque())
            }
            return results.captures
        }
    }
}
