import AppKit
import SwiftUI

@MainActor
private final class OverlayState: ObservableObject {
    @Published var blocks: [TranslationBlock] = []
    @Published var status = "Translating with AI…"
    @Published var error: String?
    @Published var missingKey = false
    var target = "English"
    var fullTranslation: String { blocks.map(\.translation).joined(separator: "\n\n") }
    var original: String { blocks.map(\.original).joined(separator: "\n\n") }
}

@MainActor
final class TranslationOverlay {
    private let state = OverlayState()
    private let capture: CaptureResult
    private let settings: AppSettings
    private let openSettings: () -> Void
    private let openText: (String) -> Void
    private var overlay: FloatingPanel?
    private var pill: FloatingPanel?
    private var task: Task<Void, Never>?
    private var canvas: TranslationCanvas?

    init(
        capture: CaptureResult,
        settings: AppSettings,
        openSettings: @escaping () -> Void,
        openText: @escaping (String) -> Void
    ) {
        self.capture = capture
        self.settings = settings
        self.openSettings = openSettings
        self.openText = openText
    }

    var windows: [NSWindow] { [overlay, pill].compactMap { $0 } }

    func show() {
        guard let screen = NSScreen.screens.first(where: { $0.captureDisplayID == capture.displayID })
                ?? FloatingPanel.screen(containing: capture.rect) else { return }
        state.target = settings.targetLanguage
        let captureAppKit = FloatingPanel.appKitFrame(for: capture.rect)
        let topInset = min(28, max(0, screen.visibleFrame.maxY - captureAppKit.maxY))
        let bottomOverflow = min(240, max(0, captureAppKit.minY - screen.visibleFrame.minY))
        let rightOverflow = min(24, max(0, screen.visibleFrame.maxX - captureAppKit.maxX))
        let overlayFrame = CGRect(
            x: captureAppKit.minX,
            y: captureAppKit.minY - bottomOverflow,
            width: captureAppKit.width + rightOverflow,
            height: captureAppKit.height + topInset + bottomOverflow
        )
        let view = TranslationCanvas(
            capture: capture, state: state, frameSize: overlayFrame.size,
            contentOrigin: CGPoint(x: 0, y: topInset)
        )
        view.copyTranslation = { [weak self] in self?.copy(self?.state.fullTranslation ?? "") }
        view.copyOriginal = { [weak self] in self?.copy(self?.state.original ?? "") }
        view.openText = { [weak self] in self?.openAsText() }
        view.closeOverlay = { [weak self] in self?.close() }
        let window = FloatingPanel(frame: overlayFrame, content: EmptyView())
        window.contentView = view
        window.acceptsMouseMovedEvents = true
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.identifier = NSUserInterfaceItemIdentifier("debugTranslationOverlay")
        overlay = window
        canvas = view

        let pillSize = CGSize(width: 620, height: 42)
        let barFrame = ActionBar.frame(for: capture.rect, visibleFrame: screen.visibleFrame)
        let below = CGRect(
            x: barFrame.maxX - pillSize.width, y: barFrame.minY - pillSize.height - 6,
            width: pillSize.width, height: pillSize.height
        )
        let above = CGRect(
            x: barFrame.maxX - pillSize.width, y: barFrame.maxY + 6,
            width: pillSize.width, height: pillSize.height
        )
        let candidate = below.minY >= screen.visibleFrame.minY ? below : above
        let pillView = TranslationPill(
            state: state,
            copyTranslation: { [weak self] in self?.copy(self?.state.fullTranslation ?? "") },
            copyOriginal: { [weak self] in self?.copy(self?.state.original ?? "") },
            open: { [weak self] in self?.openAsText() },
            settings: openSettings,
            close: { [weak self] in self?.close() }
        )
        let pillWindow = FloatingPanel(
            frame: FloatingPanel.clampedFrame(candidate, to: screen.visibleFrame), content: pillView
        )
        pillWindow.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        pillWindow.identifier = NSUserInterfaceItemIdentifier("debugTranslationPill")
        pill = pillWindow
        window.orderFrontRegardless()
        pillWindow.orderFrontRegardless()
        startTranslation()
    }

