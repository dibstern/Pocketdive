// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"testing/fstest"
	"testing/synctest"
	"time"

	"github.com/gorilla/websocket"
)

var sampleTail = tailConfig{"mac.example.ts.net", "example@example.org", "phone-1", []netip.Addr{netip.MustParseAddr("100.80.1.2"), netip.MustParseAddr("fd7a:115c:a1e0::2")}}

func TestSelectPhone(t *testing.T) {
	var status tailStatus
	if err := json.Unmarshal([]byte(`{
 "BackendState":"Running","Self":{"UserID":7,"DNSName":"mac.example.ts.net."},
 "CertDomains":["mac.example.ts.net"],"User":{"7":{"LoginName":"example@example.org"}},
 "Peer":{
 "p1":{"ID":"phone-1","UserID":7,"DNSName":"phone.example.ts.net.","TailscaleIPs":["100.80.1.2","fd7a:115c:a1e0::2"]},
 "p2":{"ID":"phone-2","UserID":8,"DNSName":"friend.example.ts.net.","TailscaleIPs":["100.80.1.3"]},
 "p3":{"ID":"phone-3","UserID":7,"DNSName":"tagged.example.ts.net.","Tags":["tag:server"],"TailscaleIPs":["100.80.1.4"]},
 "p4":{"ID":"phone-4","UserID":7,"DNSName":"lan.example.ts.net.","TailscaleIPs":["192.168.0.5"]}}}`), &status); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"phone", "phone.example.ts.net", "100.80.1.2", "fd7a:115c:a1e0::2"} {
		cfg, err := status.config(name)
		if err != nil || cfg.Host != sampleTail.Host || cfg.Login != sampleTail.Login || cfg.PhoneID != sampleTail.PhoneID || len(cfg.PhoneIPs) != 2 {
			t.Fatal("selection failed")
		}
	}
	for _, name := range []string{"", "friend", "unknown", "tagged", "lan", "100.80.1.3"} {
		if _, err := status.config(name); err == nil {
			t.Fatal("accepted unapproved peer")
		}
	}
	for _, host := range []string{"mac.example.ts.net.evil", "localhost", "user@mac.example.ts.net", "mac.example.ts.net/path"} {
		status.Self.DNSName = host
		status.CertDomains = []string{host}
		if _, err := status.config("phone"); err == nil {
			t.Fatal("accepted invalid host")
		}
	}
}

func TestServeRoute(t *testing.T) {
	var sc serveConfig
	if err := json.Unmarshal([]byte(`{"TCP":{"443":{"HTTPS":true}},"Foreground":{"test":{
 "TCP":{"9443":{"HTTPS":true}},"Web":{"mac.example.ts.net:9443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:55555"}}}}}}}`), &sc); err != nil {
		t.Fatal(err)
	}
	const target = "http://127.0.0.1:55555"
	host := sampleTail.authority()
	if !sc.occupied() || !sc.ready(host, target) || sc.ready(host, "http://127.0.0.1:55556") {
		t.Fatal("did not verify ephemeral proxy")
	}
	sc.AllowFunnel = map[string]bool{host: true}
	if sc.ready(host, target) {
		t.Fatal("allowed funnel")
	}
	sc.Foreground = nil
	sc.AllowFunnel = nil
	if sc.occupied() || sc.ready(host, target) {
		t.Fatal("unexpected conflict on other port")
	}
}

func tailHeaders() http.Header {
	hdr := make(http.Header)
	hdr.Set("Host", sampleTail.authority())
	hdr.Set("Origin", "https://"+sampleTail.authority())
	hdr.Set("X-Forwarded-Host", sampleTail.authority())
	hdr.Set("X-Forwarded-Proto", "https")
	hdr.Set("X-Forwarded-For", sampleTail.PhoneIPs[0].String())
	hdr.Set("Tailscale-User-Login", sampleTail.Login)
	return hdr
}

