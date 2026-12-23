// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/rand"
	"crypto/subtle"
	"fmt"
	"io"
	"io/fs"
	"math/big"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"
)

func tailSecret() string {
	var key [32]byte
	rand.Read(key[:])
	return b64.EncodeToString(key[:])
}

// One helper, one local approval, one active connection. The Mac keeps
// the approved public key only while this helper runs.
type tailSession struct {
	ctx                      context.Context
	stop                     context.CancelFunc
	cfg                      tailConfig
	files                    fs.FS
	display                  uint32
	demo, allowVoice, camera bool
	homeScreen               bool
	voice                    *pocketVoice
	approvals                <-chan string
	armed                    <-chan struct{}
	handshake                *time.Timer

	connection sync.Mutex
	homeCode   string // guarded by connection, cleared on the first attempt
	grant      tailGrant
}

func runTail(phoneID, expectedHost, display string, allowVoice, camera, syncVoice, homeScreen bool) error {
	id, err := strconv.ParseUint(display, 10, 32)
	if err != nil || id == 0 {
		return errTail
	}
	voice := &pocketVoice{enabled: syncVoice && allowVoice, updates: make(chan string, 8), disabled: make(chan struct{})}
	approvals := make(chan string)
	parent, cancel, armed := watchPanel(os.Stdin, voice, approvals)
	defer cancel()
	ctx, stop := signal.NotifyContext(parent, os.Interrupt, syscall.SIGTERM)
	defer stop()
	cfg, err := selectedTail(ctx, phoneID, expectedHost)
	if err != nil {
		return errTail
	}
	exe, err := os.Executable()
	if err != nil {
		return errTail
	}
	files := os.DirFS(filepath.Join(filepath.Dir(exe), "..", "Resources", "Phone"))
	if _, err := fs.Stat(files, "index.html"); err != nil {
		return errTail
	}
	if homeScreen {
		for _, path := range []string{"home.html", "manifest.webmanifest", "apple-touch-icon.png"} {
			if _, err := fs.Stat(files, path); err != nil {
				return errTail
			}
		}
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return errTail
	}
	defer ln.Close()
	cleanup, err := startServe(ctx, stop, cfg, "http://"+ln.Addr().String())
	if err != nil {
		return err
	}
	defer cleanup()
	h := &tailSession{ctx: ctx, stop: stop, cfg: cfg, files: files, display: uint32(id), allowVoice: allowVoice, camera: camera,
		approvals: approvals, armed: armed, voice: voice, homeScreen: homeScreen}
	// Only the initial handshake has an absolute deadline. No expiry or
	// re-approval is imposed on an already approved tab after transport loss.
	h.handshake = time.AfterFunc(2*time.Minute, stop)
	defer h.handshake.Stop()
	srv := &http.Server{Handler: h, ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 8 * time.Second, WriteTimeout: 10 * time.Second, IdleTimeout: 15 * time.Second, MaxHeaderBytes: 16384}
	defer srv.Close()
	if homeScreen {
		// iOS retains the Home Screen launch URL. Keep it free of credentials.
		n, err := rand.Int(rand.Reader, big.NewInt(100_000_000))
		if err != nil {
			return errTail
		}
		h.homeCode = fmt.Sprintf("%08d", n.Int64())
		emit("home-code", h.homeCode)
		emit("pocket", "https://"+cfg.authority()+"/app")
	} else {
		h.grant.invite = tailSecret()
		emit("pocket", "https://"+cfg.authority()+"/#tail="+h.grant.invite)
	}
	go func() { _ = srv.Serve(ln); stop() }()
	<-ctx.Done()
	// HTTP shutdown doesn't wait for hijacked sockets. Give the active loop
	// time to stop audio and notify the phone before returning to the menu.
	h.connection.Lock()
	defer h.connection.Unlock()
	if h.grant.phone == nil {
		return pairingFailed
	}
	emit("session", "-")
	return nil
}

func oneHeader(r *http.Request, key, value string) bool {
	values := r.Header.Values(key)
	return len(values) == 1 && values[0] == value
}

// Only trust identity headers on the loopback hop from Serve. The phone
// must match both the selected node's address and the expected account.
// Local processes can forge headers, so both an invitation and the separate
// six-digit verification on the Mac are mandatory.
func (c tailConfig) permits(r *http.Request) bool {
	src, err := netip.ParseAddrPort(r.RemoteAddr)
	if err != nil || !src.Addr().IsLoopback() || r.Host != c.authority() || len(r.Header.Values("Tailscale-Funnel-Request")) != 0 ||
		!oneHeader(r, "X-Forwarded-Proto", "https") || !oneHeader(r, "X-Forwarded-Host", c.authority()) ||
		!oneHeader(r, "Tailscale-User-Login", mime.QEncoding.Encode("utf-8", c.Login)) {
		return false
	}
	ips := r.Header.Values("X-Forwarded-For")
	if len(ips) != 1 {
		return false
	}
	ip, err := netip.ParseAddr(ips[0])
	return err == nil && slices.Contains(c.PhoneIPs, ip)
}

