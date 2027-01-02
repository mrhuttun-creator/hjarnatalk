import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Controls the installed Mirror for Panasonic TV menu bar app.
/// Uses the macOS Accessibility tree to drive its menu-bar popover.
enum PanasonicMirrorAppAutomation {
    private static let bundleIdentifier = "tv.airbeam.mirrorforpanasonictv"
    private static let preferredSource = "HT - TV Display"

    static func startMirroring() async throws {
        try await ensureApplicationIsRunning()
        // Give the menu bar extra a moment to register after a cold launch.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let sourcePopupMatches: (AXUIElement) -> Bool = { element in
            let role = accessibilityString(element, attribute: kAXRoleAttribute as String)
            let value = accessibilityString(element, attribute: kAXValueAttribute as String) ?? ""
            let label = accessibilityLabels(element).joined(separator: " ")
            return role == (kAXPopUpButtonRole as String)
                && (value.localizedCaseInsensitiveContains("display")
                    || value == preferredSource
                    || label.localizedCaseInsensitiveContains("source"))
        }

        var searchRoots = accessibilityRoots()
        let sourcePopup: AXUIElement
        if let alreadyOpen = findElement(in: searchRoots, matching: sourcePopupMatches) {
            // A previous attempt may have left the popover open; pressing the
            // status item again would close it.
            sourcePopup = alreadyOpen
        } else {
            let statusItem = try clickMirrorStatusItem()
            searchRoots = accessibilityRoots(startingWith: statusItem)
            // The popover is an accessibility child of the menu-bar extra, not
            // a conventional window.
            try await Task.sleep(nanoseconds: 400_000_000)
            sourcePopup = try await waitForElement(
                in: searchRoots,
                failure: .sourceControlNotFound,
                matching: sourcePopupMatches
            )
        }

        let selectedSource = accessibilityString(sourcePopup, attribute: kAXValueAttribute as String) ?? ""
        if selectedSource != preferredSource {
            guard AXUIElementPerformAction(sourcePopup, kAXPressAction as CFString) == .success else {
                throw AutomationError.cannotOpenSourceMenu
            }
            try await Task.sleep(nanoseconds: 250_000_000)

            let sourceItem = try await waitForElement(
                in: searchRoots,
                failure: .sourceOptionNotFound
            ) { element in
                accessibilityLabels(element).contains(where: { $0 == preferredSource })
            }
            guard AXUIElementPerformAction(sourceItem, kAXPressAction as CFString) == .success else {
                throw AutomationError.cannotSelectSource
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }

        let startButton = try await waitForElement(
            in: searchRoots,
            failure: .startButtonNotFound
        ) { element in
            let role = accessibilityString(element, attribute: kAXRoleAttribute as String) ?? ""
            return role == (kAXButtonRole as String)
                && accessibilityLabels(element).contains(where: { $0 == "Start Mirroring" })
        }
        guard AXUIElementPerformAction(startButton, kAXPressAction as CFString) == .success else {
            throw AutomationError.cannotStartMirroring
        }
    }

    /// Clicks the app's status item through macOS's Extras menu-bar AX tree.
    /// AppleScript's SystemUIServer menu-bar list does not consistently expose
    /// third-party status items on recent macOS versions.
    private static func clickMirrorStatusItem() throws -> AXUIElement {
        guard AXIsProcessTrusted() else {
            throw AutomationError.accessibilityPermissionMissing
        }

        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { !$0.isTerminated }) else {
            throw AutomationError.applicationNotRunning
        }

        // Ask the Mirror app's own AX application element for its menu-bar
        // extra. This avoids guessing whether the icon is called "FR", has a
        // description, or uses a particular accessibility role.
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let value = accessibilityValue(appElement, attribute: kAXExtrasMenuBarAttribute as String) else {
            throw AutomationError.statusItemNotExposed
        }

        let items: [AXUIElement]
        if let item = accessibilityElement(value) {
            items = [item]
        } else if let array = value as? [AXUIElement] {
            items = array
        } else {
            items = []
        }

