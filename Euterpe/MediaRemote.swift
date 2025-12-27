//
//  MediaRemote.swift
//  Euterpe
//
//  Private MediaRemote framework bridge for system-wide media control
//

import Foundation
import AppKit

// MARK: - Media Key Constants (from IOKit/hidsystem/ev_keymap.h)
let NX_KEYTYPE_PLAY: Int32 = 16
let NX_KEYTYPE_NEXT: Int32 = 17
let NX_KEYTYPE_PREVIOUS: Int32 = 18
let NX_KEYTYPE_FAST: Int32 = 19
let NX_KEYTYPE_REWIND: Int32 = 20

// MARK: - MediaRemote Private Framework

typealias MRMediaRemoteGetNowPlayingInfoCallback = @convention(c) (CFDictionary?) -> Void
typealias MRMediaRemoteGetNowPlayingApplicationIsPlayingCallback = @convention(c) (Bool) -> Void

// Load the private framework
private let mediaRemoteBundle: CFBundle? = {
    let path = "/System/Library/PrivateFrameworks/MediaRemote.framework"
    guard let url = CFURLCreateWithFileSystemPath(kCFAllocatorDefault, path as CFString, .cfurlposixPathStyle, true) else {
        print("MediaRemote: Failed to create URL")
        return nil
    }
    let bundle = CFBundleCreate(kCFAllocatorDefault, url)
    if bundle != nil {
        print("MediaRemote: Framework bundle loaded successfully")
    } else {
        print("MediaRemote: Failed to load framework bundle")
    }
    return bundle
}()

// MARK: - Command Types

// MRCommand values - these may vary by macOS version
// Using the most commonly documented values
enum MRCommand: UInt32 {
    case cycleRepeatMode = 0
    case toggleShuffle = 1
    case play = 2
    case pause = 3
    case togglePlayPause = 4
    case stop = 5
    case nextTrack = 6
    case previousTrack = 7
}

// MARK: - Now Playing Info Keys

struct MRNowPlayingInfoKey {
    static let title = "kMRMediaRemoteNowPlayingInfoTitle"
    static let artist = "kMRMediaRemoteNowPlayingInfoArtist"
    static let album = "kMRMediaRemoteNowPlayingInfoAlbum"
    static let artworkData = "kMRMediaRemoteNowPlayingInfoArtworkData"
    static let artworkMIMEType = "kMRMediaRemoteNowPlayingInfoArtworkMIMEType"
    static let duration = "kMRMediaRemoteNowPlayingInfoDuration"
    static let elapsedTime = "kMRMediaRemoteNowPlayingInfoElapsedTime"
    static let playbackRate = "kMRMediaRemoteNowPlayingInfoPlaybackRate"
    static let timestamp = "kMRMediaRemoteNowPlayingInfoTimestamp"
    static let uniqueIdentifier = "kMRMediaRemoteNowPlayingInfoUniqueIdentifier"
}

// MARK: - MediaRemote Functions

class MediaRemote {
    static let shared = MediaRemote()
    
    private typealias MRMediaRemoteSendCommandType = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias MRMediaRemoteSetElapsedTimeType = @convention(c) (Double) -> Void
    private typealias MRMediaRemoteGetNowPlayingInfoType = @convention(c) (DispatchQueue, @escaping (CFDictionary?) -> Void) -> Void
    private typealias MRMediaRemoteGetNowPlayingApplicationIsPlayingType = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
    private typealias MRMediaRemoteRegisterForNowPlayingNotificationsType = @convention(c) (DispatchQueue) -> Void
    private typealias MRMediaRemoteUnregisterForNowPlayingNotificationsType = @convention(c) () -> Void
    
    private var sendCommandFunc: MRMediaRemoteSendCommandType?
    private var setElapsedTimeFunc: MRMediaRemoteSetElapsedTimeType?
    private var getNowPlayingInfoFunc: MRMediaRemoteGetNowPlayingInfoType?
    private var getIsPlayingFunc: MRMediaRemoteGetNowPlayingApplicationIsPlayingType?
    private var registerNotificationsFunc: MRMediaRemoteRegisterForNowPlayingNotificationsType?
    private var unregisterNotificationsFunc: MRMediaRemoteUnregisterForNowPlayingNotificationsType?
    
    private init() {
        guard let bundle = mediaRemoteBundle else {
            print("MediaRemote: Failed to load framework")
            return
        }
        
        if let sendCommandPtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSendCommand" as CFString) {
            sendCommandFunc = unsafeBitCast(sendCommandPtr, to: MRMediaRemoteSendCommandType.self)
        }
        
