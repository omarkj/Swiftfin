// Package main builds a C archive (via `go build -buildmode=c-archive`) that
// embeds a tsnet.Server and exposes a local HTTP/CONNECT proxy in front of
// it. The Swift app points a URLSessionConfiguration's connectionProxyDictionary
// at the returned loopback port, so every Jellyfin API/media request the app
// already makes is transparently dialed out over the tailnet — no packet
// tunnel provider, no NetworkExtension entitlement.
//
// Build for tvOS with Scripts/build-tsnet-xcframework.sh (must run on macOS
// with Xcode installed); see Tsnet/README.md for details.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"io"
	"log"
	"net"
	"net/http"
	"sync"

	"tailscale.com/tsnet"
)

var (
	mu       sync.Mutex
	srv      *tsnet.Server
	listener net.Listener
)

// TsnetStartProxy brings up the tsnet node (joining/reusing the tailnet
// identified by authKey) and starts serving a local proxy on
// 127.0.0.1:<os-assigned port>. It returns the port on success, or -1 on
// failure. Calling it again while already running is a no-op that returns
// the existing port.
//
//export TsnetStartProxy
func TsnetStartProxy(stateDir, authKey, hostname, controlURL *C.char) C.int {
	mu.Lock()
	defer mu.Unlock()

	if listener != nil {
		return C.int(listener.Addr().(*net.TCPAddr).Port)
	}

	ts := &tsnet.Server{
		Dir:      C.GoString(stateDir),
		Hostname: C.GoString(hostname),
		AuthKey:  C.GoString(authKey),
	}
	if cu := C.GoString(controlURL); cu != "" {
		ts.ControlURL = cu
	}

	if err := ts.Start(); err != nil {
		log.Printf("tsnetproxy: start failed: %v", err)
		return -1
	}

	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Printf("tsnetproxy: listen failed: %v", err)
		ts.Close()
		return -1
	}

	handler := newProxyHandler(ts.Dial)
	go func() {
		if err := http.Serve(l, handler); err != nil {
			// Serve returns once the listener is closed by TsnetStopProxy;
			// that's the expected shutdown path, so this is just informational.
			log.Printf("tsnetproxy: serve exited: %v", err)
		}
	}()

	srv = ts
	listener = l

	return C.int(l.Addr().(*net.TCPAddr).Port)
}

// TsnetStopProxy tears down the local proxy listener and the tsnet node.
// Safe to call even if the proxy was never started.
//
//export TsnetStopProxy
func TsnetStopProxy() {
	mu.Lock()
	defer mu.Unlock()

	if listener != nil {
		listener.Close()
		listener = nil
	}
	if srv != nil {
		srv.Close()
		srv = nil
	}
}

// TsnetProxyPort returns the currently bound loopback port, or -1 if the
// proxy isn't running.
//
//export TsnetProxyPort
func TsnetProxyPort() C.int {
	mu.Lock()
	defer mu.Unlock()

	if listener == nil {
		return -1
	}
	return C.int(listener.Addr().(*net.TCPAddr).Port)
}

type dialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

// proxyHandler implements a minimal forward proxy: CONNECT for HTTPS
// tunneling (what URLSession does for any https:// request once configured
// with an HTTPS proxy) and plain request forwarding for HTTP. All outbound
// dials go through the tsnet node instead of the host's default network,
// which is what actually routes traffic over the tailnet.
type proxyHandler struct {
	transport *http.Transport
}

func newProxyHandler(dial dialFunc) *proxyHandler {
	return &proxyHandler{
		transport: &http.Transport{
			DialContext: dial,
		},
	}
}

func (p *proxyHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodConnect {
		p.handleConnect(w, r)
		return
	}
	p.handleHTTP(w, r)
}

func (p *proxyHandler) handleConnect(w http.ResponseWriter, r *http.Request) {
	dst, err := p.transport.DialContext(r.Context(), "tcp", r.Host)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	defer dst.Close()

	hijacker, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "hijacking not supported", http.StatusInternalServerError)
		return
	}
	src, _, err := hijacker.Hijack()
	if err != nil {
		return
	}
	defer src.Close()

	if _, err := src.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n")); err != nil {
		return
	}

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		io.Copy(dst, src)
	}()
	go func() {
		defer wg.Done()
		io.Copy(src, dst)
	}()
	wg.Wait()
}

func (p *proxyHandler) handleHTTP(w http.ResponseWriter, r *http.Request) {
	outReq := r.Clone(r.Context())
	outReq.RequestURI = ""

	resp, err := p.transport.RoundTrip(outReq)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	dstHeader := w.Header()
	for k, vv := range resp.Header {
		for _, v := range vv {
			dstHeader.Add(k, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, resp.Body)
}

func main() {}
