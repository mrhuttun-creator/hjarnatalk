import AppKit
import Foundation

struct SafariYouTubeMoment: Sendable {
    let timestampedURL: URL
    let timestampSeconds: Int
}

struct SafariYouTubePlaybackState: Sendable {
    let videoID: String
    let pageURL: URL
    let currentTime: Double
    /// Total video duration in seconds when the page reports a finite,
    /// positive value (used for the live `current / duration` readout).
    let duration: Double?
    let isPaused: Bool
}

enum SafariYouTubeTimestampError: LocalizedError {
    case safariNotRunning
    case noSafariWindow
    case notYouTube
    case noVideoPlayer
    case videoNotPaused
    case safariAutomation(String)
    case invalidVideoURL

    var errorDescription: String? {
        switch self {
        case .safariNotRunning:
            return "Safari isn’t running. Open and pause the YouTube video first."
        case .noSafariWindow:
            return "Safari has no open window. Open and pause the YouTube video first."
        case .notYouTube:
            return "Safari’s current tab isn’t a YouTube video. Leave the paused video selected in Safari, then try again."
        case .noVideoPlayer:
            return "There’s no video player in Safari’s current tab."
        case .videoNotPaused:
            return "Pause the YouTube video before saving its spot."
        case .safariAutomation(let detail):
            return "HT couldn’t read the paused video from Safari. In Safari, enable Develop → Allow JavaScript from Apple Events, then allow HT to control Safari if macOS asks.\n\n\(detail)"
        case .invalidVideoURL:
            return "HT couldn’t make a timestamp link for Safari’s current YouTube video."
        }
    }
}

struct SafariYouTubeTimestampService {
    private struct PageVideoState: Decodable {
        let error: String?
        let paused: Bool?
        let currentTime: Double?
        let duration: Double?
        let videoID: String?
    }

    /// YouTube can expose several <video> elements (ambient/background, ad,
    /// preloaded Shorts). Prefer the actively playing visible video, then the
    /// largest visible video, then the classic main player, then any playable.
    private static let mainVideoSelectorJS =
        "(() => { const videos = Array.from(document.querySelectorAll('video')); if (videos.length === 0) return null; const visible = (v) => { const r = v.getBoundingClientRect(); const style = window.getComputedStyle(v); return r.width >= 64 && r.height >= 64 && style.visibility !== 'hidden' && style.display !== 'none'; }; const area = (v) => { const r = v.getBoundingClientRect(); return Math.max(0, r.width) * Math.max(0, r.height); }; const playing = videos.filter(v => !v.paused && !v.ended && v.readyState > 1 && visible(v)); if (playing.length > 0) return playing.sort((a, b) => area(b) - area(a))[0]; const visibleVideos = videos.filter(v => visible(v) && Number.isFinite(v.duration) && v.duration > 0); if (visibleVideos.length > 0) return visibleVideos.sort((a, b) => area(b) - area(a))[0]; const main = document.querySelector('video.html5-main-video'); if (main) return main; const playable = videos.find(v => Number.isFinite(v.duration) && v.duration > 0 && v.seekable && v.seekable.length > 0); return playable || videos[0] || null; })()"

    /// Captures the exact paused YouTube position (integer seconds, no offset).
    func capturePausedVideo() async throws -> SafariYouTubeMoment {
        let state = try await readCurrentPlaybackState(requirePaused: true)
        let timestampSeconds = max(0, Int(state.currentTime.rounded(.down)))
        guard let timestampedURL = Self.timestampURL(videoID: state.videoID, seconds: timestampSeconds) else {
            throw SafariYouTubeTimestampError.invalidVideoURL
        }
        return SafariYouTubeMoment(
            timestampedURL: timestampedURL,
            timestampSeconds: timestampSeconds
        )
    }

    /// Reads the current Safari YouTube video state. Capture mode does not require pause.
    func readCurrentPlaybackState(requirePaused: Bool) async throws -> SafariYouTubePlaybackState {
        let response = try await Task.detached(priority: .userInitiated) {
            try Self.runSafariVideoJS(Self.readVideoStateJS())
        }.value
        return try Self.parsePlaybackState(response: response, requirePaused: requirePaused)
    }