    private func startTranslation() {
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let translator = InPlaceTranslator(settings: self.settings)
                let blocks = try await translator.translate(from: self.capture, target: self.state.target)
                try Task.checkCancellation()
                self.state.blocks = blocks
                self.state.status = "Translated to \(self.state.target) · hold to see original"
                self.canvas?.refreshToolTips()
                self.canvas?.needsDisplay = true
                if self.settings.autoCopy { self.copy(self.state.fullTranslation) }
                #if DEBUG
                self.writeSnapshot()
                #endif
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.state.error = error.localizedDescription
                if let error = error as? LLMError, error.needsSettings { self.state.missingKey = true }
                if error is Keychain.KeychainError { self.state.missingKey = true }
                self.canvas?.needsDisplay = true
            }
        }
    }

    private func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func openAsText() {
        openText(state.fullTranslation)
    }

    func close() {
        task?.cancel()
        task = nil
        canvas?.stop()
        canvas = nil
        overlay?.close()
        overlay = nil
        pill?.close()
        pill = nil
    }

    #if DEBUG
    private func writeSnapshot() {
        let entries: [[String: Any]] = state.blocks.enumerated().map { index, block in
            let colors = canvas?.colors(for: block.rect, index: index)
            return [
                "original": block.original,
                "translation": block.translation,
                "rect": [
                    "x": block.rect.minX, "y": block.rect.minY,
                    "width": block.rect.width, "height": block.rect.height
                ],
                "background": colors?.0.debugComponents ?? [],
                "textColor": colors?.1.debugComponents ?? []
            ]
        }
        if let data = try? JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            DebugSnapshots.writeText(json, file: "overlay.json")
        }
        DispatchQueue.main.async { DebugSnapshots.write(name: "overlay") }
    }
    #endif
}

@MainActor
private struct TranslationPill: View {
    @ObservedObject var state: OverlayState
    let copyTranslation: () -> Void
    let copyOriginal: () -> Void
    let open: () -> Void
    let settings: () -> Void
    let close: () -> Void
    @State private var copied: CopyKind?
    @State private var copyReset: Task<Void, Never>?

    private enum CopyKind { case translation, original }

