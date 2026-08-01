//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import CoreStore
import Defaults
import FactoryKit
import Logging
import Nuke
import PulseLogHandler
import UIKit

extension SwiftfinApp {

    static func configure() {

        // Logging
        LoggingSystem.bootstrap { label in

            // TODO: have setting for log level
            //       - default info, boolean to go down to trace
            let handlers: [any LogHandler] = [PersistentLogHandler(label: label)]
            #if DEBUG
                .appending(SwiftfinConsoleHandler())
            #endif

            var multiplexHandler = MultiplexLogHandler(handlers)
            multiplexHandler.logLevel = .trace
            return multiplexHandler
        }

        // CoreStore

        CoreStoreDefaults.dataStack = SwiftfinStore.dataStack
        CoreStoreDefaults.logger = SwiftfinCorestoreLogger()

        // Nuke

        ImageCache.shared.costLimit = 1024 * 1024 * 200 // 200 MB
        ImageCache.shared.ttl = 300 // 5 min

        ImageDecoderRegistry.shared.register { context in
            guard let mimeType = context.urlResponse?.mimeType else { return nil }
            return mimeType.contains("svg") ? ImageDecoders.Empty() : nil
        }

        ImagePipeline.shared = .Swiftfin.posters

        // Tailnet proxy (tvOS only)
        //
        // Must run before anything creates a URLSession from
        // `URLSessionConfiguration.swiftfin` — URLSession snapshots its
        // configuration at init, so starting this any later would leave
        // already-created sessions dialing out directly instead of through
        // the tailnet.
        #if os(tvOS)
        if Defaults[.Tailnet.isEnabled],
           let authKey = Container.shared.keychainService().get(TailnetProxyService.authKeyKeychainKey),
           !authKey.isEmpty
        {
            let controlURL = Defaults[.Tailnet.controlURL]
            try? Container.shared.tailnetProxyService().start(
                authKey: authKey,
                hostname: Defaults[.Tailnet.hostname],
                controlURL: controlURL.isEmpty ? nil : controlURL
            )
        }
        #endif
    }
}
