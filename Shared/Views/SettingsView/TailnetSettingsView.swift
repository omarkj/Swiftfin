//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Defaults
import FactoryKit
import SwiftUI

// swiftlint:disable hard_coded_display_string

/// Lets the user point Swiftfin at a Jellyfin server that's only reachable
/// over a Tailscale tailnet, without the NetworkExtension entitlement tvOS
/// won't grant a third-party app. See `Tsnet/README.md` for the mechanism.
struct TailnetSettingsView: View {

    @Default(.Tailnet.isEnabled)
    private var isEnabled

    @Default(.Tailnet.hostname)
    private var hostname

    @Default(.Tailnet.controlURL)
    private var controlURL

    @Injected(\.tailnetProxyService)
    private var proxyService: TailnetProxyService

    @Injected(\.keychainService)
    private var keychainService

    @State
    private var authKey: String = ""

    @State
    private var statusMessage: String?

    @State
    private var isError = false

    var body: some View {
        Form(systemImage: "network") {
            Section {
                Toggle("Enable tailnet proxy", isOn: $isEnabled)
            } footer: {
                Text("Routes Jellyfin server, image, and playback traffic through a local proxy backed by Tailscale. Takes effect the next time Swiftfin launches.")
            }

            Section {
                SecureField("Auth key", text: $authKey, maskToggle: .enabled)
            } header: {
                Text("Auth Key")
            } footer: {
                Text("A reusable, tagged Tailscale pre-auth key. Stored in the keychain, never in plaintext settings.")
            }

            Section {
                TextField("Hostname", text: $hostname)
                TextField("Control URL (optional)", text: $controlURL)
                    #if !os(tvOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    #endif
            } header: {
                Text("Node")
            } footer: {
                Text("Leave the control URL blank to use Tailscale's coordination server. Set it only if you're running your own (for example, Headscale).")
            }

            Section {
                LabeledContent("Status", value: proxyService.isRunning ? "Running on port \(proxyService.port ?? 0)" : "Not running")

                Button("Save & Test Connection") {
                    saveAndTest()
                }

                if proxyService.isRunning {
                    Button("Stop", role: .destructive) {
                        proxyService.stop()
                        statusMessage = "Stopped"
                        isError = false
                    }
                }
            } footer: {
                if let statusMessage {
                    Text(statusMessage)
                        .foregroundStyle(isError ? .red : .secondary)
                }
            }
        }
        .labeledContentStyle(.focusable)
        .navigationTitle("Tailnet Proxy")
        .onAppear {
            authKey = keychainService.get(TailnetProxyService.authKeyKeychainKey) ?? ""
        }
    }

    private func saveAndTest() {
        keychainService.set(authKey, forKey: TailnetProxyService.authKeyKeychainKey)

        guard !authKey.isEmpty else {
            statusMessage = "Enter an auth key before testing."
            isError = true
            return
        }

        do {
            let port = try proxyService.start(
                authKey: authKey,
                hostname: hostname,
                controlURL: controlURL.isEmpty ? nil : controlURL
            )
            statusMessage = "Connected — proxying on 127.0.0.1:\(port)."
            isError = false
        } catch {
            statusMessage = error.localizedDescription
            isError = true
        }
    }
}

// swiftlint:enable hard_coded_display_string