var phoneAsset = regexp.MustCompile(`^assets/[A-Za-z0-9_.-]+[.](js|css|woff2|webp|svg|png)$`)

// Exchange the Mac-only code for one invitation. Serializing with socket
// authentication prevents a second exchange or a race with enrollment.
func (h *tailSession) install(w http.ResponseWriter, r *http.Request) {
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 8))
	if !h.connection.TryLock() {
		http.Error(w, "No invitation", http.StatusGone)
		return
	}
	defer h.connection.Unlock()
	code := h.homeCode
	h.homeCode = ""
	if code == "" || h.ctx.Err() != nil {
		http.Error(w, "No invitation", http.StatusGone)
		return
	}
	if err != nil || subtle.ConstantTimeCompare(data, []byte(code)) != 1 {
		http.Error(w, "Pairing failed", http.StatusForbidden)
		h.stop()
		return
	}
	h.grant.invite = tailSecret()
	w.Header().Set("Content-Type", "text/plain")
	_, _ = io.WriteString(w, h.grant.invite)
}

func (h *tailSession) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	header := w.Header()
	header.Set("Cache-Control", "no-store")
	header.Set("Referrer-Policy", "no-referrer")
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("X-Frame-Options", "DENY")
	header.Set("Cross-Origin-Resource-Policy", "same-origin")
	csp := "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; script-src 'self'; worker-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self' wss://" + h.cfg.authority()
	if h.homeScreen {
		csp += "; manifest-src 'self'"
	}
	header.Set("Content-Security-Policy", csp)
	policy := func(allowed bool) string {
		if allowed {
			return "(self)"
		}
		return "()"
	}
	header.Set("Permissions-Policy", "geolocation=(), camera="+policy(h.camera)+", microphone="+policy(h.allowVoice))
	origin := "https://" + h.cfg.authority()
	same := oneHeader(r, "Origin", origin)
	if h.ctx.Err() != nil || !h.cfg.permits(r) || r.RequestURI != r.URL.Path || (!same && len(r.Header.Values("Origin")) > 0) {
		http.Error(w, "Forbidden", http.StatusForbidden)
		return
	}
	if h.homeScreen && r.URL.Path == "/install" && r.Method == http.MethodPost {
		if !same || !oneHeader(r, "Content-Type", "text/plain") {
			http.Error(w, "Forbidden", http.StatusForbidden)
			return
		}
		h.install(w, r)
		return
	}
	if (r.URL.Path == "/ticket" || r.URL.Path == "/close") && r.Method == http.MethodPost && same {
		data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 130))
		if err != nil {
			http.Error(w, "Invalid request", 400)
			return
		}
		if r.URL.Path == "/ticket" {
			ticket, active := h.grant.issue(string(data))
			if !active {
				http.Error(w, "No session", http.StatusGone)
				return
			}
			if ticket == "" {
				http.Error(w, "Try later", http.StatusTooManyRequests)
				return
			}
			w.Header().Set("Content-Type", "text/plain")
			_, _ = io.WriteString(w, ticket)
			return
		}
		ticket, sig, _ := strings.Cut(string(data), " ")
		if !h.redeem("close", ticket, sig) {
			http.Error(w, "Forbidden", http.StatusForbidden)
			return
		}
		w.WriteHeader(http.StatusNoContent)
		h.stop()
		return
	}
	if r.Method != http.MethodGet {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if r.URL.Path == "/session" {
		if !same {
			http.Error(w, "Forbidden", http.StatusForbidden)
			return
		}
		h.socket(w, r)
		return
	}
	path := strings.TrimPrefix(r.URL.Path, "/")
	switch {
	case path == "" && !h.homeScreen:
		path = "index.html"
		header.Set("X-Pocketdive-Viewer", "1")
	case h.homeScreen && path == "app":
		path = "home.html"
	case h.homeScreen && path == "manifest.webmanifest":
		header.Set("Content-Type", "application/manifest+json")
	case h.homeScreen && path == "apple-touch-icon.png":
	case !phoneAsset.MatchString(path) && path != "voice-worklet.js" && path != "mark.svg" && path != "sky.webp" && path != "license.txt" && path != "third-party.txt":
		http.NotFound(w, r)
		return
	}
	http.ServeFileFS(w, r, h.files, path)
}

// Gorilla permits a single writer. A slow reader may delay a frame, but
// cannot create an unbounded write queue or block teardown indefinitely.
type tailSocket struct {
	c  *websocket.Conn
	mu sync.Mutex
}

