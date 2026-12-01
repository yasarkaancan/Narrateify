import Foundation
import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Text pulled out of a document or web page, ready to narrate.
struct ExtractedDocument {
    var title: String
    var text: String
    /// Section titles in reading order (chapter markers). Empty when the
    /// source has no recognizable structure; the narration then falls back to
    /// `HeadingDetector` on the plain text.
    var headings: [String] = []
}

/// Extracts plain text (and chapter headings, where the format carries them)
/// from documents the user wants narrated: PDF, EPUB, Word, OpenDocument,
/// RTF, HTML, Markdown, and plain text.
enum FileTextExtractor {
    /// Content types the open panel accepts.
    static let allowedTypes: [UTType] = [
        .pdf, .plainText, .rtf, .rtfd, .text, .html, .epub,
        UTType("net.daringfireball.markdown"),
        UTType("org.openxmlformats.wordprocessingml.document"),   // .docx
        UTType("com.microsoft.word.doc"),                          // .doc
        UTType("org.oasis-open.opendocument.text"),                // .odt
        UTType("com.apple.webarchive")
    ].compactMap { $0 }

    /// Full extraction with title and headings. HTML-based formats use WebKit,
    /// so this runs on the main actor.
    @MainActor
    static func document(from url: URL) -> ExtractedDocument? {
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "pdf":
            return pdf(url, title: name)
        case "epub":
            return EPUBExtractor.extract(url)
        case "docx", "doc", "odt", "rtf", "rtfd", "webarchive":
            return attributed(url, title: name)
        case "html", "htm", "xhtml":
            guard let html = readString(url) else { return nil }
            let doc = ArticleExtractor.htmlDocument(html)
            return ExtractedDocument(title: name, text: doc.text, headings: doc.headings)
        default:
            // txt, md, and other UTF-8/plain files.
            guard let s = readString(url) else { return nil }
            return ExtractedDocument(title: name, text: s)
        }
    }

    private static func readString(_ url: URL) -> String? {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        return try? String(contentsOf: url)
    }

    private static func pdf(_ url: URL, title: String) -> ExtractedDocument? {
        guard let doc = PDFDocument(url: url), let text = doc.string else { return nil }
        // The bookmark outline (when present) is the author's own chapter list.
        var headings: [String] = []
        if let root = doc.outlineRoot {
            for i in 0..<root.numberOfChildren {
                guard let child = root.child(at: i) else { continue }
                if let label = child.label { headings.append(label) }
                for j in 0..<child.numberOfChildren {
                    if let label = child.child(at: j)?.label { headings.append(label) }
                }
            }
        }
        let docTitle = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? title
        return ExtractedDocument(title: docTitle, text: text,
                                 headings: headings.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                     .filter { !$0.isEmpty })
    }

    private static func attributed(_ url: URL, title: String) -> ExtractedDocument? {
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        switch url.pathExtension.lowercased() {
        case "docx": options[.documentType] = NSAttributedString.DocumentType.officeOpenXML
        case "doc":  options[.documentType] = NSAttributedString.DocumentType.docFormat
        case "odt":  options[.documentType] = NSAttributedString.DocumentType.openDocument
        case "webarchive": options[.documentType] = NSAttributedString.DocumentType.webArchive
        default: break
        }
        guard let attr = try? NSAttributedString(url: url, options: options, documentAttributes: nil) else {
            return nil
        }
        let doc = AttributedTextExtractor.extract(attr)
        return ExtractedDocument(title: title, text: doc.text, headings: doc.headings)
    }
}