    private func copy(_ kind: CopyKind) {
        switch kind {
        case .translation: copyTranslation()
        case .original: copyOriginal()
        }
        copied = kind
        copyReset?.cancel()
        copyReset = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            copied = nil
        }
    }

    private var statusColor: Color {
        if state.error != nil { return .red }
        return .primary
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(state.error ?? state.status)
                .font(.caption)
                .lineLimit(2)
                .foregroundStyle(statusColor)
            Spacer(minLength: 2)
            if state.missingKey {
                Button("Open Settings", action: settings)
            }
            Button(copied == .translation ? "Copied ✓" : "Copy translation") {
                copy(.translation)
            }.disabled(state.fullTranslation.isEmpty)
            Button(copied == .original ? "Copied ✓" : "Copy original") {
                copy(.original)
            }.disabled(state.original.isEmpty)
            Button("Open as text", action: open).disabled(state.fullTranslation.isEmpty)
            Button("Close", action: close)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor
private final class TranslationCanvas: NSView, NSViewToolTipOwner {
    private let capture: CaptureResult
    private let state: OverlayState
    private let pixels: ImagePixels
    private let contentOrigin: CGPoint
    private var captureSize: CGSize { capture.rect.size }
    private var modifierTimer: Timer?
    private var held = false
    private var optionHeld = NSEvent.modifierFlags.contains(.option)
    private var isDragging = false
    private var dragStartMouse: CGPoint = .zero
    private var dragStartOrigin: CGPoint = .zero
    private var fontSizeDelta: CGFloat = 0
    private var colorCache: [String: (NSColor, NSColor)] = [:]
    private var toolTipText: [NSView.ToolTipTag: String] = [:]
    private var mouseTracking: NSTrackingArea?
    var copyTranslation: () -> Void = {}
    var copyOriginal: () -> Void = {}
    var openText: () -> Void = {}
    var closeOverlay: () -> Void = {}
    override var isFlipped: Bool { true }

    private var controlBarY: CGFloat {
        contentOrigin.y >= 26 ? contentOrigin.y - 25 : 2
    }

    private var dragHandleRect: CGRect {
        let width: CGFloat = 64
        let x = max(4, captureSize.width - width - 2)
        return CGRect(x: x, y: controlBarY, width: width, height: 22)
    }

    private var increaseFontRect: CGRect {
        CGRect(x: dragHandleRect.minX - 30, y: controlBarY, width: 26, height: 22)
    }

    private var decreaseFontRect: CGRect {
        CGRect(x: increaseFontRect.minX - 28, y: controlBarY, width: 26, height: 22)
    }

    init(capture: CaptureResult, state: OverlayState, frameSize: CGSize, contentOrigin: CGPoint) {
        self.capture = capture
        self.state = state
        self.pixels = ImagePixels(image: capture.image)
        self.contentOrigin = contentOrigin
        super.init(frame: CGRect(origin: .zero, size: frameSize))
        modifierTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkModifier() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func viewRect(for captureRect: CGRect) -> CGRect {
        captureRect.offsetBy(dx: contentOrigin.x, dy: contentOrigin.y)
    }

    private func checkModifier() {
        let isHeld = NSEvent.modifierFlags.contains(.option)
        guard isHeld != optionHeld else { return }
        optionHeld = isHeld
        needsDisplay = true
    }

    func stop() {
        modifierTimer?.invalidate()
        modifierTimer = nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
        addCursorRect(decreaseFontRect, cursor: .pointingHand)
        addCursorRect(increaseFontRect, cursor: .pointingHand)
        addCursorRect(dragHandleRect, cursor: isDragging ? .closedHand : .openHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTracking { removeTrackingArea(mouseTracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        mouseTracking = area
    }

    private struct RenderItem {
        let text: String
        let toolTip: String
        var textRect: CGRect
        var patch: CGRect
        let fill: NSColor
        let border: NSColor
        let attributes: [NSAttributedString.Key: Any]
        let anchorY: CGFloat
    }

    private func resolvedItems() -> [RenderItem] {
        var rawItems: [RenderItem] = []
        for (index, block) in state.blocks.enumerated() {
            let translation = block.translation
            let lines = translation.components(separatedBy: .newlines)
            if !block.isMultiLine && lines.count == block.lines.count {
                let drawings = lineDrawings(lines, block: block, index: index)
                if drawings.allSatisfy({ !$0.wouldTruncate }) {
                    for (line, drawing) in zip(block.lines, drawings) {
                        rawItems.append(RenderItem(
                            text: drawing.text, toolTip: line.text,
                            textRect: drawing.textRect, patch: drawing.patch,
                            fill: drawing.background, border: drawing.border,
                            attributes: drawing.attributes, anchorY: line.rect.minY
                        ))
                    }
                    continue
                }
            }
            let blockColors = colors(for: block.rect, index: index)
            let style = overlayStyle(for: blockColors)
            let layout = blockTextLayout(
                translation, in: block.rect, blockIndex: index,
                fontSize: smoothedFontSize(for: block.estimatedFontSize),
                centered: block.centered, colors: (blockColors.0, style.text)
            )
            let patch = block.rect.union(layout.rect).insetBy(dx: -4, dy: -2)
            rawItems.append(RenderItem(
                text: translation, toolTip: block.original,
                textRect: layout.rect, patch: patch,
                fill: style.fill, border: style.border,
                attributes: layout.attributes, anchorY: block.rect.minY
            ))
        }

        let shifts = TranslationOverlay.resolveVerticalOverlaps(
            patches: rawItems.map(\.patch), anchors: rawItems.map(\.anchorY)
        )
        return zip(rawItems, shifts).map { item, dy in
            guard dy > 0 else { return item }
            var moved = item
            moved.textRect = item.textRect.offsetBy(dx: 0, dy: dy)
            moved.patch = item.patch.offsetBy(dx: 0, dy: dy)
            return moved
        }
    }

    func refreshToolTips() {
        removeAllToolTips()
        toolTipText.removeAll()
        let decTag = addToolTip(decreaseFontRect, owner: self, userData: nil)
        toolTipText[decTag] = "Decrease font size"
        let incTag = addToolTip(increaseFontRect, owner: self, userData: nil)
        toolTipText[incTag] = "Increase font size"
        let handleTag = addToolTip(dragHandleRect, owner: self, userData: nil)
        toolTipText[handleTag] = "Drag to move translation overlay"
        for item in resolvedItems() {
            let tag = addToolTip(viewRect(for: item.patch), owner: self, userData: nil)
            toolTipText[tag] = item.toolTip
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        toolTipText[tag] ?? ""
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if decreaseFontRect.contains(point) {
            fontSizeDelta = max(-6, fontSizeDelta - 1.5)
            refreshToolTips()
            needsDisplay = true
            return
        }
        if increaseFontRect.contains(point) {
            fontSizeDelta = min(14, fontSizeDelta + 1.5)
            refreshToolTips()
            needsDisplay = true
            return
        }
        if dragHandleRect.contains(point), let window {
            isDragging = true
            dragStartMouse = NSEvent.mouseLocation
            dragStartOrigin = window.frame.origin
            window.invalidateCursorRects(for: self)
            needsDisplay = true
            return
        }
        held = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - dragStartMouse.x
        let dy = current.y - dragStartMouse.y
        window.setFrameOrigin(CGPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
            return
        }
        held = false
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let actions: [(String, Selector)] = [
            ("Copy translation", #selector(copyTranslationAction)),
            ("Copy original", #selector(copyOriginalAction)),
            ("Open as text", #selector(openAction)),
            ("Close", #selector(closeAction))
        ]
        for (title, selector) in actions {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func copyTranslationAction() { copyTranslation() }
    @objc private func copyOriginalAction() { copyOriginal() }
    @objc private func openAction() { openText() }
    @objc private func closeAction() { closeOverlay() }

    func colors(for rect: CGRect, index: Int, line: Int? = nil) -> (NSColor, NSColor) {
        let key = "\(index):\(line.map(String.init) ?? "block")"
        if let cached = colorCache[key] { return cached }
        let result = pixels.colors(rect: rect, size: captureSize)
        colorCache[key] = result
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.clear.setFill()
        dirtyRect.fill()
        guard !held, !optionHeld else { return }
        if !state.blocks.isEmpty {
            drawDragHandle()
        }
        let items = resolvedItems()
        for item in items {
            drawPatch(viewRect(for: item.patch), fill: item.fill, border: item.border)
        }
        for item in items {
            (item.text as NSString).draw(
                with: viewRect(for: item.textRect),
                options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
                attributes: item.attributes
            )
        }
    }

    private func drawDragHandle() {
        drawControlPill(decreaseFontRect, label: "A−")
        drawControlPill(increaseFontRect, label: "A+")

        let rect = dragHandleRect
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor(deviceWhite: isDragging ? 0.10 : 0.16, alpha: 0.86).setFill()
        path.fill()
        NSColor(deviceWhite: 1.0, alpha: 0.28).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let iconSize: CGFloat = 11
        var textX = rect.minX + 8
        if let symbol = NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: "Move") {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
                .applying(.init(paletteColors: [.white]))
            if let configured = symbol.withSymbolConfiguration(config) {
                let iconRect = CGRect(x: rect.minX + 8, y: rect.midY - iconSize / 2, width: iconSize, height: iconSize)
                configured.draw(in: iconRect)
                textX = iconRect.maxX + 4
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let label = "Move" as NSString
        let labelSize = label.size(withAttributes: attributes)
        label.draw(
            at: CGPoint(x: textX, y: rect.midY - labelSize.height / 2),
            withAttributes: attributes
        )
    }

    private func drawControlPill(_ rect: CGRect, label: String) {
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor(deviceWhite: 0.16, alpha: 0.86).setFill()
        path.fill()
        NSColor(deviceWhite: 1.0, alpha: 0.28).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let text = label as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
            withAttributes: attributes
        )
    }

    private func drawPatch(_ rect: CGRect, fill: NSColor, border: NSColor) {
        let clamped = rect.intersection(bounds.insetBy(dx: 1, dy: 1))
        guard !clamped.isNull, !clamped.isEmpty else { return }
        let path = NSBezierPath(roundedRect: clamped, xRadius: 4, yRadius: 4)
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }

    private func overlayStyle(for sampled: (NSColor, NSColor)) -> (fill: NSColor, border: NSColor, text: NSColor) {
        let rgb = sampled.0.usingColorSpace(.deviceRGB) ?? sampled.0
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        if luminance > 0.5 {
            return (
                fill: NSColor(deviceRed: 0.94, green: 0.97, blue: 1.0, alpha: 0.82),
                border: NSColor(deviceRed: 0.58, green: 0.74, blue: 0.92, alpha: 0.45),
                text: NSColor(deviceRed: 0.06, green: 0.09, blue: 0.14, alpha: 1)
            )
        }
        return (
            fill: NSColor(deviceRed: 0.11, green: 0.15, blue: 0.22, alpha: 0.84),
            border: NSColor(deviceRed: 0.35, green: 0.48, blue: 0.66, alpha: 0.45),
            text: NSColor(deviceRed: 0.96, green: 0.98, blue: 1.0, alpha: 1)
        )
    }

    private func availableSpace(
        for rect: CGRect, blockIndex: Int, lineIndex: Int, background: NSColor,
        centered: Bool, singleLine: Bool
    ) -> (rect: CGRect, centered: Bool) {
        var leftEdge: CGFloat = 4
        var rightEdge = max(captureSize.width, bounds.width) - 4
        for (otherBlockIndex, block) in state.blocks.enumerated() {
            var obstacles = block.lines.enumerated().compactMap { otherLineIndex, line in
                otherBlockIndex == blockIndex && otherLineIndex == lineIndex ? nil : line.rect
            }
            if otherBlockIndex != blockIndex { obstacles.append(block.rect) }
            for obstacle in obstacles where obstacle.minY < rect.maxY && obstacle.maxY > rect.minY {
                if obstacle.minX > rect.minX { rightEdge = min(rightEdge, obstacle.minX - 6) }
                if obstacle.maxX < rect.maxX { leftEdge = max(leftEdge, obstacle.maxX + 6) }
            }
        }
        let rightBoundary = pixels.backgroundEdge(
            from: rect, size: captureSize, background: background, limit: min(captureSize.width - 4, rightEdge), direction: 1
        )
        let leftBoundary = centered ? pixels.backgroundEdge(
            from: rect, size: captureSize, background: background, limit: leftEdge, direction: -1
        ) : nil
        let symmetric = centered
        if let rightBoundary { rightEdge = min(rightEdge, rightBoundary - 4) }
        if symmetric, let leftBoundary { leftEdge = max(leftEdge, leftBoundary + 4) }
        leftEdge = symmetric ? min(rect.minX, leftEdge) : rect.minX
        rightEdge = max(rect.maxX, rightEdge)
        return (CGRect(x: leftEdge, y: rect.minY, width: rightEdge - leftEdge, height: rect.height), symmetric)
    }

    private struct LineDrawing {
        let text: String
        let textRect: CGRect
        let patch: CGRect
        let background: NSColor
        let border: NSColor
        let attributes: [NSAttributedString.Key: Any]
        let wouldTruncate: Bool
    }

    private func smoothedFontSize(for baseSize: CGFloat) -> CGFloat {
        let allSizes = state.blocks.map(\.estimatedFontSize)
        let similar = allSizes.filter { abs($0 - baseSize) <= baseSize * 0.25 }.sorted()
        let base: CGFloat
        if similar.isEmpty {
            base = baseSize
        } else {
            let middle = similar.count / 2
            base = similar.count.isMultiple(of: 2)
                ? (similar[middle - 1] + similar[middle]) / 2 : similar[middle]
        }
        return max(9, min(72, base + fontSizeDelta))
    }

    private func availableBottom(for rect: CGRect, blockIndex: Int) -> (limit: CGFloat, hasBlockBelow: Bool) {
        let maxCanvasY = bounds.maxY - contentOrigin.y - 4
        var bottom = maxCanvasY
        var hasBlockBelow = false
        for (otherIndex, other) in state.blocks.enumerated() where otherIndex != blockIndex {
            guard other.rect.minX < rect.maxX && other.rect.maxX > rect.minX else { continue }
            if other.rect.minY >= rect.maxY - 2 {
                bottom = min(bottom, other.rect.minY - 2)
                hasBlockBelow = true
            }
        }
        return (bottom, hasBlockBelow)
    }

    private func lineDrawings(_ lines: [String], block: TranslationBlock, index: Int) -> [LineDrawing] {
        return block.lines.enumerated().map { lineIndex, line in
            let fontSize = smoothedFontSize(for: line.estimatedFontSize)
            let lineColors = colors(for: line.rect, index: index, line: lineIndex)
            let space = availableSpace(
                for: line.rect, blockIndex: index, lineIndex: lineIndex,
                background: lineColors.0, centered: block.centered, singleLine: block.lines.count == 1
            )
            return prepareLine(lines[lineIndex], in: line.rect, available: space.rect,
                               fontSize: fontSize, centered: space.centered, colors: lineColors)
        }
    }

    private func prepareLine(
        _ text: String, in rect: CGRect, available: CGRect, fontSize: CGFloat,
        centered: Bool, colors: (NSColor, NSColor)
    ) -> LineDrawing {
        let style = overlayStyle(for: colors)
        let availableWidth = available.width
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let originalSize = fontSize
        var size = originalSize
        func attributes() -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size), .foregroundColor: style.text, .paragraphStyle: paragraph]
        }
        var measured = (text as NSString).size(withAttributes: attributes())
        var wouldTruncate = false
        if measured.width > availableWidth {
            var lower = max(10, originalSize * 0.85)
            var upper = originalSize
            size = lower
            measured = (text as NSString).size(withAttributes: attributes())
            if measured.width <= availableWidth {
                for _ in 0..<8 {
                    size = (lower + upper) / 2
                    if (text as NSString).size(withAttributes: attributes()).width <= availableWidth {
                        lower = size
                    } else {
                        upper = size
                    }
                }
                size = lower
                measured = (text as NSString).size(withAttributes: attributes())
            } else {
                wouldTruncate = true
            }
        }
        let width = min(availableWidth, ceil(measured.width))
        let x = centered ? available.midX - width / 2 : rect.minX
        let font = NSFont.systemFont(ofSize: size)
        let height = font.ascender - font.descender + font.leading
        let textRect = CGRect(x: x, y: rect.midY - height / 2, width: width, height: height)
        return LineDrawing(
            text: text, textRect: textRect,
            patch: rect.union(textRect).insetBy(dx: -4, dy: -1.5),
            background: style.fill, border: style.border, attributes: attributes(),
            wouldTruncate: wouldTruncate
        )
    }

    private func blockTextLayout(
        _ text: String, in rect: CGRect, blockIndex: Int, fontSize: CGFloat, centered: Bool,
        colors: (NSColor, NSColor)
    ) -> (rect: CGRect, attributes: [NSAttributedString.Key: Any]) {
        let space = availableSpace(
            for: rect, blockIndex: blockIndex, lineIndex: 0,
            background: colors.0, centered: centered, singleLine: false
        )
        let width = max(1, space.rect.width)
        let x = space.centered ? space.rect.minX : rect.minX
        let maxHeight = max(rect.height, (bounds.maxY - contentOrigin.y - 4) - rect.minY)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = space.centered ? .center : .left
        paragraph.lineBreakMode = .byWordWrapping
        let fitted = TranslationOverlay.fitBlockFontSize(
            text, width: width, maxHeight: maxHeight, fontSize: fontSize, paragraphStyle: paragraph
        )
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fitted.size),
            .foregroundColor: colors.1,
            .paragraphStyle: paragraph
        ]
        let height = min(max(rect.height, ceil(fitted.measuredHeight)), maxHeight)
        let textRect = CGRect(x: x, y: rect.minY, width: width, height: max(0, height))
        return (textRect, attributes)
    }
}

extension TranslationOverlay {
    nonisolated static func fitBlockFontSize(
        _ text: String, width: CGFloat, maxHeight: CGFloat, fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> (size: CGFloat, measuredHeight: CGFloat) {
        var size = fontSize
        let minSize = min(fontSize, max(10, fontSize * 0.85))
        func measure(_ currentSize: CGFloat) -> CGFloat {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: currentSize),
                .paragraphStyle: paragraphStyle
            ]
            return (text as NSString).boundingRect(
                with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes
            ).height
        }
        var measuredHeight = measure(size)
        while measuredHeight > maxHeight && size > minSize {
            size = max(minSize, size - 0.5)
            measuredHeight = measure(size)
        }
        return (size, measuredHeight)
    }

    /// Computes downward vertical shifts so horizontally overlapping pills never stack on top of each other.
    nonisolated static func resolveVerticalOverlaps(patches: [CGRect], anchors: [CGFloat], spacing: CGFloat = 2) -> [CGFloat] {
        guard patches.count == anchors.count, patches.count > 1 else {
            return [CGFloat](repeating: 0, count: patches.count)
        }
        let order = patches.indices.sorted { lhs, rhs in
            if abs(anchors[lhs] - anchors[rhs]) > 1 {
                return anchors[lhs] < anchors[rhs]
            }
            return patches[lhs].minX < patches[rhs].minX
        }
        var shifts = [CGFloat](repeating: 0, count: patches.count)
        var placed: [CGRect] = []
        for index in order {
            var patch = patches[index]
            var requiredTop = patch.minY
            for prev in placed {
                let horizontalOverlap = min(prev.maxX, patch.maxX) - max(prev.minX, patch.minX)
                if horizontalOverlap > 6 {
                    requiredTop = max(requiredTop, prev.maxY + spacing)
                }
            }
            let dy = max(0, requiredTop - patch.minY)
            shifts[index] = dy
            patch = patch.offsetBy(dx: 0, dy: dy)
            placed.append(patch)
        }
        return shifts
    }
}

private extension NSColor {
    var debugComponents: [CGFloat] {
        let color = usingColorSpace(.deviceRGB) ?? self
        return [color.redComponent, color.greenComponent, color.blueComponent]
    }
}

private struct ImagePixels {
    let width: Int
    let height: Int
    let data: [UInt8]

    init(image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        if let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        data = bytes
    }

    func colors(rect: CGRect, size: CGSize) -> (NSColor, NSColor) {
        guard size.width > 0, size.height > 0, width > 0, height > 0 else { return (.white, .black) }
        let x0 = max(0, min(width - 1, Int(rect.minX / size.width * CGFloat(width))))
        let x1 = max(x0 + 1, min(width, Int(ceil(rect.maxX / size.width * CGFloat(width)))))
        let y0 = max(0, min(height - 1, Int(rect.minY / size.height * CGFloat(height))))
        let y1 = max(y0 + 1, min(height, Int(ceil(rect.maxY / size.height * CGFloat(height)))))
        var ring: [[Double]] = []
        func add(_ x: Int, _ y: Int) {
            guard x >= 0, x < width, y >= 0, y < height else { return }
            ring.append(pixel(x, y))
        }
        for y in (y0 - 3)..<(y1 + 3) {
            for x in [x0 - 3, x0 - 2, x1 + 1, x1 + 2] { add(x, y) }
        }
        for x in x0..<x1 {
            for y in [y0 - 3, y0 - 2, y1 + 1, y1 + 2] { add(x, y) }
        }
        if ring.isEmpty { ring = [pixel(x0, y0)] }
        let background = (0..<3).map { channel in
            let values = ring.map { $0[channel] }.sorted()
            return values[values.count / 2]
        }
        let backgroundLuminance = luminance(background)
        var best = background
        var distance = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let candidate = pixel(x, y)
                let difference = abs(luminance(candidate) - backgroundLuminance)
                if difference > distance {
                    distance = difference
                    best = candidate
                }
            }
        }
        if contrast(luminance(best), backgroundLuminance) < 3.0 {
            best = contrast(0, backgroundLuminance) > contrast(1, backgroundLuminance) ? [0, 0, 0] : [1, 1, 1]
        }
        return (color(background), color(best))
    }

    func backgroundEdge(
        from rect: CGRect, size: CGSize, background: NSColor, limit: CGFloat, direction: Int
    ) -> CGFloat? {
        guard size.width > 0, size.height > 0, width > 0, height > 0,
              let rgb = background.usingColorSpace(.deviceRGB) else { return nil }
        let scaleX = CGFloat(width) / size.width
        let scaleY = CGFloat(height) / size.height
        let y0 = max(0, min(height - 1, Int(floor((rect.minY + rect.height * 0.15) * scaleY))))
        let y1 = max(y0 + 1, min(height, Int(ceil((rect.maxY - rect.height * 0.15) * scaleY))))
        let reference = [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)]
        var x = direction > 0 ? Int(ceil(rect.maxX * scaleX)) : Int(floor(rect.minX * scaleX)) - 1
        while x >= 0 && x < width {
            let edge = CGFloat(direction > 0 ? x : x + 1) / scaleX
            if direction > 0 ? edge >= limit : edge <= limit { break }
            var channels = [[Double]](repeating: [], count: 3)
            for y in y0..<y1 {
                let value = pixel(x, y)
                for channel in 0..<3 { channels[channel].append(value[channel]) }
            }
            let distance = (0..<3).reduce(0.0) { sum, channel in
                let values = channels[channel].sorted()
                let difference = values[values.count / 2] - reference[channel]
                return sum + difference * difference
            }
            if distance > 0.12 * 0.12 { return edge }
            x += direction
        }
        return nil
    }

    private func pixel(_ x: Int, _ y: Int) -> [Double] {
        let index = (y * width + x) * 4
        return (0..<3).map { Double(data[index + $0]) / 255 }
    }

    private func luminance(_ rgb: [Double]) -> Double {
        let components = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
    }

    private func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private func color(_ rgb: [Double]) -> NSColor {
        NSColor(deviceRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
    }
}
