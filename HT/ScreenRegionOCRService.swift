import AppKit
import ScreenCaptureKit
import Vision

// MARK: - Screen Region OCR (offline)

/// Native, offline OCR for a user-selected screen rectangle.
///
/// Flow: crosshair overlay on every screen with subtle dimming outside the
/// selection and a crisp solid stroke border around it (Esc cancels) →
/// ScreenCaptureKit capture of just the selected region on its display →
/// Vision `VNRecognizeTextRequest` (accurate, automatic language detection for
/// Simplified/Traditional Chinese, Russian and English) running entirely off
/// the main thread → deliver joined lines to HT Area A.
@MainActor
final class ScreenRegionOCRService {
    static let shared = ScreenRegionOCRService()

    private var overlayWindows: [OCRSelectionWindow] = []
    private var selectionViews: [OCRSelectionView] = []
    private var eventMonitors: [Any] = []
    private var notificationObservers: [NSObjectProtocol] = []
    private var previousFrontmostApp: NSRunningApplication?
    private var isSelecting = false

    private init() {}

    /// Presents the crosshair selection overlay across all screens.
    /// Safe to call from the Area A button or the global ⌥⌘§ hotkey.
    func startSelection() {
        guard !isSelecting else { return }

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        previousFrontmostApp = NSWorkspace.shared.frontmostApplication
        isSelecting = true

        // Activate HT BEFORE registering the willResignActive cancel observer so
        // activating our own overlay windows never cancels the session.
        NSApp.activate(ignoringOtherApps: true)

        let mouseLocation = NSEvent.mouseLocation
        var keyWindow: OCRSelectionWindow?

        for screen in screens {
            let view = OCRSelectionView(
                screenFrame: screen.frame,
                originScreen: screen,
                onFinish: { [weak self] rect, originScreen in
                    self?.finishSelection(rect: rect, screen: originScreen)
                },
                onCancel: { [weak self] in
                    self?.cancelSelection()
                }
            )
            let window = OCRSelectionWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.acceptsMouseMovedEvents = true
            window.contentView = view
            window.orderFrontRegardless()

            if keyWindow == nil, screen.frame.contains(mouseLocation) {
                keyWindow = window
            }

            overlayWindows.append(window)
            selectionViews.append(view)
        }

        if let activeOverlay = keyWindow ?? overlayWindows.first {
            activeOverlay.makeKeyAndOrderFront(nil)
            if let contentView = activeOverlay.contentView {
                activeOverlay.makeFirstResponder(contentView)
            }
        }

        installOverlayMonitors()
    }