/// Turns rich text into narration text: paragraphs separated by blank lines,
/// and short paragraphs set noticeably larger (or bold) than the body text
/// reported as headings.
enum AttributedTextExtractor {
    static func extract(_ attr: NSAttributedString) -> (text: String, headings: [String]) {
        let ns = attr.string as NSString
        var paragraphs: [(text: String, size: CGFloat, bold: Bool)] = []
        var sizeWeights: [CGFloat: Int] = [:]

        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { sub, range, _, _ in
            guard let sub else { return }
            let text = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            var size: CGFloat = 0
            var bold = true
            attr.enumerateAttribute(.font, in: range) { value, r, _ in
                guard let font = value as? NSFont else { bold = false; return }
                size = max(size, font.pointSize)
                if !font.fontDescriptor.symbolicTraits.contains(.bold) { bold = false }
                sizeWeights[font.pointSize, default: 0] += r.length
            }
            paragraphs.append((text, size, bold))
        }
        let body = sizeWeights.max { $0.value < $1.value }?.key ?? 12

        var headings: [String] = []
        for p in paragraphs where HeadingDetector.isCandidate(p.text) {
            if p.size >= body * 1.15 || (p.bold && p.size >= body) { headings.append(p.text) }
        }
        // Everything bold/large means no usable signal.
        if headings.count > 3, Double(headings.count) > Double(paragraphs.count) * 0.6 { headings = [] }
        return (paragraphs.map(\.text).joined(separator: "\n\n"), headings)
    }
}

/// Reads an EPUB: unzips it, follows container.xml → OPF → spine, and joins the
/// chapter documents in reading order. Each chapter's first heading becomes a
/// chapter marker.
enum EPUBExtractor {
    @MainActor
    static func extract(_ url: URL) -> ExtractedDocument? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Narrateify-EPUB-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        guard unzip(url, to: dir),
              let container = try? String(contentsOf: dir.appendingPathComponent("META-INF/container.xml"), encoding: .utf8),
              let opfPath = firstGroup(#"full-path\s*=\s*"([^"]+)""#, in: container) else { return nil }

        let opfURL = dir.appendingPathComponent(opfPath)
        guard let opf = try? String(contentsOf: opfURL, encoding: .utf8) else { return nil }
        let base = opfURL.deletingLastPathComponent()

        // Manifest: id → (href, properties).
        var manifest: [String: (href: String, properties: String)] = [:]
        for tag in allMatches(#"<item\b[^>]*>"#, in: opf) {
            let attrs = attributes(tag)
            if let id = attrs["id"], let href = attrs["href"] {
                manifest[id] = (href, attrs["properties"] ?? "")
            }
        }
        let spine = allMatches(#"<itemref\b[^>]*>"#, in: opf).compactMap { attributes($0)["idref"] }
        let title = firstGroup(#"<dc:title[^>]*>([\s\S]*?)</dc:title>"#, in: opf)
            .map(decodeEntities) ?? url.deletingPathExtension().lastPathComponent

        var parts: [String] = []
        var headings: [String] = []
        for idref in spine {
            guard let item = manifest[idref], !item.properties.contains("nav") else { continue }
            let href = item.href.removingPercentEncoding ?? item.href
            let fileURL = base.appendingPathComponent(href.components(separatedBy: "#")[0])
            // Never read outside the unpacked book.
            guard fileURL.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path),
                  let html = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let doc = ArticleExtractor.htmlDocument(html)
            let text = doc.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 20 else { continue }
            if let heading = doc.headings.first ?? firstHeading(html) {
                headings.append(heading)
            }
            parts.append(text)
        }
        guard !parts.isEmpty else { return nil }
        return ExtractedDocument(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                 text: parts.joined(separator: "\n\n"), headings: headings)
    }

    private static func unzip(_ url: URL, to dir: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-qq", "-o", url.path, "-d", dir.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0 || p.terminationStatus == 1   // 1 = warnings
    }

    /// The first <h1>/<h2> text of a chapter document.
    static func firstHeading(_ html: String) -> String? {
        guard let raw = firstGroup(#"<h[12][^>]*>([\s\S]*?)</h[12]>"#, in: html) else { return nil }
        let text = decodeEntities(raw.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    static func attributes(_ tag: String) -> [String: String] {
        var out: [String: String] = [:]
        guard let re = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*"([^"]*)""#) else { return out }
        let ns = tag as NSString
        for m in re.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            out[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2))
        }
        return out
    }

    static func decodeEntities(_ s: String) -> String {
        var t = s
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'",
                       "&#39;": "'", "&nbsp;": " ", "&#160;": " "] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }
}

/// One item waiting in the reading queue.
struct QueueItem: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var text: String
    var headings: [String] = []
}
