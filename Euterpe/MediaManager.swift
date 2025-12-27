//
//  MediaManager.swift
//  Euterpe
//
//  Created by Amber on 25/12/2025.
//

import Foundation
import Combine
import SocketIO
import AppKit

@MainActor
class MediaManager: ObservableObject {
    
    @Published var connectionStatus = "Disconnected"
    @Published var pairingCode: String?
    @Published var isPaired: Bool = UserDefaults.standard.bool(forKey: "isPaired") {
        didSet { UserDefaults.standard.set(isPaired, forKey: "isPaired") }
    }
    @Published var curentMetadata: [String: Any] = [:]
    
    private var manager: SocketManager!
    private var socket: SocketIOClient!
    private var pollingTimer: Timer?
    private var lastTrackID: String = ""
    private var timestampTimer: Timer?
    
    init() {
            Task {
                await initialiseConnection()
            }
        }

        private func initialiseConnection() async {
            // Check if we have a token. If not, register.
            var token = TokenManager.shared.getToken()
            
            if token == nil {
                print("No token found. Registering device...")
                token = await registerNewDevice()
            }

            guard let validToken = token else {
                self.connectionStatus = "Registration Failed"
                return
            }

            // Initialize Socket with the token
            let config: SocketIOClientConfiguration = [
                .log(false),
                .connectParams(["token": validToken])
            ]
            
            manager = SocketManager(socketURL: URL(string: "https://euterpe.transcental.dev")!, config: config)
            socket = manager.defaultSocket
            setupHandlers()
            socket.connect()
            
            // Setup observers and polling for media changes
            setupMetadataObservers()
            startPolling()
            startTimestampPolling()
            
            // Send initial track after a short delay to allow registration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.sendCurrentTrack()
            }
        }

        private func registerNewDevice() async -> String? {
            guard let url = URL(string: "https://euterpe.transcental.dev/auth/register") else { return nil }
            
            var request = URLRequest(url: url)
            request.httpMethod = "POST"

            do {
                let (data, _) = try await URLSession.shared.data(for: request)
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let token = json["token"] as? String {
                    // Save it immediately so we are 'known' to the server
                    TokenManager.shared.saveToken(token)
                    return token
                }
            } catch {
                print("Registration error: \(error)")
            }
            return nil
        }
    
    func setupHandlers() {
        socket.on(clientEvent: .connect) { _, _ in
            Task { @MainActor in self.connectionStatus = "Connected" }
        }
        
        socket.on("display_code") { data, _ in
            if let dict = data[0] as? [String: Any], let code = dict["code"] as? String {
                Task { @MainActor in
                    self.pairingCode = code
                }
            }
        }

        socket.on("pairing_success") { data, _ in
            if let dict = data[0] as? [String: Any], let token = dict["token"] as? String {
                Task { @MainActor in
                    self.pairingCode = nil
                    self.isPaired = true
                    TokenManager.shared.saveToken(token)
                    self.sendCurrentTrack()
                }
            }
        }
        
        socket.on("execute_command") { data, _ in
            print("Received execute_command: \(data)")
            if let dict = data[0] as? [String: Any], let action = dict["action"] as? String {
                print("Executing command: \(action)")
                self.executeMediaCommand(action)
            }
        }
        
        socket.on("seek") { data, _ in
            if let dict = data[0] as? [String: Any], let position = dict["position"] as? Double {
                self.seekTo(position: position)
            }
        }
        
        socket.on("request_sync") { _, _ in
            self.sendCurrentTrack()
        }
    }
    
    func requestPairing() {
        socket.emit("request_pairing_code")
    }
    
    private func sendCurrentTrack() {
        print("sendCurrentTrack called")
        
        // Use MRNowPlayingRequest via AppleScript - works on macOS 15.4+
        sendCurrentTrackViaMRNowPlayingRequest()
    }
    
    private func sendCurrentTrackViaMRNowPlayingRequest() {
        // Run via osascript subprocess - this works because osascript has com.apple.osascript bundle ID
        // which is allowed to access MediaRemote on macOS 15.4+
        let scriptSource = """
        use framework "AppKit"
        
        set MediaRemote to current application's NSBundle's bundleWithPath:"/System/Library/PrivateFrameworks/MediaRemote.framework/"
        MediaRemote's load()
        
        set MRNowPlayingRequest to current application's NSClassFromString("MRNowPlayingRequest")
        
        set nowPlayingItem to MRNowPlayingRequest's localNowPlayingItem()
        if nowPlayingItem is missing value then
            return ""
        end if
        
        set infoDict to nowPlayingItem's nowPlayingInfo()
        if infoDict is missing value then
            return ""
        end if
        
        set theTitle to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoTitle")
        set theArtist to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoArtist")
        set theAlbum to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoAlbum")
        
        if theTitle is missing value then
            return ""
        end if
        
        set titleStr to (theTitle as text)
        set artistStr to ""
        set albumStr to ""
        
        if theArtist is not missing value then
            set artistStr to (theArtist as text)
        end if
        
        if theAlbum is not missing value then
            set albumStr to (theAlbum as text)
        end if
        
        return titleStr & "|" & artistStr & "|" & albumStr
        """
        
        let result = runOsascript(scriptSource)
        
        if !result.isEmpty {
            let parts = result.components(separatedBy: "|")
            if parts.count >= 1 && !parts[0].isEmpty {
                let title = parts[0]
                let artist = parts.count > 1 && !parts[1].isEmpty ? parts[1] : "Unknown"
                let album = parts.count > 2 ? parts[2] : ""
                
                print("MRNowPlayingRequest: title=\(title), artist=\(artist), album=\(album)")
                lastTrackID = ""
                // Use iTunes API for artwork - much faster than base64
                updateAndroid(title: title, artist: artist, album: album, artworkDataURL: nil)
                return
            }
        }
        
        // Fallback to app-specific AppleScript if MRNowPlayingRequest returns empty
        print("MRNowPlayingRequest returned empty, falling back to app-specific AppleScript")
        sendCurrentTrackViaAppleScript()
    }
    
    private func runOsascript(_ script: String, timeout: TimeInterval = 5.0) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        
        do {
            try process.run()
            
            // Wait with timeout
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            
            if process.isRunning {
                print("osascript: killing due to timeout")
                process.terminate()
                return ""
            }
            
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return output
        } catch {
            print("osascript error: \(error)")
            return ""
        }
    }
    
    private func sendCurrentTrackViaAppleScript() {
        let scriptSource = """
        if application "Music" is running then
            tell application "Music"
                if player state is not stopped then
                    return (name of current track) & "|" & (artist of current track) & "|" & (album of current track)
                end if
            end tell
        else if application "Spotify" is running then
            tell application "Spotify"
                if player state is not stopped then
                    return (name of current track) & "|" & (artist of current track) & "|" & (album of current track)
                end if
            end tell
        end if
        return ""
        """
        
        if let script = NSAppleScript(source: scriptSource) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error).stringValue ?? ""
            
            if !result.isEmpty {
                let parts = result.components(separatedBy: "|")
                if parts.count == 3 {
                    print("AppleScript: title=\(parts[0]), artist=\(parts[1]), album=\(parts[2])")
                    lastTrackID = ""
                    updateAndroid(title: parts[0], artist: parts[1], album: parts[2], artworkDataURL: nil)
                }
            }
        }
    }
    
    func setupMetadataObservers() {
        // Use DistributedNotificationCenter for app-specific notifications
        // These work reliably for Music and Spotify track changes
        let centre = DistributedNotificationCenter.default()
        
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { [weak self] in
                guard let self = self else { return }
                await MainActor.run {
                    self.sendCurrentTrack()
                }
            }
        }
        
        centre.addObserver(forName: NSNotification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main, using: handler)
        centre.addObserver(forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main, using: handler)
    }
    
    private func startTimestampPolling() {
        timestampTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.fetchCurrentTimestamps()
            }
        }
    }
    
    private func fetchCurrentTimestamps() async {
        // Use MRNowPlayingRequest via AppleScript - works on macOS 15.4+
        fetchTimestampsViaMRNowPlayingRequest()
    }
    
    private func fetchTimestampsViaMRNowPlayingRequest() {
        let scriptSource = """
        use framework "AppKit"
        
        set MediaRemote to current application's NSBundle's bundleWithPath:"/System/Library/PrivateFrameworks/MediaRemote.framework/"
        MediaRemote's load()
        
        set MRNowPlayingRequest to current application's NSClassFromString("MRNowPlayingRequest")
        
        set nowPlayingItem to MRNowPlayingRequest's localNowPlayingItem()
        if nowPlayingItem is missing value then
            return ""
        end if
        
        set infoDict to nowPlayingItem's nowPlayingInfo()
        if infoDict is missing value then
            return ""
        end if
        
        set theDuration to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoDuration")
        set thePlaybackRate to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoPlaybackRate")
        
        if theDuration is missing value then
            return ""
        end if
        
        -- Use calculatedPlaybackPosition for accurate elapsed time
        set theMetadata to nowPlayingItem's metadata()
        set thePosition to 0
        if theMetadata is not missing value then
            set calcPosition to theMetadata's calculatedPlaybackPosition()
            if calcPosition is not missing value then
                set thePosition to calcPosition as real
            end if
        end if
        
        set durationVal to theDuration as real
        set rateVal to 0
        if thePlaybackRate is not missing value then
            set rateVal to thePlaybackRate as real
        end if
        
        return (thePosition as text) & "|" & (durationVal as text) & "|" & (rateVal as text)
        """
        
        let result = runOsascript(scriptSource)
        
        if !result.isEmpty {
            let parts = result.components(separatedBy: "|")
            if parts.count == 3 {
                let position = Double(parts[0]) ?? 0
                let duration = Double(parts[1]) ?? 0
                let playbackRate = Double(parts[2]) ?? 0
                let isPlaying = playbackRate > 0
                
                let payload: [String: Any] = [
                    "position": position,
                    "duration": duration,
                    "is_playing": isPlaying,
                    "timestamp": Date().timeIntervalSince1970
                ]
                self.socket.emit("timestamp_update", payload)
                return
            }
        }
        
        // Fallback
        fetchTimestampsViaAppleScript()
    }
    
    private func fetchTimestampsViaAppleScript() {
        let musicScript = """
        tell application "Music"
            set pos to player position
            set dur to duration of current track
            if player state is playing then
                set playState to "true"
            else
                set playState to "false"
            end if
            (pos as string) & "|" & (dur as string) & "|" & playState
        end tell
        """
        
        let spotifyScript = """
        tell application "Spotify"
            set pos to player position
            set dur to (duration of current track) / 1000
            if player state is playing then
                set playState to "true"
            else
                set playState to "false"
            end if
            (pos as string) & "|" & (dur as string) & "|" & playState
        end tell
        """
        
        let checkScript = """
        tell application "System Events"
            if exists process "Music" then
                "Music"
            else if exists process "Spotify" then
                "Spotify"
            else
                ""
            end if
        end tell
        """
        
        guard let checkScriptObj = NSAppleScript(source: checkScript) else { return }
        let runningApp = checkScriptObj.executeAndReturnError(nil).stringValue ?? ""
        
        let scriptSource: String
        switch runningApp {
        case "Music": scriptSource = musicScript
        case "Spotify": scriptSource = spotifyScript
        default: return
        }
        
        if let script = NSAppleScript(source: scriptSource) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error).stringValue ?? ""
            
            if error == nil && !result.isEmpty {
                let parts = result.components(separatedBy: "|")
                if parts.count == 3 {
                    let position = Double(parts[0]) ?? 0
                    let duration = Double(parts[1]) ?? 0
                    let isPlaying = parts[2].lowercased() == "true"
                    
                    let payload: [String: Any] = [
                        "position": position,
                        "duration": duration,
                        "is_playing": isPlaying,
                        "timestamp": Date().timeIntervalSince1970
                    ]
                    self.socket.emit("timestamp_update", payload)
                }
            }
        }
    }
                

    
    private func startPolling() {
        pollingTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { _ in
            Task { @MainActor in
                self.pollGenericMedia()
            }
        }
    }

    private func pollGenericMedia() {
        // First try MRNowPlayingRequest which should catch all system media including browser
        let mrScript = """
        use framework "AppKit"
        
        set MediaRemote to current application's NSBundle's bundleWithPath:"/System/Library/PrivateFrameworks/MediaRemote.framework/"
        MediaRemote's load()
        
        set MRNowPlayingRequest to current application's NSClassFromString("MRNowPlayingRequest")
        
        set nowPlayingItem to MRNowPlayingRequest's localNowPlayingItem()
        if nowPlayingItem is missing value then
            return ""
        end if
        
        set infoDict to nowPlayingItem's nowPlayingInfo()
        if infoDict is missing value then
            return ""
        end if
        
        set theTitle to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoTitle")
        if theTitle is missing value then
            return ""
        end if
        
        set theArtist to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoArtist")
        set theAlbum to (infoDict's valueForKey:"kMRMediaRemoteNowPlayingInfoAlbum")
        
        set titleStr to (theTitle as text)
        set artistStr to ""
        set albumStr to ""
        
        if theArtist is not missing value then
            set artistStr to (theArtist as text)
        end if
        
        if theAlbum is not missing value then
            set albumStr to (theAlbum as text)
        end if
        
        return titleStr & "|" & artistStr & "|" & albumStr
        """
        
        let mrResult = runOsascript(mrScript)
        if !mrResult.isEmpty {
            let parts = mrResult.components(separatedBy: "|")
            if parts.count >= 1 && !parts[0].isEmpty {
                let title = parts[0]
                let artist = parts.count > 1 && !parts[1].isEmpty ? parts[1] : "Unknown"
                let album = parts.count > 2 ? parts[2] : ""
                
                self.updateAndroid(title: title, artist: artist, album: album, artworkDataURL: nil)
                return
            }
        }
        
        // Fallback to browser tab title scraping
        let browserScript = """
        if application "Safari" is running then
            tell application "Safari" to if (count of windows) > 0 then return name of current tab of window 1
        else if application "Google Chrome" is running then
            tell application "Google Chrome" to if (count of windows) > 0 then return title of active tab of window 1
        else if application "Arc" is running then
            tell application "Arc" to if (count of windows) > 0 then return title of active tab of window 1
        end if
        return ""
        """
        
        if let script = NSAppleScript(source: browserScript) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error).stringValue ?? ""
            
            if !result.isEmpty {
                let cleanTitle = result
                    .replacingOccurrences(of: " - YouTube Music", with: "")
                    .replacingOccurrences(of: " - YouTube", with: "")
                    .replacingOccurrences(of: " - Netflix", with: "")
                
                self.updateAndroid(title: cleanTitle, artist: "Browser", album: "Streaming")
            }
        }
    }
    
    private func updateAndroid(title: String, artist: String, album: String, artworkDataURL: String? = nil) {
        let trackID = "\(title)-\(artist)-\(album)"
        guard trackID != lastTrackID else {
            print("updateAndroid: skipping duplicate trackID")
            return
        }
        lastTrackID = trackID
        print("updateAndroid: \(title) - \(artist)")
        
        Task { @MainActor in
            // Try to get artwork from various sources
            var artworkURL: String? = artworkDataURL
            
            if artworkURL == nil {
                print("updateAndroid: fetching native artwork...")
                artworkURL = await fetchNativeArtwork()
                print("updateAndroid: native artwork result: \(artworkURL != nil ? "got URL" : "nil")")
            }
            
            if artworkURL == nil {
                print("updateAndroid: fetching from iTunes API...")
                artworkURL = await fetchAlbumArtURL(title: title, artist: artist, album: album)
                print("updateAndroid: iTunes result: \(artworkURL != nil ? "got URL" : "nil")")
            }
            
            // Default placeholder if no artwork found
            if artworkURL == nil {
                artworkURL = "https://placehold.co/400x400/1a1a2e/eee?text=♫"
            }
            
            let payload: [String: Any] = [
                "title": title,
                "artist": artist,
                "album": album,
                "artwork_url": artworkURL as Any,
                "timestamp": Date().timeIntervalSince1970
            ]
            print("updateAndroid: emitting metadata_update")
            self.socket.emit("metadata_update", payload)
        }
    }
    
    private func fetchNativeArtwork() async -> String? {
        // Get artwork URL from MediaRemote metadata
        let script = """
        use framework "AppKit"
        use framework "Foundation"
        
        set MediaRemote to current application's NSBundle's bundleWithPath:"/System/Library/PrivateFrameworks/MediaRemote.framework/"
        MediaRemote's load()
        
        set MRNowPlayingRequest to current application's NSClassFromString("MRNowPlayingRequest")
        
        set nowPlayingItem to MRNowPlayingRequest's localNowPlayingItem()
        if nowPlayingItem is missing value then
            return ""
        end if
        
        set metadata to nowPlayingItem's metadata()
        if metadata is missing value then
            return ""
        end if
        
        set artworkId to metadata's artworkIdentifier()
        if artworkId is missing value then
            return ""
        end if
        
        return artworkId as text
        """
        
        let result = runOsascript(script)
        
        if !result.isEmpty && (result.hasPrefix("http://") || result.hasPrefix("https://")) {
            print("fetchNativeArtwork: got URL \(result)")
            return result
        }
        
        return nil
    }
    
    private func fetchAlbumArtURL(title: String, artist: String, album: String) async -> String? {
        let query = "\(title) \(artist) \(album)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let url = URL(string: "https://itunes.apple.com/search?term=\(query)&entity=song&limit=1") else { return nil }
        
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let results = json["results"] as? [[String: Any]],
               let firstResult = results.first,
               let artworkUrl = firstResult["artworkUrl100"] as? String {
                return artworkUrl.replacingOccurrences(of: "100x100", with: "600x600")
            }
        } catch { return "" }
        return ""
    }
    
    private func seekTo(position: Double) {
        MediaRemote.shared.setElapsedTime(position)
    }
    
    private func executeMediaCommand(_ command: String) {
        var success = false
        
        switch command {
        case "pause":
            success = MediaRemote.shared.pause()
        case "play":
            success = MediaRemote.shared.play()
        case "toggle":
            success = MediaRemote.shared.togglePlayPause()
        case "next":
            success = MediaRemote.shared.nextTrack()
        case "previous":
            success = MediaRemote.shared.previousTrack()
        case "volume_up":
            // Volume control still uses AppleScript (system-wide)
            let script = NSAppleScript(source: "set volume output volume ((output volume of (get volume settings)) + 6.25)")
            script?.executeAndReturnError(nil)
            success = true
        case "volume_down":
            let script = NSAppleScript(source: "set volume output volume ((output volume of (get volume settings)) - 6.25)")
            script?.executeAndReturnError(nil)
            success = true
        default:
            print("Unknown command: \(command)")
            return
        }
        
        print("MediaRemote command \(command): \(success ? "success" : "failed")")
    }
    
    func unpair() {
        TokenManager.shared.deleteToken()
        self.pairingCode = nil
        self.isPaired = false
        
        socket.disconnect()
        
        Task {
            await initialiseConnection()
        }
    }
}