    private func installOverlayMonitors() {
        let escapeHandler: (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == 53 else { return } // kVK_Escape
            self?.cancelSelection()
        }
        let redrawViews = { [weak self] in
            self?.selectionViews.forEach { $0.needsDisplay = true }
        }

        eventMonitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 {
                    escapeHandler(event)
                    return nil
                }
                return event
            } as Any,
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                escapeHandler(event)
            } as Any,
            NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
                redrawViews()
                return event
            } as Any,
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
                redrawViews()
            } as Any
        ]

        notificationObservers = [
            NotificationCenter.default.addObserver(
                forName: NSApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cancelSelection()
                }
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cancelSelection()
                }
            }
        ]
    }

    private func cancelSelection() {
        guard isSelecting else { return }
        let previousApp = previousFrontmostApp
        dismissOverlay()
        Self.restoreFocus(to: previousApp)
    }

    private static func restoreFocus(to app: NSRunningApplication?) {
        // Give focus back to the app the user was working in before selecting.
        if let app, app.bundleIdentifier != Bundle.main.bundleIdentifier {
            app.activate(options: [])
        }
    }

    private func dismissOverlay() {
        isSelecting = false
        eventMonitors.forEach { NSEvent.removeMonitor($0) }
        eventMonitors.removeAll()
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        notificationObservers.removeAll()
        selectionViews.removeAll()
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        NSCursor.arrow.set()
    }

    private func finishSelection(rect: CGRect?, screen: NSScreen?) {
        guard isSelecting else { return }
        let overlayWindowIDs = overlayWindows.map { CGWindowID($0.windowNumber) }
        let previousApp = previousFrontmostApp
        let screenFrame = screen?.frame
        let displayID: CGDirectDisplayID? = screen.flatMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                .map { CGDirectDisplayID($0.uint32Value) }
        }
        let backingScale = screen?.backingScaleFactor ?? 2
        dismissOverlay()

        guard let rect, let screenFrame, rect.width >= 4, rect.height >= 4 else { return }

        Task.detached(priority: .userInitiated) {
            let result = await Self.recognizeText(
                in: rect,
                screenFrame: screenFrame,
                displayID: displayID,
                backingScale: backingScale,
                excludingWindowIDs: Set(overlayWindowIDs)
            )
            await MainActor.run {
                switch result {
                case .recognized(let text):
                    if text.isEmpty {
                        ScreenRegionOCRService.restoreFocus(to: previousApp)
                    } else {
                        GlobalInputManager.shared.onInputCaptured?(text)
                    }
                case .noText:
                    print("[ScreenRegionOCR] Selection produced no recognized text")
                    ScreenRegionOCRService.restoreFocus(to: previousApp)
                case .permissionRequired:
                    _ = CGRequestScreenCaptureAccess()
                    ScreenRegionOCRService.showPermissionAlertIfNeeded()
                case .failed(let message):
                    print("[ScreenRegionOCR] Failed: \(message)")
                    ScreenRegionOCRService.restoreFocus(to: previousApp)
                }
            }
        }
    }

    private static func showPermissionAlertIfNeeded() {
        guard CGPreflightScreenCaptureAccess() == false else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Screen Recording Permission Needed"
        alert.informativeText = "Screen Region OCR uses ScreenCaptureKit to read the selected part of the screen. Allow HT in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Capture + Vision

    private enum OCRResult: Sendable {
        case recognized(String)
        case noText
        case permissionRequired
        case failed(String)
    }

    /// Runs entirely off the main actor (`@concurrent` forces the global
    /// concurrent executor even with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`
    /// and Approachable Concurrency): ScreenCaptureKit display capture of only
    /// the selected rect, then synchronous Vision OCR on a background thread.
    @concurrent nonisolated private static func recognizeText(
        in region: CGRect,
        screenFrame: CGRect,
        displayID: CGDirectDisplayID?,
        backingScale: CGFloat,
        excludingWindowIDs: Set<CGWindowID>
    ) async -> OCRResult {
        // Let the overlay windows disappear from the compositor before capture.
        try? await Task.sleep(nanoseconds: 120_000_000)

        let clipped = region.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4 else {
            return .noText
        }

        // ScreenCaptureKit sourceRect uses top-left display-local coordinates,
        // whereas AppKit screen frames are bottom-left global coordinates.
        let localX = clipped.minX - screenFrame.minX
        let localFromBottom = clipped.minY - screenFrame.minY
        let localTopY = screenFrame.height - (localFromBottom + clipped.height)
        let sourceRect = CGRect(
            x: localX,
            y: localTopY,
            width: clipped.width,
            height: clipped.height
        )

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            guard let display = matchDisplay(
                for: screenFrame,
                displayID: displayID,
                in: content.displays
            ) else {
                return .failed("No ScreenCaptureKit display matched \(screenFrame)")
            }

            let excluded = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let config = SCStreamConfiguration()
            config.captureResolution = .best
            config.showsCursor = false
            config.sourceRect = sourceRect
            config.width = max(1, Int((sourceRect.width * backingScale).rounded()))
            config.height = max(1, Int((sourceRect.height * backingScale).rounded()))
            config.pixelFormat = kCVPixelFormatType_32BGRA

            let regionImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )

            let text = try performVisionOCR(on: regionImage)
            return text.isEmpty ? .noText : .recognized(text)
        } catch {
            if !CGPreflightScreenCaptureAccess() {
                return .permissionRequired
            }
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private static func matchDisplay(
        for frame: CGRect,
        displayID: CGDirectDisplayID?,
        in displays: [SCDisplay]
    ) -> SCDisplay? {
        if let displayID, let exact = displays.first(where: { $0.displayID == displayID }) {
            return exact
        }
        return displays.first {
            abs($0.frame.width - frame.width) <= 2
                && abs($0.frame.height - frame.height) <= 2
        } ?? displays.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? displays.first
    }

    /// Synchronous Vision request executed on whatever background thread the
    /// `@concurrent` caller is running on (never the main thread).
    nonisolated private static func performVisionOCR(on image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "ru-RU", "en-US"]

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let joined = joinObservations(observations)
        print("[ScreenRegionOCR] Recognized \(observations.count) observations on mainThread=\(Thread.isMainThread) (\(joined.count) chars)")
        return joined
    }

    private struct RecognizedToken {
        let text: String
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
    }

    /// Joins Vision observations into top-to-bottom lines, left-to-right within
    /// each line. Adjacent Hanzi (and CJK punctuation) are joined without spaces;
    /// other scripts keep spaces between tokens.
    nonisolated private static func joinObservations(_ observations: [VNRecognizedTextObservation]) -> String {
        let tokens: [RecognizedToken] = observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return RecognizedToken(
                text: text,
                x: observation.boundingBox.minX,
                y: observation.boundingBox.midY,
                height: observation.boundingBox.height
            )
        }
        guard !tokens.isEmpty else { return "" }

        let averageHeight = tokens.reduce(CGFloat(0)) { $0 + $1.height } / CGFloat(tokens.count)
        let lineTolerance = max(0.006, averageHeight * 0.6)

        // Group into lines top-down (Vision's y=1 is top), then sort each line
        // left-to-right without relying on a non-transitive sort comparator.
        var lines: [[RecognizedToken]] = []
        for token in tokens.sorted(by: { $0.y > $1.y }) {
            if let anchor = lines.last?.first, abs(token.y - anchor.y) <= lineTolerance {
                lines[lines.count - 1].append(token)
            } else {
                lines.append([token])
            }
        }

        let joinedLines = lines.map { line -> String in
            var result = ""
            var previous: String?
            for token in line.sorted(by: { $0.x < $1.x }) {
                if let previous,
                   !isCJKJoiner(previous.unicodeScalars.last),
                   !isCJKJoiner(token.text.unicodeScalars.first) {
                    result += " "
                }
                result += token.text
                previous = token.text
            }
            return result.trimmingCharacters(in: .whitespaces)
        }
        return joinedLines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    nonisolated private static func isCJKJoiner(_ scalar: UnicodeScalar?) -> Bool {
        guard let value = scalar?.value else { return false }
        return (0x3400...0x4DBF).contains(value)
            || (0x4E00...0x9FFF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0x3000...0x303F).contains(value)
            || (0xFF00...0xFF65).contains(value)
    }
}