func TestPrivateHTTP(t *testing.T) {
	h := tailSession{cfg: sampleTail, ctx: t.Context(), files: fstest.MapFS{"index.html": {Data: []byte("phone")}, "private.key": {Data: []byte("excluded")}}}
	for _, test := range []struct {
		path, header, value string
		want                int
	}{
		{"/", "", "", 200}, {"/", "X-Forwarded-For", "fd7a:115c:a1e0::2", 200},
		{"/private.key", "", "", 404}, {"/api/pair", "", "", 404}, {"/?key=123", "", "", 403},
		{"/", "Tailscale-User-Login", "other", 403}, {"/", "Tailscale-User-Login", "", 403},
		{"/", "X-Forwarded-For", "100.80.1.3", 403}, {"/", "X-Forwarded-For", "100.80.1.2, 10.0.0.1", 403},
		{"/", "X-Forwarded-Host", "wrong.example.ts.net:9443", 403}, {"/", "X-Forwarded-Proto", "http", 403},
		{"/", "Tailscale-Funnel-Request", "?1", 403}, {"/", "Origin", "https://example.org", 403},
		{"/session", "Origin", "", 403}, {"/session", "Origin", "https://mac.example.ts.net", 403},
		{"/", "RemoteAddr", "192.168.1.1:1234", 403}, {"/", "Host", "127.0.0.1", 403}, {"/", "Duplicate", "", 403},
	} {
		r := httptest.NewRequest(http.MethodGet, test.path, nil)
		r.Host = sampleTail.authority()
		r.RemoteAddr = "127.0.0.1:1234"
		r.Header = tailHeaders()
		switch test.header {
		case "RemoteAddr":
			r.RemoteAddr = test.value
		case "Host":
			r.Host = test.value
		case "Duplicate":
			r.Header.Add("Tailscale-User-Login", sampleTail.Login)
		case "":
		default:
			if test.value == "" {
				r.Header.Del(test.header)
			} else {
				r.Header.Set(test.header, test.value)
			}
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != test.want {
			t.Errorf("%s %s returned %d, want %d", test.path, test.header, w.Code, test.want)
		}
		if test.want == 200 && (w.Body.String() != "phone" || w.Header().Get("Cache-Control") != "no-store" || !strings.Contains(w.Header().Get("Content-Security-Policy"), "wss://"+sampleTail.authority()) || !strings.Contains(w.Header().Get("Permissions-Policy"), "camera=(), microphone=()")) {
			t.Fatal("missing private resource policy")
		}
	}
}

type mockPanel struct {
	*tailSession
	answer  chan string
	visible chan struct{}
	url     string
	token   string
	key     *ecdsa.PrivateKey
}

func syntheticTail(t *testing.T) *mockPanel {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	p := &mockPanel{answer: make(chan string, 1), visible: make(chan struct{}, 1), token: tailSecret()}
	p.tailSession = &tailSession{ctx: ctx, stop: cancel, grant: tailGrant{invite: p.token}, cfg: sampleTail, demo: true, allowVoice: true,
		approvals: p.answer, armed: p.visible, voice: &pocketVoice{disabled: make(chan struct{}), updates: make(chan string, 8)}, handshake: time.AfterFunc(2*time.Minute, cancel)}
	p.key, _ = ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	srv := httptest.NewServer(p.tailSession)
	p.url = srv.URL
	t.Cleanup(func() { cancel(); p.handshake.Stop(); srv.Close() })
	return p
}
func (p *mockPanel) sign(action, ticket string) string {
	hash := sha256.Sum256([]byte("Pocketdive/1\nhttps://mac.example.ts.net:9443\n" + action + "\n" + ticket))
	r, s, err := ecdsa.Sign(rand.Reader, p.key, hash[:])
	if err != nil {
		panic(err)
	}
	return b64.EncodeToString(append(r.FillBytes(make([]byte, 32)), s.FillBytes(make([]byte, 32))...))
}
func (p *mockPanel) auth(token string) string {
	public, _ := p.key.PublicKey.Bytes()
	return "auth " + token + " " + b64.EncodeToString(public) + " " + p.sign("auth", token)
}
func (p *mockPanel) ticket(t *testing.T, action string) string {
	t.Helper()
	req, _ := http.NewRequest("POST", p.url+"/ticket", strings.NewReader(action))
	req.Header = tailHeaders()
	req.Host = p.cfg.authority()
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil || len(data) != 43 || resp.StatusCode != 200 {
		t.Fatal("missing challenge")
	}
	id := string(data)
	return id + " " + p.sign(action, id)
}

func TestPrivateProof(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := &mockPanel{tailSession: &tailSession{cfg: sampleTail}}
		p.key, _ = ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if _, ok := p.grant.issue("resume"); ok {
			t.Fatal("issued before approval")
		}
		p.grant.approve(&p.key.PublicKey)
		time.Sleep(90 * 24 * time.Hour)
		ticket, _ := p.grant.issue("resume")
		sig := p.sign("resume", ticket)
		if !p.redeem("resume", ticket, sig) || p.redeem("resume", ticket, sig) {
			t.Fatal("ticket not single use")
		}
		ticket, _ = p.grant.issue("resume")
		if p.redeem("close", ticket, p.sign("close", ticket)) {
			t.Fatal("wrong ticket purpose")
		}
		ticket, _ = p.grant.issue("close")
		if p.redeem("close", ticket, p.sign("resume", ticket)) {
			t.Fatal("wrong proof purpose")
		}
		ticket, _ = p.grant.issue("resume")
		time.Sleep(15 * time.Second)
		if p.redeem("resume", ticket, p.sign("resume", ticket)) {
			t.Fatal("expired ticket accepted")
		}
		ticket, _ = p.grant.issue("resume")
		p.key, _ = ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if p.redeem("resume", ticket, p.sign("resume", ticket)) {
			t.Fatal("different phone key accepted")
		}
	})
}
func (p *mockPanel) dial(t *testing.T, auth string) *websocket.Conn {
	t.Helper()
	c, _, err := websocket.DefaultDialer.Dial("ws"+p.url[4:]+"/session", tailHeaders())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	c.SetReadDeadline(time.Now().Add(4 * time.Second))
	writeText(t, c, auth)
	return c
}
func writeText(t *testing.T, c *websocket.Conn, s string) {
	t.Helper()
	if err := c.WriteMessage(websocket.TextMessage, []byte(s)); err != nil {
		t.Fatal(err)
	}
}
func readText(t *testing.T, c *websocket.Conn) string {
	t.Helper()
	kind, data, err := c.ReadMessage()
	if err != nil || kind != websocket.TextMessage {
		t.Fatalf("expected text frame, err=%v", err)
	}
	return string(data)
}
func (p *mockPanel) waitIdle() {
	p.connection.Lock()
	p.connection.Unlock()
}
func (p *mockPanel) approve(t *testing.T, valid bool) *websocket.Conn {
	t.Helper()
	c := p.dial(t, p.auth(p.token))
	var challenge struct{ Type, Code string }
	if json.Unmarshal([]byte(readText(t, c)), &challenge) != nil || challenge.Type != "verify" || len(challenge.Code) != 6 {
		t.Fatal("no challenge")
	}
	if !valid {
		p.answer <- "invalid"
		return c
	}
	p.answer <- challenge.Code
	p.visible <- struct{}{}
	return c
}
func welcome(t *testing.T, c *websocket.Conn, voice bool) {
	t.Helper()
	var msg struct {
		Type, Resume          string
		Count                 int
		Camera, Voice, Rejoin bool
	}
	if json.Unmarshal([]byte(readText(t, c)), &msg) != nil || msg.Type != "welcome" || msg.Voice != voice || msg.Count != 1 || msg.Camera || !msg.Rejoin || msg.Resume != "" {
		t.Fatal("unexpected welcome or permissions")
	}
	writeText(t, c, "ping")
	if readText(t, c) != "pong" {
		t.Fatal("missing heartbeat")
	}
}
func TestUnlimitedPrivatePairing(t *testing.T) {
	p := syntheticTail(t)
	if readText(t, p.dial(t, p.auth(tailSecret()))) != "ended" {
		t.Fatal("invalid secret accepted")
	}
	p.waitIdle()
	c := p.approve(t, true)
	welcome(t, c, true)
	key := p.ticket(t, "resume")
	if p.handshake.Stop() {
		t.Fatal("initial pairing deadline still running")
	}
	if _, _, err := p.dial(t, "resume "+key).ReadMessage(); err == nil {
		t.Fatal("second connection accepted")
	}
	writeText(t, c, "mic 1")
	if err := c.WriteMessage(websocket.BinaryMessage, make([]byte, 961)); err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(readText(t, c), "level 1 ") {
		t.Fatal("missing microphone data")
	}
	if !p.voice.accept("disable-voice") || readText(t, c) != "voice-disabled" {
		t.Fatal("failed to revoke voice")
	}
	writeText(t, c, "mic 2")
	if err := c.WriteMessage(websocket.BinaryMessage, make([]byte, 961)); err != nil {
		t.Fatal(err)
	}
	writeText(t, c, "frame 0")
	kind, data, err := c.ReadMessage()
	if err != nil || kind != websocket.BinaryMessage || len(data) < 3 || data[0] != 0 {
		t.Fatal("expected only a synthetic frame after muting")
	}
	c.Close()
	p.waitIdle()
	if readText(t, p.dial(t, p.auth(p.token))) != "ended" {
		t.Fatal("QR replay accepted")
	}
	p.waitIdle()
	c = p.dial(t, "resume "+key)
	welcome(t, c, false)
	next := p.ticket(t, "close")
	c.Close()
	p.waitIdle()
	if readText(t, p.dial(t, "resume "+key)) != "ended" {
		t.Fatal("spent resume credential accepted")
	}
	p.waitIdle()
	for _, item := range []struct {
		key    string
		status int
	}{{key, 403}, {next, 204}} {
		req, err := http.NewRequest(http.MethodPost, p.url+"/close", strings.NewReader(item.key))
		if err != nil {
			t.Fatal(err)
		}
		req.Header = tailHeaders()
		req.Host = p.cfg.authority()
		response, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		if response.StatusCode != item.status {
			t.Fatal("incorrect close authorization")
		}
	}
	if p.ctx.Err() == nil {
		t.Fatal("still paired after close")
	}
}
func TestPrivateApprovalAndInput(t *testing.T) {
	for _, op := range []string{"incorrect", "frame 1", "click", "type", "bye", "mic 123", "early audio"} {
		t.Run(op, func(t *testing.T) {
			p := syntheticTail(t)
			p.allowVoice = false
			var c *websocket.Conn
			if op == "early audio" {
				c = p.dial(t, p.auth(p.token))
				_ = readText(t, c)
				c.WriteMessage(websocket.BinaryMessage, make([]byte, 961))
			} else {
				c = p.approve(t, op != "incorrect")
				if op != "incorrect" {
					welcome(t, c, false)
					writeText(t, c, op)
				}
			}
			if readText(t, c) != "ended" {
				t.Fatal("unexpected grant")
			}
			p.waitIdle()
			if p.ctx.Err() == nil {
				t.Fatal("did not revoke")
			}
		})
	}
}
