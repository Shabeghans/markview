import Cocoa
import CoreFoundation
import UniformTypeIdentifiers

final class TextDocumentController: NSDocumentController {
    override func typeForContents(of url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        let type = try url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        guard type.isRegularFile == true,
              !["csv", "pdf", "doc", "docx", "docm", "dot", "dotx", "dotm", "xls", "xlsx", "xlsm", "xlsb", "xlt", "xltx", "xltm", "ppt", "pptx", "pptm", "pps", "ppsx", "ppsm", "pot", "potx", "potm", "rtf", "rtfd"].contains(ext),
              type.contentType?.conforms(to: .pdf) != true else {
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadUnknown.rawValue,
                          userInfo: [NSURLErrorKey: url,
                                     NSLocalizedDescriptionKey: "MarkView opens text and source files. This file type is excluded."])
        }
        return Self.isMarkdown(url) ? "net.daringfireball.markdown" : "public.text"
    }

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt"].contains(url.pathExtension.lowercased())
    }

    override func beginOpenPanel(_ openPanel: NSOpenPanel, forTypes inTypes: [String]?,
                                 completionHandler: @escaping (Int) -> Void) {
        super.beginOpenPanel(openPanel, forTypes: nil, completionHandler: completionHandler)
    }
}

struct TextFileEncoding {
    var encoding: String.Encoding = .utf8
    var bom = Data()

    func encode(_ text: String) throws -> Data {
        guard let bytes = text.data(using: encoding, allowLossyConversion: false) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return bom + bytes
    }

    static func declaredEncoding(at url: URL) -> String.Encoding? {
        let attribute = "com.apple.TextEncoding"
        let count = getxattr(url.path, attribute, nil, 0, 0, 0)
        guard count > 0, count < 1024 else { return nil }
        var bytes = Data(count: count)
        let actual = bytes.withUnsafeMutableBytes { getxattr(url.path, attribute, $0.baseAddress, count, 0, 0) }
        guard actual == count, let value = String(data: bytes, encoding: .utf8),
              let name = value.split(separator: ";", omittingEmptySubsequences: false).first else { return nil }
        let id = CFStringConvertIANACharSetNameToEncoding(String(name) as CFString)
        guard id != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(id))
    }

    static func read(_ data: Data, declared: String.Encoding? = nil) throws -> (String, Self) {
        var format = Self()
        for (prefix, encoding): ([UInt8], String.Encoding) in [
            ([0xef, 0xbb, 0xbf], .utf8), ([0xff, 0xfe], .utf16LittleEndian), ([0xfe, 0xff], .utf16BigEndian)
        ] where data.starts(with: prefix) {
            format = Self(encoding: encoding, bom: Data(prefix))
            break
        }
        if format.bom.isEmpty, String(data: data, encoding: .utf8) == nil, let declared {
            format.encoding = declared
        }
        let bytes = Data(data.dropFirst(format.bom.count))
        guard !bytes.starts(with: Data("%PDF-".utf8)),
              let text = String(data: bytes, encoding: format.encoding),
              !text.unicodeScalars.contains(where: {
                  ($0.value < 32 && !(9...13).contains($0.value)) || $0.value == 127
              }),
              try format.encode(text) == data else {
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadInapplicableStringEncoding.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: "This file is binary or uses an unsupported text encoding."])
        }
        return (text, format)
    }
}

enum FileDrop {
    private static let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    static func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: options) ? .copy : []
    }

    static func open(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
        return !urls.isEmpty
    }
}