        if let setElapsedTimePtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSetElapsedTime" as CFString) {
            setElapsedTimeFunc = unsafeBitCast(setElapsedTimePtr, to: MRMediaRemoteSetElapsedTimeType.self)
        }
        
        if let getNowPlayingPtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteGetNowPlayingInfo" as CFString) {
            getNowPlayingInfoFunc = unsafeBitCast(getNowPlayingPtr, to: MRMediaRemoteGetNowPlayingInfoType.self)
            print("MediaRemote: getNowPlayingInfo function loaded")
        } else {
            print("MediaRemote: FAILED to load getNowPlayingInfo function")
        }
        
        if let getIsPlayingPtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying" as CFString) {
            getIsPlayingFunc = unsafeBitCast(getIsPlayingPtr, to: MRMediaRemoteGetNowPlayingApplicationIsPlayingType.self)
        }
        
        if let registerPtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteRegisterForNowPlayingNotifications" as CFString) {
            registerNotificationsFunc = unsafeBitCast(registerPtr, to: MRMediaRemoteRegisterForNowPlayingNotificationsType.self)
        }
        
        if let unregisterPtr = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteUnregisterForNowPlayingNotifications" as CFString) {
            unregisterNotificationsFunc = unsafeBitCast(unregisterPtr, to: MRMediaRemoteUnregisterForNowPlayingNotificationsType.self)
        }
    }
    
    // MARK: - Public API
    
    func sendCommand(_ command: MRCommand) -> Bool {
        print("MediaRemote: Sending command \(command) (rawValue: \(command.rawValue))")
        let result = sendCommandFunc?(command.rawValue, nil) ?? false
        print("MediaRemote: Command result: \(result)")
        return result
    }
    
    // Use media key simulation for reliable cross-version compatibility
    func togglePlayPause() -> Bool {
        print("MediaRemote: togglePlayPause via key simulation")
        return simulateMediaKey(keyCode: NX_KEYTYPE_PLAY)
    }
    
    func play() -> Bool {
        print("MediaRemote: play via key simulation")
        return simulateMediaKey(keyCode: NX_KEYTYPE_PLAY)
    }
    
    func pause() -> Bool {
        print("MediaRemote: pause via key simulation")
        return simulateMediaKey(keyCode: NX_KEYTYPE_PLAY)
    }
    
    func nextTrack() -> Bool {
        print("MediaRemote: nextTrack via key simulation")
        return simulateMediaKey(keyCode: NX_KEYTYPE_NEXT)
    }
    
    func previousTrack() -> Bool {
        print("MediaRemote: previousTrack via key simulation")
        return simulateMediaKey(keyCode: NX_KEYTYPE_PREVIOUS)
    }
    
    private func simulateMediaKey(keyCode: Int32) -> Bool {
        func doKey(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: (down ? 0xa00 : 0xb00))
            let data1 = Int((keyCode << 16) | (down ? 0xa00 : 0xb00))
            
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        
        doKey(down: true)
        doKey(down: false)
        return true
    }
    
    func setElapsedTime(_ time: Double) {
        setElapsedTimeFunc?(time)
    }
    
    func getNowPlayingInfo(completion: @escaping ([String: Any]?) -> Void) {
        guard let func_ = getNowPlayingInfoFunc else {
            print("MediaRemote: getNowPlayingInfo - function not available")
            completion(nil)
            return
        }
        
        print("MediaRemote: Calling getNowPlayingInfo...")
        func_(DispatchQueue.main) { info in
            print("MediaRemote: getNowPlayingInfo callback received, info: \(info != nil)")
            if let info = info {
                print("MediaRemote: Raw info type: \(type(of: info))")
                if let dict = info as? [String: Any] {
                    print("MediaRemote: Converted to dict with \(dict.count) keys")
                    completion(dict)
                } else if CFDictionaryGetCount(info) > 0 {
                    // Try to convert CFDictionary manually
                    print("MediaRemote: Trying manual CFDictionary conversion")
                    let nsDict = info as NSDictionary
                    completion(nsDict as? [String: Any])
                } else {
                    print("MediaRemote: Empty dictionary")
                    completion(nil)
                }
            } else {
                print("MediaRemote: info is nil")
                completion(nil)
            }
        }
    }
    
    func getIsPlaying(completion: @escaping (Bool) -> Void) {
        guard let func_ = getIsPlayingFunc else {
            completion(false)
            return
        }
        
        func_(DispatchQueue.main, completion)
    }
    
    func registerForNotifications() {
        print("MediaRemote: Registering for notifications...")
        registerNotificationsFunc?(DispatchQueue.main)
        print("MediaRemote: Registered for notifications")
    }
    
    func unregisterForNotifications() {
        unregisterNotificationsFunc?()
    }
}
