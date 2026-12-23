// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/fstest"
)

const sampleCode = "01234567"

func syntheticHome(t *testing.T) *mockPanel {
	p := syntheticTail(t)
	p.homeScreen = true
	p.homeCode = sampleCode
	p.grant.invite = ""
	p.files = fstest.MapFS{
		"home.html":            {Data: []byte("home")},
		"manifest.webmanifest": {Data: []byte("{}")},
		"apple-touch-icon.png": {Data: []byte("icon")},
	}
	return p
}

func (p *mockPanel) request(t *testing.T, method, path, body string, headers http.Header) *httptest.ResponseRecorder {
	t.Helper()
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.Host = p.cfg.authority()
	r.RemoteAddr = "127.0.0.1:1234"
	r.Header = tailHeaders()
	r.Header.Set("Content-Type", "text/plain")
	for name, values := range headers {
		r.Header.Del(name)
		for _, value := range values {
			r.Header.Add(name, value)
		}
	}
	w := httptest.NewRecorder()
	p.ServeHTTP(w, r)
	if w.Header().Get("Cache-Control") != "no-store" || w.Header().Get("X-Pocketdive-Viewer") != "" {
		t.Fatal("unexpected caching or native viewer policy")
	}
	return w
}

func TestHomeScreenRoutes(t *testing.T) {
	h := syntheticHome(t)
	ordinary := syntheticTail(t)
	for _, test := range []struct{ path, body string }{{"/app", "home"}, {"/manifest.webmanifest", "{}"}, {"/apple-touch-icon.png", "icon"}} {
		r := h.request(t, "GET", test.path, "", nil)
		if r.Code != 200 || r.Body.String() != test.body || !strings.Contains(r.Header().Get("Content-Security-Policy"), "manifest-src 'self'") {
			t.Errorf("missing gated Home Screen resource %s", test.path)
		}
		if test.path == "/manifest.webmanifest" && r.Header().Get("Content-Type") != "application/manifest+json" {
			t.Fatal("missing manifest content type")
		}
		if ordinary.request(t, "GET", test.path, "", nil).Code != 404 {
			t.Fatal("Home Screen resource exposed outside Home Screen mode")
		}
		if h.request(t, "GET", test.path, "", http.Header{"X-Forwarded-For": {"100.80.1.3"}}).Code != 403 {
			t.Fatal("resource exposed to a different phone")
		}
	}
	for _, path := range []string{"/", "/home.html", "/app/", "/install"} {
		if h.request(t, "GET", path, "", nil).Code != 404 {
			t.Fatal("unintended GET route")
		}
	}
	if ordinary.request(t, "POST", "/install", sampleCode, nil).Code != 405 || ordinary.grant.invite != ordinary.token {
		t.Fatal("ordinary QR session changed")
	}
	for _, hdr := range []http.Header{
		{"Origin": nil}, {"Origin": {"https://example.org"}}, {"X-Forwarded-For": {"100.80.1.3"}},
		{"Tailscale-User-Login": {"other"}}, {"Content-Type": {"application/json"}}, {"Content-Type": {"text/plain", "text/plain"}},
	} {
		if h.request(t, "POST", "/install", sampleCode, hdr).Code != 403 || h.homeCode != sampleCode {
			t.Fatal("cross-origin or unauthorized exchange")
		}
	}
	if h.request(t, "POST", "/install?code=1", sampleCode, nil).Code != 403 || h.homeCode != sampleCode {
		t.Fatal("unexpected query string accepted")
	}
}

func TestHomeScreenExchange(t *testing.T) {
	p := syntheticHome(t)
	if p.request(t, "POST", "/ticket", "resume", nil).Code != 410 {
		t.Fatal("stale pairing must be replaced")
	}
	if readText(t, p.dial(t, p.auth(p.token))) != "ended" {
		t.Fatal("ordinary QR accepted before PIN")
	}
	p.waitIdle()
	r := p.request(t, "POST", "/install", sampleCode, nil)
	p.token = r.Body.String()
	if r.Code != 200 || len(p.token) != 43 || r.Header().Get("Content-Type") != "text/plain" || p.homeCode != "" {
		t.Fatal("did not exchange one-time code")
	}
	if p.request(t, "POST", "/install", sampleCode, nil).Code != 410 ||
		p.request(t, "POST", "/ticket", "resume", nil).Code != 410 {
		t.Fatal("issued duplicate invitation or granted access before Mac confirmation")
	}
	c := p.approve(t, true)
	welcome(t, c, true)
	c.Close()
	p.waitIdle()
	if p.request(t, "POST", "/install", sampleCode, nil).Code != 410 || readText(t, p.dial(t, p.auth(p.token))) != "ended" {
		t.Fatal("reused pairing code or enrollment invitation")
	}
	p.waitIdle()
	c = p.dial(t, "resume "+p.ticket(t, "resume"))
	welcome(t, c, true)
	c.Close()
	p.waitIdle()
}

func TestHomeScreenInvalidCode(t *testing.T) {
	for _, code := range []string{"", "1234567", "11234567", "0123456x", "01234567\n"} {
		p := syntheticHome(t)
		if p.request(t, "POST", "/install", code, nil).Code != 403 || p.ctx.Err() == nil || p.homeCode != "" ||
			p.request(t, "POST", "/install", sampleCode, nil).Code == 200 || p.grant.invite != "" {
			t.Fatal("bad code did not end pairing")
		}
	}
	p := syntheticHome(t)
	p.stop()
	if p.request(t, "POST", "/install", sampleCode, nil).Code != 403 {
		t.Fatal("expired invitation accepted")
	}
}
