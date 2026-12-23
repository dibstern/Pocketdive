// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bufio"
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// The only simulated parts are Serve's identity headers, TLS certificate,
// display/audio devices and the local menu. No Tailscale configuration,
// production QR, real media or desktop access is involved.
func TestPrivateBrowser(t *testing.T) {
	if os.Getenv("POCKETDIVE_TEST_BROWSER") != "1" {
		t.Skip("build Web/dist-private and opt in to the loopback browser test")
	}
	t.Run("Safari", func(t *testing.T) {
		p := syntheticTail(t)
		testPrivateBrowser(t, p, p.token)
	})
	t.Run("HomeScreen", func(t *testing.T) {
		p := syntheticHome(t)
		testPrivateBrowser(t, p, p.homeCode, "--home-screen")
	})
}

func testPrivateBrowser(t *testing.T, p *mockPanel, invitation string, options ...string) {
	t.Helper()
	p.files = os.DirFS("../Web/dist-private")
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for k, v := range tailHeaders() {
			if k != "Origin" && k != "Host" {
				r.Header[k] = v
			}
		}
		p.ServeHTTP(w, r)
	}))
	srv.Listener.Close()
	ln, err := net.Listen("tcp4", "127.0.0.1:"+servePort)
	if err != nil {
		t.Fatal("test port unavailable")
	}
	srv.Listener = ln
	srv.StartTLS()
	defer srv.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 35*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "node", append([]string{"../Web/tests/private-integration.mjs"}, options...)...)
	cmd.Stdin = strings.NewReader(invitation)
	cmd.Stderr = os.Stderr
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err = cmd.Start(); err != nil {
		t.Fatal(err)
	}
	lines := bufio.NewScanner(out)
	if lines.Scan() && len(lines.Text()) == 6 {
		p.answer <- lines.Text()
		p.visible <- struct{}{}
	}
	if lines.Scan() && lines.Text() == "mute" {
		p.voice.accept("disable-voice")
	}
	if err = cmd.Wait(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-p.ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("Close did not revoke the session")
	}
}
