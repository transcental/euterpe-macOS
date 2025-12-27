//
//  EuterpeApp.swift
//  Euterpe
//
//  Created by Amber on 23/12/2025.
//

import SwiftUI

@main
struct EuterpeApp: App {
    @StateObject private var mediaManager = MediaManager()
    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environmentObject(mediaManager)
                .frame(width: 300, height: 180)
        } label: {
            let image: NSImage = {
                let ratio = $0.size.height / $0.size.width
                $0.size.height = 18
                $0.size.width = 18 / ratio
                $0.isTemplate = true
                return $0
            }(NSImage(named: "MenuBarIcon")!)
            Label {
                Text("Euterpe")
            } icon: {
                Image(nsImage: image)
            }
        }
        .menuBarExtraStyle(.window)
    }
}