// MARK: - Crosshair Overlay

private final class OCRSelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class OCRSelectionView: NSView {
    private let screenFrame: CGRect
    private let originScreen: NSScreen
    private let onFinish: (CGRect?, NSScreen?) -> Void
    private let onCancel: () -> Void
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?

    init(
        screenFrame: CGRect,
        originScreen: NSScreen,
        onFinish: @escaping (CGRect?, NSScreen?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.screenFrame = screenFrame
        self.originScreen = originScreen
        self.onFinish = onFinish
        self.onCancel = onCancel
        super.init(frame: NSRect(origin: .zero, size: screenFrame.size))
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        dragStart = point
        dragCurrent = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = NSEvent.mouseLocation
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = NSEvent.mouseLocation
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        ).intersection(originScreen.frame)
        dragStart = nil
        dragCurrent = nil
        needsDisplay = false
        onFinish(rect.isNull ? nil : rect, originScreen)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let scale = window?.backingScaleFactor ?? originScreen.backingScaleFactor
        let pixelUnit = 1.0 / max(scale, 1)

        // 1. Subtle crosshair hairlines (drawn beneath the dimming so they read
        //    as part of the dimmed background outside the selection).
        let mouse = NSEvent.mouseLocation
        let localMouse = NSPoint(
            x: mouse.x - screenFrame.origin.x,
            y: mouse.y - screenFrame.origin.y
        )
        if bounds.contains(localMouse) {
            let mx = (localMouse.x * scale).rounded() / scale
            let my = (localMouse.y * scale).rounded() / scale
            let crosshair = NSBezierPath()
            crosshair.move(to: NSPoint(x: bounds.minX, y: my))
            crosshair.line(to: NSPoint(x: bounds.maxX, y: my))
            crosshair.move(to: NSPoint(x: mx, y: bounds.minY))
            crosshair.line(to: NSPoint(x: mx, y: bounds.maxY))
            crosshair.lineWidth = max(1, 2 * pixelUnit)
            NSColor.white.withAlphaComponent(0.38).setStroke()
            crosshair.stroke()
        }

        // 2. Selection rect in local view coordinates, clipped to this screen.
        var localSelection: NSRect?
        if let start = dragStart, let current = dragCurrent {
            let globalRect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
            let local = globalRect
                .offsetBy(dx: -screenFrame.origin.x, dy: -screenFrame.origin.y)
                .intersection(bounds)
            if !local.isNull, local.width > 0, local.height > 0 {
                localSelection = local
            }
        }

        // 3. Subtle dimming strictly outside the selection (selection itself
        //    stays clear so the text being captured is easy to read). A single
        //    even-odd fill leaves no hairline seams between outside rectangles.
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.beginPath()
            context.addRect(bounds)
            if let sel = localSelection {
                context.addRect(sel)
            }
            context.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        // 4. Crisp, solid, high-contrast stroke border aligned to physical pixels.
        guard let localSelection else { return }
        let borderWidth: CGFloat = 2
        // Align the outer edge of the selection to the pixel grid so the inner
        // 2pt stroke sits exactly on integer device pixels with zero blur.
        let aligned = NSRect(
            x: (localSelection.origin.x * scale).rounded() / scale,
            y: (localSelection.origin.y * scale).rounded() / scale,
            width: (localSelection.width * scale).rounded() / scale,
            height: (localSelection.height * scale).rounded() / scale
        )
        let strokeRect = aligned.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
        guard strokeRect.width > 0, strokeRect.height > 0 else { return }

        let keylinePath = NSBezierPath(rect: strokeRect)
        keylinePath.lineWidth = borderWidth + 2
        keylinePath.lineJoinStyle = .miter
        keylinePath.lineCapStyle = .butt
        NSColor.black.withAlphaComponent(0.5).setStroke()
        keylinePath.stroke()

        let borderPath = NSBezierPath(rect: strokeRect)
        borderPath.lineWidth = borderWidth
        borderPath.lineJoinStyle = .miter
        borderPath.lineCapStyle = .butt
        NSColor.white.setStroke()
        borderPath.stroke()
    }
}
