# Tsnet Proxy

A tiny Go program (`cmd/tsnetproxy`) that embeds a [`tsnet.Server`](https://pkg.go.dev/tailscale.com/tsnet)
and serves a local HTTP/CONNECT proxy in front of it. Swiftfin tvOS points a
`URLSessionConfiguration` at that local proxy so all of its existing Jellyfin
API/image/playback traffic is transparently dialed out over a Tailscale
tailnet — no packet-tunnel provider, no `NetworkExtension` entitlement.

See `Shared/Services/TailnetProxy/TailnetProxyService.swift` for the Swift
side, and the top-level design notes for the full picture.

## Why a proxy instead of a VPN

tvOS does not grant third-party apps the `NetworkExtension` entitlement a
packet-tunnel provider needs, so there's no way to run Tailscale as a system
VPN on Apple TV. `tsnet` sidesteps that: it runs as an in-process userspace
netstack and hands out a `net.Conn` per outbound connection
(`srv.Dial`) without ever touching the OS network stack. Wrapping that in a
local HTTP proxy and pointing `URLSession` at it means zero changes to
Jellyfin's own networking code — just proxy config at app launch.

## Building

`gomobile bind` only targets iOS/Android, so this cross-compiles the Go
package directly against the Apple TV SDK and packages the result as an
XCFramework by hand. **This must run on macOS with Xcode installed** — it
cannot be done from a Linux dev container/CI runner:

```sh
Scripts/build-tsnet-xcframework.sh
```

This produces `Tsnet/build/TsnetProxy.xcframework` (device `arm64` +
simulator `arm64`/`x86_64` fat slice). Add it to `Swiftfin.xcodeproj`,
embedded on the **Swiftfin tvOS** target only (`General` → `Frameworks,
Libraries, and Embedded Content` → embed & sign), the same way
`GoogleCastSDK.xcframework` is checked in and wired up.

The build output isn't committed — `Tsnet/.gitignore` excludes it — because
it's a large (tens-of-MB) generated binary that only needs to exist on the
machine actually shipping a build.

## Exported C symbols

```c
int  TsnetStartProxy(char* stateDir, char* authKey, char* hostname, char* controlURL);
void TsnetStopProxy(void);
int  TsnetProxyPort(void);
```

- `TsnetStartProxy` brings up the tsnet node and the local proxy, returning
  the loopback port it bound (or `-1` on failure). Calling it again while
  already running is a no-op that returns the existing port.
- `stateDir` is where tsnet persists node identity between launches — pass
  a stable per-app-install directory. `authKey` should be a reusable or
  ephemeral pre-auth key from the Tailscale admin console; the very first
  successful start consumes it (a reusable key survives, ephemeral keys
  don't need to survive), and every subsequent launch reuses the stored
  node identity in `stateDir` without needing the key again.
- `controlURL` is optional; leave it empty for Tailscale's own coordination
  server, or set it to a self-hosted Headscale URL.

## Development

The package is plain Go and buildable/testable on any platform:

```sh
cd Tsnet
go build ./...
go vet ./...
```

Cross-compiling the actual `c-archive` for tvOS is the part that needs
macOS + Xcode (see above).