        guard !items.isEmpty else {
            throw AutomationError.statusItemNotExposed
        }
        var failures: [String] = []
        for item in items {
            var actionNames: CFArray?
            _ = AXUIElementCopyActionNames(item, &actionNames)
            let actions = (actionNames as? [String]) ?? []

            let pressResult = AXUIElementPerformAction(item, kAXPressAction as CFString)
            if pressResult == .success {
                return item
            }

            var results = ["AXPress: \(pressResult.rawValue)"]
            if actions.contains("AXShowMenu") {
                let showMenuResult = AXUIElementPerformAction(item, "AXShowMenu" as CFString)
                if showMenuResult == .success {
                    return item
                }
                results.append("AXShowMenu: \(showMenuResult.rawValue)")
            }

            // Some menu-bar extras are visible in Accessibility but advertise
            // no press action. Use their AX frame to send a real mouse click.
            if clickAtCenter(of: item) {
                return item
            }
            results.append("CoreGraphics click: unavailable AX position/size or event creation failed")
            failures.append("actions [\(actions.joined(separator: ", "))], \(results.joined(separator: "; "))")
        }
        throw AutomationError.statusItemCouldNotOpen(failures.joined(separator: " | "))
    }

    private static func clickAtCenter(of element: AXUIElement) -> Bool {
        guard let positionValue = accessibilityValue(element, attribute: kAXPositionAttribute as String),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue = accessibilityValue(element, attribute: kAXSizeAttribute as String),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return false
        }

        let positionAXValue = unsafeBitCast(positionValue, to: AXValue.self)
        let sizeAXValue = unsafeBitCast(sizeValue, to: AXValue.self)
        guard AXValueGetType(positionAXValue) == .cgPoint,
              AXValueGetType(sizeAXValue) == .cgSize else {
            return false
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionAXValue, .cgPoint, &origin),
              AXValueGetValue(sizeAXValue, .cgSize, &size) else {
            return false
        }

        let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        guard let mouseDown = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: center,
            mouseButton: .left
        ), let mouseUp = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseUp,
            mouseCursorPosition: center,
            mouseButton: .left
        ) else {
            return false
        }

        mouseDown.post(tap: .cghidEventTap)
        mouseUp.post(tap: .cghidEventTap)
        return true
    }

    private static func accessibilityRoots(startingWith extraRoot: AXUIElement? = nil) -> [AXUIElement] {
        var roots = [AXUIElementCreateSystemWide()]
        if let extraRoot { roots.insert(extraRoot, at: 0) }
        for bundleID in ["com.apple.systemuiserver", "com.apple.controlcenter", bundleIdentifier] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where !app.isTerminated {
                roots.append(AXUIElementCreateApplication(app.processIdentifier))
            }
        }
        return roots
    }

    private static func waitForElement(
        in roots: [AXUIElement],
        failure: AutomationError,
        matching predicate: (AXUIElement) -> Bool
    ) async throws -> AXUIElement {
        for _ in 0..<20 {
            for root in roots {
                if let match = findElement(in: root, depth: 0, matching: predicate) {
                    return match
                }
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw failure
    }

    private static func findElement(
        in roots: [AXUIElement],
        matching predicate: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        for root in roots {
            if let match = findElement(in: root, depth: 0, matching: predicate) {
                return match
            }
        }
        return nil
    }

    private static func findElement(
        in element: AXUIElement,
        depth: Int,
        matching predicate: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        guard depth < 10 else { return nil }
        if predicate(element) { return element }
        // Menu-bar popovers are exposed as application windows on some macOS
        // versions, rather than as AXChildren of the status item. Traverse both
        // paths so the controls HT sees in the popover are discoverable.
        for attribute in [kAXChildrenAttribute as String, kAXWindowsAttribute as String, kAXMenuBarAttribute as String] {
            guard let value = accessibilityValue(element, attribute: attribute) else { continue }
            let children: [AXUIElement]
            if let child = accessibilityElement(value) {
                children = [child]
            } else if let elements = value as? [AXUIElement] {
                children = elements
            } else {
                continue
            }
            for child in children {
                if let match = findElement(in: child, depth: depth + 1, matching: predicate) {
                    return match
                }
            }
        }
        return nil
    }

    private static func accessibilityString(_ element: AXUIElement, attribute: String) -> String? {
        accessibilityValue(element, attribute: attribute) as? String
    }

    private static func accessibilityLabels(_ element: AXUIElement) -> [String] {
        [
            accessibilityString(element, attribute: kAXDescriptionAttribute as String),
            accessibilityString(element, attribute: kAXTitleAttribute as String),
            accessibilityString(element, attribute: "AXLabel"),
            accessibilityString(element, attribute: kAXValueAttribute as String)
        ].compactMap { $0 }
    }

    private static func accessibilityElement(_ value: CFTypeRef) -> AXUIElement? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func accessibilityValue(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private static func ensureApplicationIsRunning() async throws {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { !$0.isTerminated }) {
            // Match `tell application "Mirror for Panasonic TV" to activate`:
            // bring an already-running menu-bar app forward before accessing
            // its extra through Accessibility.
            _ = app.activate(options: [])
            return
        }

        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw AutomationError.applicationNotInstalled
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
        } catch {
            throw AutomationError.applicationCouldNotLaunch(error.localizedDescription)
        }
    }
}

private enum AutomationError: LocalizedError {
    case accessibilityPermissionMissing
    case applicationNotRunning
    case statusItemNotExposed
    case statusItemCouldNotOpen(String)
    case sourceControlNotFound
    case cannotOpenSourceMenu
    case sourceOptionNotFound
    case cannotSelectSource
    case startButtonNotFound
    case cannotStartMirroring
    case applicationNotInstalled
    case applicationCouldNotLaunch(String)

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionMissing:
            return "HT needs Accessibility access to open Mirror for Panasonic TV's menu-bar control. Enable HT in System Settings → Privacy & Security → Accessibility, then relaunch HT."
        case .applicationNotRunning:
            return "Mirror for Panasonic TV stopped before HT could open its menu-bar control."
        case .statusItemNotExposed:
            return "Mirror for Panasonic TV is running, but macOS did not expose its menu-bar control through Accessibility."
        case .statusItemCouldNotOpen(let details):
            return "HT retrieved Mirror for Panasonic TV's menu-bar accessibility item, but macOS rejected the open action. Details: \(details)"
        case .sourceControlNotFound:
            return "HT pressed Mirror for Panasonic TV's menu-bar control, but could not find the Source control in the accessibility tree."
        case .cannotOpenSourceMenu:
            return "HT found the mirroring Source control but couldn't open its menu."
        case .sourceOptionNotFound:
            return "HT - TV Display isn't available in the mirroring Source menu."
        case .cannotSelectSource:
            return "HT found HT - TV Display but couldn't select it."
        case .startButtonNotFound:
            return "HT selected the mirroring source but couldn't find Start Mirroring."
        case .cannotStartMirroring:
            return "HT selected the mirroring source but couldn't start mirroring."
        case .applicationNotInstalled:
            return "Mirror for Panasonic TV isn't installed in Applications."
        case .applicationCouldNotLaunch(let details):
            return "HT couldn't launch Mirror for Panasonic TV: \(details)"
        }
    }
}