    /// Nudges the active YouTube video's playback position by `delta` seconds
    /// and returns the updated position/duration. Uses the same active-video
    /// resolver as the clock and Space play/pause so buttons and shortcuts
    /// always control the video the HT Main readout is showing.
    func nudgeYouTubeTime(by delta: Double) async throws -> (currentTime: Double, duration: Double?) {
        let js = """
        (() => { const v = \(Self.mainVideoSelectorJS); if (!v) return JSON.stringify({error:'noVideo'}); v.currentTime = Math.max(0, Math.min(v.duration || Infinity, v.currentTime + (\(delta)))); return JSON.stringify({currentTime:v.currentTime,duration:v.duration}); })()
        """
        let response = try await Task.detached(priority: .userInitiated) {
            try Self.runSafariVideoJS(js)
        }.value
        let player = try Self.parseVideoJSONResponse(response)
        guard let currentTime = player.currentTime, currentTime.isFinite else {
            throw SafariYouTubeTimestampError.noVideoPlayer
        }
        let duration = player.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return (currentTime, duration)
    }

    /// Normalizes to the standard watch URL so timestamps work for Shorts too
    /// (Shorts URLs can ignore/strip `t` and reopen at 0:00).
    nonisolated static func timestampURL(videoID: String, seconds: Int) -> URL? {
        guard isValidVideoID(videoID) else { return nil }
        let clamped = max(0, seconds)
        guard var components = URLComponents(string: "https://www.youtube.com/watch") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "v", value: videoID),
            URLQueryItem(name: "t", value: "\(clamped)s")
        ]
        return components.url
    }

    nonisolated private static func isValidVideoID(_ value: String) -> Bool {
        value.count == 11
            && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    nonisolated private static func isGoogleHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "google.com" || host.hasSuffix(".google.com")
    }

    nonisolated private static func readVideoStateJS() -> String {
        "(() => { const video = " + mainVideoSelectorJS + "; if (!video) return JSON.stringify({error:'noVideo'}); const findID = (s) => { if (!s) return null; try { const u = new URL(String(s), location.href); const ok = (x) => x && /^[A-Za-z0-9_-]{11}$/.test(x); const v = u.searchParams.get('v'); if (ok(v)) return v; const parts = decodeURIComponent(u.pathname).split('/').filter(Boolean); const i = parts.findIndex(p => ['embed','shorts','live','v','vi'].includes(p)); if (i >= 0 && ok(parts[i + 1])) return parts[i + 1]; } catch (e) {} return null; }; const sources = [video.currentSrc, video.src, location.href].concat(Array.from(document.querySelectorAll('iframe')).map(f => f.src)); const videoID = sources.map(findID).find(Boolean) || null; return JSON.stringify({paused:video.paused,currentTime:video.currentTime,duration:video.duration,videoID:videoID}); })()"
    }

    nonisolated private static func escapeAppleScriptString(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Parses the `OK\n<pageURL>\n<json>` envelope returned by
    /// `runSafariVideoJS`, mapping Safari errors to the same typed errors for
    /// clock polls, nudges, and captures.
    nonisolated private static func parseVideoJSONResponse(_ response: String) throws -> PageVideoState {
        let fields = response.components(separatedBy: .newlines)
        if fields.count < 3 || fields[0] != "OK" {
            if fields.first == "NO_WINDOW" { throw SafariYouTubeTimestampError.noSafariWindow }
            if fields.first == "NO_TAB" { throw SafariYouTubeTimestampError.notYouTube }
            throw SafariYouTubeTimestampError.safariAutomation(response)
        }
        let json = fields.dropFirst(2).joined(separator: "\n")
        guard let data = json.data(using: .utf8),
              let player = try? JSONDecoder().decode(PageVideoState.self, from: data),
              player.error == nil else {
            throw SafariYouTubeTimestampError.noVideoPlayer
        }
        return player
    }

    nonisolated private static func parsePlaybackState(response: String, requirePaused: Bool) throws -> SafariYouTubePlaybackState {
        let fields = response.components(separatedBy: .newlines)
        guard fields.count >= 3, fields[0] == "OK" else {
            if fields.first == "NO_WINDOW" {
                throw SafariYouTubeTimestampError.noSafariWindow
            }
            if fields.first == "NO_TAB" {
                throw SafariYouTubeTimestampError.notYouTube
            }
            throw SafariYouTubeTimestampError.safariAutomation(response)
        }

        guard let pageURL = URL(string: fields[1]) else {
            throw SafariYouTubeTimestampError.notYouTube
        }
        let player = try Self.parseVideoJSONResponse(response)
        guard let videoID = extractVideoID(from: pageURL)
            ?? player.videoID.flatMap({ Self.isValidVideoID($0) ? $0 : nil })
            ?? (Self.isGoogleHost(pageURL) ? "google-embed" : nil) else {
            throw SafariYouTubeTimestampError.notYouTube
        }

        if requirePaused {
            guard player.paused == true else {
                throw SafariYouTubeTimestampError.videoNotPaused
            }
        }
        guard let currentTime = player.currentTime, currentTime.isFinite else {
            throw SafariYouTubeTimestampError.noVideoPlayer
        }
        let duration = player.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }

        return SafariYouTubePlaybackState(
            videoID: videoID,
            pageURL: pageURL,
            currentTime: currentTime,
            duration: duration,
            isPaused: player.paused ?? false
        )
    }

    /// Finds the active YouTube tab across Safari windows/tabs and runs `js` in
    /// it. The active tab of the frontmost window always wins when it has a
    /// playable YouTube video (including embedded players on google.com). Only
    /// when that tab has no video do we scan the other tabs/windows, preferring
    /// a playing tab over a paused one. Safari auto-PiP can put a
    /// picture-in-picture window in front, which has no usable tab/URL.
    nonisolated private static func runSafariVideoJS(_ js: String) throws -> String {
        let escapedJS = escapeAppleScriptString(js)
        let escapedProbeJS = escapeAppleScriptString(readVideoStateJS())
        let urlFilter = """
        (pageURL contains "youtube.com" or pageURL contains "youtu.be" or pageURL contains "google.com")
        """
        let source = """
        tell application "Safari"
            if (count of windows) is 0 then return "NO_WINDOW"
            set jsSource to "\(escapedJS)"
            set probeSource to "\(escapedProbeJS)"

            try
                set frontTab to current tab of front window
                set pageURL to URL of frontTab
                if \(urlFilter) then
                    set frontState to do JavaScript jsSource in frontTab
                    if frontState does not contain "noVideo" then
                        return "OK" & linefeed & pageURL & linefeed & frontState
                    end if
                end if
            end try

            set candidateTabs to {}
            try
                set end of candidateTabs to current tab of front window
            end try
            repeat with w in (every window)
                try
                    set end of candidateTabs to current tab of w
                end try
                try
                    repeat with t in (every tab of w)
                        set end of candidateTabs to t
                    end repeat
                end try
            end repeat

            set firstNoVideoState to ""
            set pausedTab to missing value
            set pausedURL to ""

            repeat with t in candidateTabs
                try
                    set pageURL to URL of t
                    if \(urlFilter) then
                        set probeState to do JavaScript probeSource in t
                        if probeState contains "noVideo" then
                            if firstNoVideoState is "" then
                                set firstNoVideoState to "OK" & linefeed & pageURL & linefeed & probeState
                            end if
                        else if probeState contains "\\\"paused\\\":false" then
                            set playerState to do JavaScript jsSource in t
                            return "OK" & linefeed & pageURL & linefeed & playerState
                        else if pausedTab is missing value then
                            set pausedTab to t
                            set pausedURL to pageURL
                        end if
                    end if
                end try
            end repeat

            if pausedTab is not missing value then
                set playerState to do JavaScript jsSource in pausedTab
                return "OK" & linefeed & pausedURL & linefeed & playerState
            end if
            if firstNoVideoState is not "" then return firstNoVideoState
            return "NO_TAB"
        end tell
        """
        return try runAppleScript(source)
    }

    /// Runs JS on Safari's front-window current tab and returns the JS result.
    /// Unlike `runSafariVideoJS`, this targets the front tab directly (used for
    /// user-initiated Shorts play/pause where front-window context matters).
    nonisolated private static func runSafariCurrentTabJS(_ js: String) throws -> String {
        let escapedJS = escapeAppleScriptString(js)
        let source = """
        tell application "Safari"
            if (count of windows) is 0 then return "NO_WINDOW"
            set jsSource to "\(escapedJS)"
            set t to current tab of front window
            set pageURL to URL of t
            if pageURL does not contain "youtube.com" and pageURL does not contain "youtu.be" and pageURL does not contain "google.com" then return "NO_TAB"
            return do JavaScript jsSource in t
        end tell
        """
        let output = try runAppleScript(source)
        if output == "NO_WINDOW" { throw SafariYouTubeTimestampError.noSafariWindow }
        if output == "NO_TAB" { throw SafariYouTubeTimestampError.notYouTube }
        return output
    }

    nonisolated private static func runAppleScript(_ source: String) throws -> String {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty else {
            throw SafariYouTubeTimestampError.safariNotRunning
        }
        guard let script = NSAppleScript(source: source) else {
            throw SafariYouTubeTimestampError.safariAutomation("Couldn’t create the Safari request.")
        }

        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let detail = errorInfo[NSAppleScript.errorMessage] as? String
                ?? "Safari didn’t return the current video information."
            throw SafariYouTubeTimestampError.safariAutomation(detail)
        }
        guard let output = result.stringValue else {
            throw SafariYouTubeTimestampError.safariAutomation("Safari returned an empty response.")
        }
        return output
    }

    /// Toggles play/pause on the active YouTube video in Safari.
    /// - Parameter shortsOnly: when true, only acts on /shorts/ pages and skips
    ///   when an editable/search field is focused (used for global Safari key capture).
    func togglePlayPause(shortsOnly: Bool) async throws -> Bool {
        let js = """
        (() => {
          const isShorts = location.pathname.startsWith('/shorts/');
          if (\(shortsOnly ? "true" : "false")) {
            if (!isShorts) return JSON.stringify({skipped:'notShorts'});
            const ae = document.activeElement;
            const tag = ((ae && ae.tagName) || '').toUpperCase();
            const editable = !!ae && (ae.isContentEditable || ['INPUT','TEXTAREA','SELECT'].includes(tag) || (ae.getAttribute && ae.getAttribute('role') === 'textbox'));
            // Only handle the "no click/focus on video" case; avoid double-toggling
            // when YouTube already has meaningful focus/handling.
            const unfocused = !ae || ae === document.body || ae === document.documentElement;
            if (editable || !unfocused) return JSON.stringify({skipped:'focused'});
          }
          const v = \(Self.mainVideoSelectorJS);
          if (!v) return JSON.stringify({error:'noVideo'});
          if (v.paused) { const p = v.play(); return JSON.stringify({paused:false}); }
          v.pause();
          return JSON.stringify({paused:true});
        })()
        """
        let json: String
        if shortsOnly {
            // Safari is frontmost: target the front tab directly.
            json = try await Task.detached(priority: .userInitiated) {
                try Self.runSafariCurrentTabJS(js)
            }.value
        } else {
            let response = try await Task.detached(priority: .userInitiated) {
                try Self.runSafariVideoJS(js)
            }.value
            let fields = response.components(separatedBy: .newlines)
            guard fields.count >= 3, fields[0] == "OK" else {
                if fields.first == "NO_WINDOW" { throw SafariYouTubeTimestampError.noSafariWindow }
                if fields.first == "NO_TAB" { throw SafariYouTubeTimestampError.notYouTube }
                throw SafariYouTubeTimestampError.safariAutomation(response)
            }
            json = fields.dropFirst(2).joined(separator: "\n")
        }
        if json.contains("\"skipped\"") { return false }
        if json.contains("\"error\":\"noVideo\"") { throw SafariYouTubeTimestampError.noVideoPlayer }
        return true
    }

    nonisolated static func extractVideoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") else {
            return nil
        }

        if host == "youtu.be" {
            let id = url.pathComponents.dropFirst().first
            return (id?.isEmpty == false) ? id : nil
        }

        if let videoID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "v" })?.value,
           !videoID.isEmpty {
            return videoID
        }

        let pathComponents = Array(url.pathComponents.dropFirst())
        guard let kind = pathComponents.first,
              ["shorts", "embed", "live", "v"].contains(kind),
              pathComponents.count >= 2 else {
            return nil
        }
        let videoID = pathComponents[1]
        return videoID.isEmpty ? nil : videoID
    }
}
