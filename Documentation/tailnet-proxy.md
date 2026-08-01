## Tailnet Proxy (tvOS)

Swiftfin tvOS can reach a Jellyfin server that's only exposed on a private
[Tailscale](https://tailscale.com) tailnet, without requiring the
`NetworkExtension` entitlement Apple doesn't grant third-party tvOS apps for
a packet-tunnel VPN.

### How it works

```
Swiftfin tvOS (Swift)
  └─ URLSessionConfiguration.swiftfin configured with a local HTTP proxy
        └─ Tsnet/cmd/tsnetproxy (Go, embedded as a static XCFramework)
              tsnet.Server + local HTTP/CONNECT proxy
              └─ dials out over the tailnet (WireGuard, DERP, MagicDNS)
```

`tsnet` runs an entirely userspace WireGuard netstack in-process and hands
back a `net.Conn` per outbound connection — it never creates a system
network interface, so there's nothing for tvOS to refuse an entitlement to.
A small Go proxy (`Tsnet/cmd/tsnetproxy`) wraps that `Dial` in a local
HTTP/CONNECT proxy server; `TailnetProxyService`
(`Shared/Services/TailnetProxy/TailnetProxyService.swift`) starts it at app
launch and points `URLSessionConfiguration.swiftfin` at the resulting
loopback port via `connectionProxyDictionary`. Every existing Jellyfin
API/image/playback request Swiftfin already makes goes through unchanged.

### Setting it up

1. In the Tailscale admin console, generate a **reusable, tagged** pre-auth
   key (for example `tag:appletv-client`) and, if you want to lock it down,
   an ACL that only lets that tag reach your Jellyfin host on its port.
2. On the Apple TV, open **Settings → Tailnet Proxy**, paste the auth key,
   set a hostname for this device on the tailnet, and enable the toggle.
   Tap **Save & Test Connection** to verify it comes up immediately, or
   just relaunch the app — the proxy starts automatically at launch when
   enabled.
3. Add your Jellyfin server using its Tailscale MagicDNS name (for example
   `http://jellyfin.your-tailnet.ts.net:8096`). Nothing else about adding a
   server changes; the proxy resolves and dials it transparently.

The auth key lives in the keychain, never in `UserDefaults` or plaintext.
tsnet persists the node's identity under Application Support after the
first successful connection, so the auth key is only consumed once per
install — later launches reuse that identity.

### Building

The Go proxy is cross-compiled into an XCFramework by hand (`gomobile bind`
doesn't target tvOS) — see `Tsnet/README.md` and
`Scripts/build-tsnet-xcframework.sh`. That step requires macOS + Xcode.

### Known limitations

- **tvOS only.** iOS can already run Tailscale's own app as a system VPN,
  so this workaround isn't needed there; `TailnetProxyService.start` throws
  on other platforms.
- **Binary size.** `tsnet` pulls in WireGuard, DERP, and a netstack —
  expect the XCFramework to add tens of MB to the tvOS build.
- **Takes effect on next launch.** `URLSession` snapshots its configuration
  at creation time, so toggling the proxy on doesn't retroactively affect
  sessions already in use during the current app run.
