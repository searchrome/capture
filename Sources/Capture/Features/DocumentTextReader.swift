import AppKit
import ApplicationServices
import PDFKit

/// Reads only the focused window of the app captured when the command was invoked.
struct DocumentTextReader {
    struct Output {
        let text: String
        let isPartial: Bool
    }

    struct ReadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func read(pid: pid_t) throws -> Output {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let window = element(app, kAXFocusedWindowAttribute) else {
            throw ReadError(message: "The app does not expose an active window. Try Image → Text instead.")
        }
        if let focused = element(app, kAXFocusedUIElementAttribute) {
            if isSecure(focused) {
                throw ReadError(message: "Capture cannot read protected text fields.")
            }
            if let text = try selectedText(from: focused, in: window) {
                return Output(text: text, isPartial: false)
            }
        }
        // Only local files: reading a browser document never triggers a network download.
        if let path = attribute(window, kAXDocumentAttribute) as? String,
           let url = URL(string: path), url.isFileURL, url.pathExtension.lowercased() == "pdf",
           let pdf = PDFDocument(url: url) {
            guard let text = pdf.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReadError(message: "This PDF has no readable text layer. Choose Capture an area…, select the text, then click Image → Text.")
            }
            return Output(text: text, isPartial: false)
        }

        var foundDocument = false
        var visited = Set<AXUIElement>()
        var nodes = 0
        var truncated = false
        let deadline = Date().addingTimeInterval(12)
        func walk(_ node: AXUIElement, depth: Int, documentOnly: Bool) throws -> [String] {
            try Task.checkCancellation()
            guard depth < 80, nodes < 15_000, Date() < deadline else {
                truncated = true
                return []
            }
            guard visited.insert(node).inserted else { return [] }
            nodes += 1
            let role = attribute(node, kAXRoleAttribute) as? String ?? ""
            guard !isSecure(node) else { return [] }
            let isDocument = role == "AXWebArea" || role == "AXTextArea"
            if isDocument { foundDocument = true }
            if !documentOnly || isDocument {
                if ["AXStaticText", "AXTextArea", "AXTextField"].contains(role),
                   let value = attribute(node, kAXValueAttribute) as? String,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return [value]
                }
            }
            let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            var lines: [String] = []
            for child in children {
                lines += try walk(child, depth: depth + 1, documentOnly: documentOnly && !isDocument)
                if truncated { break }
            }
            return lines
        }
        var lines = try walk(window, depth: 0, documentOnly: true)
        if lines.isEmpty && !truncated && !foundDocument {
            visited.removeAll()
            lines = try walk(window, depth: 0, documentOnly: false)
        }
        guard !lines.isEmpty else {
            throw ReadError(message: "No readable text was exposed by this window. Try Image → Text for scanned PDFs, images, or unsupported apps.")
        }
        return Output(text: lines.joined(separator: "\n"),
                      isPartial: truncated)
    }

    private func selectedText(from focused: AXUIElement, in window: AXUIElement) throws -> String? {
        var current = focused
        let deadline = Date().addingTimeInterval(2)
        // A browser may expose the selection on the containing web area instead
        // of on the focused element itself.
        for _ in 0..<12 {
            try Task.checkCancellation()
            guard Date() < deadline, !CFEqual(current, window), !isSecure(current) else { break }
            if CFEqual(current, focused) || attribute(current, kAXRoleAttribute) as? String == "AXWebArea" {
                if let text = attribute(current, kAXSelectedTextAttribute) as? String, !text.isEmpty {
                    return text
                }
                if let text = textForSelectedRange(in: current) { return text }
            }
            guard let parent = element(current, kAXParentAttribute), !CFEqual(parent, current) else { break }
            current = parent
        }
        return nil
    }

    private func textForSelectedRange(in node: AXUIElement) -> String? {
        guard let value = attribute(node, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let rangeValue = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(rangeValue) == .cfRange,
              AXValueGetValue(rangeValue, .cfRange, &range),
              range.location >= 0, range.length > 0 else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            node, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &result
        ) == .success, let text = result as? String, !text.isEmpty else { return nil }
        return text
    }

    private func isSecure(_ node: AXUIElement) -> Bool {
        attribute(node, kAXSubroleAttribute) as? String == "AXSecureTextField"
    }

    private func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(node, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
