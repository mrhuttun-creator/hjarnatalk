import Foundation
import AudioToolbox

// MARK: - Constants

extension AudioObjectID {
    /// Convenience for `kAudioObjectSystemObject`.
    static let system = AudioObjectID(kAudioObjectSystemObject)
    /// Convenience for `kAudioObjectUnknown`.
    static let unknown = kAudioObjectUnknown

    var isUnknown: Bool { self == .unknown }
    var isValid: Bool { !isUnknown }
}
// MARK: - Concrete Property Helpers

extension AudioObjectID {
    static func readDefaultSystemOutputDevice() throws -> AudioDeviceID {
        try AudioDeviceID.system.readDefaultSystemOutputDevice()
    }

    /// Uses the built-in System Settings UI to select an output by its displayed name.
    /// The AppleScript is embedded here; HT doesn't depend on a separate script or utility.
    static func selectDefaultOutputDeviceInSystemSettings(named requestedName: String) async throws -> Bool {
        let escapedName = requestedName
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let source = """
        set deviceChoice to "\(escapedName)"

        tell application "System Settings"
            activate
            reveal anchor "output" of pane id "com.apple.Sound-Settings.extension"
            delay 0.4
            reveal anchor "output" of pane id "com.apple.Sound-Settings.extension"
        end tell

        tell application "System Events"
            tell application process "System Settings"
                set frontmost to true
                repeat 40 times
                    try
                        if exists window 1 then exit repeat
                    end try
                    delay 0.25
                end repeat

                set switchResult to "not-found"
                repeat 70 times
                    set deviceList to {}
                    try
                        set deviceList to every row of outline 1 of scroll area 1 of group 2 of scroll area 1 of group 1 of group 3 of splitter group 1 of group 1 of window 1
                    end try
                    if (count of deviceList) is 0 then
                        try
                            set deviceList to every row of outline 1 of scroll area 1 of group 2 of scroll area 1 of group 1 of group 2 of splitter group 1 of group 1 of window 1
                        end try
                    end if

                    repeat with i from 1 to count of deviceList
                        try
                            set rowName to (value of static text of (group 1 of UI element 1) of item i of deviceList) as text
                            if rowName is deviceChoice then
                                -- System Settings routes the output when its output row is selected.
                                set selected of item i of deviceList to true
                                delay 0.8
                                if selected of item i of deviceList then set switchResult to "selected"
                                exit repeat
                            end if
                        end try
                    end repeat
                    if switchResult is "selected" then exit repeat
                    delay 0.5
                end repeat
            end tell
        end tell

        -- Leave Sound visible. System Settings does not implement AppleScript's
        -- `hide` command; issuing it here would discard the route result with an error.
        switchResult
        """

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(throwing: NSError(
                        domain: "HTAudioRouteAppleScript",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "HT couldn't compile its built-in audio routing script."]
                    ))
                    return
                }

                var scriptError: NSDictionary?
                let result = script.executeAndReturnError(&scriptError)
                if let scriptError {
                    let message = scriptError[NSAppleScript.errorMessage] as? String ?? "System Settings automation failed."
                    continuation.resume(throwing: NSError(
                        domain: "HTAudioRouteAppleScript",
                        code: (scriptError[NSAppleScript.errorNumber] as? Int) ?? 2,
                        userInfo: [NSLocalizedDescriptionKey: message]
                    ))
                    return
                }
                continuation.resume(returning: result.stringValue == "selected")
            }
        }
    }

    static func readProcessList() throws -> [AudioObjectID] {
        try AudioObjectID.system.readProcessList()
    }

    func readProcessList() throws -> [AudioObjectID] {
        try requireSystemObject()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &dataSize)
        guard err == noErr else { throw "Error reading data size for \(address): \(err)" }

        var value = [AudioObjectID](repeating: .unknown, count: Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        err = AudioObjectGetPropertyData(self, &address, 0, nil, &dataSize, &value)
        guard err == noErr else { throw "Error reading array for \(address): \(err)" }
        return value
    }

    func readProcessBundleID() -> String? {
        if let result = try? readString(kAudioProcessPropertyBundleID) {
            result.isEmpty ? nil : result
        } else {
            nil
        }
    }

    func readProcessIsRunning() -> Bool {
        (try? readBool(kAudioProcessPropertyIsRunning)) ?? false
    }

    func readDefaultSystemOutputDevice() throws -> AudioDeviceID {
        try requireSystemObject()
        return try read(kAudioHardwarePropertyDefaultSystemOutputDevice, defaultValue: AudioDeviceID.unknown)
    }

    func readDeviceUID() throws -> String { try readString(kAudioDevicePropertyDeviceUID) }

    func readAudioTapStreamBasicDescription() throws -> AudioStreamBasicDescription {
        try read(kAudioTapPropertyFormat, defaultValue: AudioStreamBasicDescription())
    }

    private func requireSystemObject() throws {
        if self != .system { throw "Only supported for the system object." }
    }
}
// MARK: - Generic Property Access

extension AudioObjectID {
    func read<T>(_ selector: AudioObjectPropertySelector,
                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                 defaultValue: T) throws -> T
    {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var dataSize: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &dataSize)
        guard err == noErr else { throw "Error reading data size for \(address): \(err)" }

        var value: T = defaultValue
        err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(self, &address, 0, nil, &dataSize, ptr)
        }
        guard err == noErr else { throw "Error reading data for \(address): \(err)" }
        return value
    }

    func readString(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) throws -> String {
        try read(selector, scope: scope, element: element, defaultValue: "" as CFString) as String
    }

    func readBool(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) throws -> Bool {
        let value: Int = try read(selector, scope: scope, element: element, defaultValue: 0)
        return value == 1
    }
}
