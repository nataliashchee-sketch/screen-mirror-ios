import PDFKit
import UIKit
import UniformTypeIdentifiers
import WebKit

/// Turns PDFs, Word, PowerPoint, Excel, Pages-exported and image files into a PDFDocument.
@MainActor
enum DocumentLoader {
    static let supportedTypes: [UTType] = {
        var types: [UTType] = [.pdf, .image, .rtf, .plainText, .html]
        for id in ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc",
                   "org.openxmlformats.presentationml.presentation", "com.microsoft.powerpoint.ppt",
                   "org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls"] {
            if let type = UTType(id) { types.append(type) }
        }
        return types
    }()

    static func isPresentation(_ url: URL) -> Bool {
        ["pptx", "ppt", "key"].contains(url.pathExtension.lowercased())
    }

    static func load(_ url: URL) async throws -> PDFDocument {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let local = MediaPreparer.tempDirectory.appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
        try? FileManager.default.removeItem(at: local)
        try FileManager.default.copyItem(at: url, to: local)

        if let type = UTType(filenameExtension: local.pathExtension) {
            if type.conforms(to: .pdf), let document = PDFDocument(url: local) { return document }
            if type.conforms(to: .image), let image = UIImage(contentsOfFile: local.path), let page = PDFPage(image: image) {
                let document = PDFDocument()
                document.insert(page, at: 0)
                return document
            }
        }
        let pageSize = isPresentation(local) ? CGSize(width: 1280, height: 720) : CGSize(width: 595, height: 842)
        let data = try await WebRenderer().renderPDF(of: local, pageSize: pageSize)
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return document
    }

    /// Renders a page to an image for the TV.
    static func image(of page: PDFPage, width: CGFloat) -> UIImage {
        let bounds = page.bounds(for: .mediaBox)
        let scale = width / max(bounds.width, 1)
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: size, for: .mediaBox)
    }
}

/// Loads a document in a hidden WKWebView and prints it into PDF pages.
@MainActor
final class WebRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?

    func renderPDF(of url: URL, pageSize: CGSize) async throws -> Data {
        let webView = WKWebView(frame: CGRect(origin: .zero, size: CGSize(width: pageSize.width, height: pageSize.height)))
        webView.navigationDelegate = self
        self.webView = webView
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        // Give Office documents a moment to lay out.
        try? await Task.sleep(for: .milliseconds(800))
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
        let paper = CGRect(origin: .zero, size: pageSize)
        renderer.setValue(paper, forKey: "paperRect")
        renderer.setValue(paper.insetBy(dx: 12, dy: 12), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for index in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: index, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        self.webView = nil
        return data as Data
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