func (s *tailSocket) write(kind, serial int, data []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	_ = s.c.SetWriteDeadline(time.Now().Add(2 * time.Second))
	// Pair the marker with the first chunk under one lock. Subsequent
	// chunks yield to control traffic, including mute and heartbeats.
	if serial != 0 {
		if err := s.c.WriteMessage(websocket.TextMessage, []byte("detail "+strconv.Itoa(serial))); err != nil {
			return err
		}
	}
	return s.c.WriteMessage(kind, data)
}
func (s *tailSocket) text(msg string) error { return s.write(websocket.TextMessage, 0, []byte(msg)) }
func (s *tailSocket) picture(serial int, data []byte) error {
	return s.write(websocket.BinaryMessage, serial, data)
}

func (h *tailSession) socket(w http.ResponseWriter, r *http.Request) {
	// Gorilla also checks Origin against Host. Both were checked exactly above.
	upgrade := websocket.Upgrader{HandshakeTimeout: 4 * time.Second}
	c, err := upgrade.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer c.Close()
	s := &tailSocket{c: c}
	c.SetReadLimit(256)
	_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
	kind, auth, err := c.ReadMessage()
	if err != nil || kind != websocket.TextMessage || !h.connection.TryLock() {
		return
	}
	defer h.connection.Unlock()
	if h.ctx.Err() != nil {
		return
	}
	fields := strings.Split(string(auth), " ")
	var phone *ecdsa.PublicKey
	switch {
	case len(fields) == 4 && fields[0] == "auth":
		phone = h.bootstrap(fields[1], fields[2], fields[3])
		if phone == nil {
			if h.homeCode == "" && h.grant.invite == "" && h.grant.phone == nil {
				h.stop()
			}
			_ = s.text("ended")
			return
		}
	case len(fields) == 3 && fields[0] == "resume":
		if !h.redeem("resume", fields[1], fields[2]) {
			// A tab from an earlier pairing can never claim this grant.
			_ = s.text("ended")
			return
		}
	default:
		_ = s.text("ended")
		return
	}
	// Re-read local status after proof of possession, both on the first
	// connection and on resume. A stale picker or reassigned address cannot
	// change the device the Mac approved.
	if !h.demo {
		cfg, err := selectedTail(h.ctx, h.cfg.PhoneID, h.cfg.Host)
		if err != nil || !h.cfg.sameDevice(cfg) || !cfg.permits(r) {
			_ = s.text("ended")
			h.stop()
			return
		}
	}
	ctx, cancel := context.WithCancel(h.ctx)
	defer cancel()
	packets := make(chan webrtc.DataChannelMessage, 64)
	photos := make(chan []byte, 32)
	c.SetReadLimit(pictureChunk + 2)
	_ = c.SetReadDeadline(time.Time{})
	go func() {
		defer cancel()
		for {
			typ, data, err := c.ReadMessage()
			if err != nil || ctx.Err() != nil {
				return
			}
			var msg webrtc.DataChannelMessage
			switch {
			case typ == websocket.TextMessage && string(data) == "bye":
				// A browser may close immediately after sending bye. Revoke before
				// the subsequent read can report a recoverable transport failure.
				h.stop()
				return
			case typ == websocket.TextMessage && len(data) <= 1024:
				msg = webrtc.DataChannelMessage{IsString: true, Data: data}
			case typ == websocket.BinaryMessage && len(data) == 961 && data[0] == 0:
				msg = webrtc.DataChannelMessage{Data: data[1:]}
			case typ == websocket.BinaryMessage && len(data) >= 3 && data[0] == 1 && h.camera:
				select {
				case photos <- data[1:]:
					continue
				default:
					return
				}
			default:
				return
			}
			select {
			case packets <- msg:
			default:
				return
			}
		}
	}()
	if phone != nil {
		emit("pairing", "1")
		if verifyPhone(ctx, s.text, h.approvals, packets, photos) != nil {
			_ = s.text("ended")
			h.stop()
			return
		}
		emit("session", "pocket")
		select {
		case <-h.armed:
		case <-ctx.Done():
			h.stop()
			return
		case <-time.After(6 * time.Second):
			h.stop()
			return
		}
		if !h.handshake.Stop() || ctx.Err() != nil {
			h.stop()
			return
		}
		h.grant.approve(phone)
	} else {
		emit("recovering", "0")
	}

	out := pocketOutput{text: s.text, picture: s.picture, buffered: func() uint64 { return 0 }, private: true, camera: h.camera}
	err = servePocket(ctx, cancel, h.demo, !h.allowVoice, []uint32{h.display}, out, packets, photos, "", h.voice, nil)
	cancel()
	if err == transportLost && h.ctx.Err() == nil {
		emit("photo", "-")
		emit("recovering", "1")
		return
	}
	_ = s.text("ended")
	h.stop()
}
