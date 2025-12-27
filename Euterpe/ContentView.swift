//
//  ContentView.swift
//  Euterpe
//
//  Created by Amber on 23/12/2025.
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject var mediaManager: MediaManager

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Circle()
                    .fill(mediaManager.connectionStatus == "Connected" ? .green : .red)
                    .frame(width: 8, height: 8)
                Text(mediaManager.connectionStatus)
                    .font(.caption)
            }
            
            if let code = mediaManager.pairingCode {
                // STATE: Currently Pairing
                VStack(spacing: 8) {
                    Text("Pairing Code:")
                        .font(.headline)
                    Text(code)
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .foregroundColor(.accentColor)
                    
                    Text("Enter this on your phone")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .transition(.asymmetric(insertion: .push(from: .bottom), removal: .opacity))
                
            } else if mediaManager.isPaired {
                // STATE: Already Paired
                VStack(spacing: 8) {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.title)
                        .foregroundStyle(.tint)
                    
                    Text("Linked to Android")
                        .font(.subheadline)
                        .fontWeight(.medium)
                    
                    Button("Unpair Device") {
                        mediaManager.unpair()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.top, 4)
                }
                .transition(.scale.combined(with: .opacity))
                
            } else {
                // STATE: Not Linked
                Button("Link Android Device") {
                    withAnimation {
                        mediaManager.requestPairing()
                    }
                }
                .buttonStyle(.borderedProminent)
                .transition(.opacity)
            }
            
            Divider()
            
            Button("Quit Euterpe") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundColor(.secondary)
        }
        .padding()
        .frame(width: 250)
        // Global animation for all state changes
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: mediaManager.pairingCode)
    }
}

