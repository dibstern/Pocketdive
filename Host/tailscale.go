// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const servePort = "9443"

var errTail = errors.New("check Tailscale, HTTPS, the configured phone and Serve port 9443")
var magicHost = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.][a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.]ts[.]net$`)

// The Mac and phone must be user-owned nodes on the same account. Pin the
// stable node ID as well as addresses, so reassignment requires local setup.
type tailConfig struct {
	Host     string       `json:"host"`
	Login    string       `json:"login"`
	PhoneID  string       `json:"phoneID"`
	PhoneIPs []netip.Addr `json:"phoneIPs"`
}

func (c tailConfig) authority() string { return c.Host + ":" + servePort }

type tailNode struct {
	ID, DNSName  string
	UserID       uint64
	Tags         []string
	TailscaleIPs []netip.Addr
}
type tailStatus struct {
	BackendState string
	Self         tailNode
	Peer         map[string]tailNode
	User         map[string]struct{ LoginName string }
	CertDomains  []string
}

func (s tailStatus) config(phone string) (tailConfig, error) {
	host := strings.TrimSuffix(s.Self.DNSName, ".")
	login := s.User[strconv.FormatUint(s.Self.UserID, 10)].LoginName
	if s.BackendState != "Running" || !magicHost.MatchString(host) || s.Self.UserID == 0 || len(s.Self.Tags) != 0 || login == "" || !slices.Contains(s.CertDomains, host) {
		return tailConfig{}, errors.New("connect an untagged Mac and enable MagicDNS and HTTPS certificates in Tailscale")
	}
	_, suffix, _ := strings.Cut(host, ".")
	var cfg tailConfig
	for _, p := range s.Peer {
		dns := strings.TrimSuffix(p.DNSName, ".")
		short, tail, ok := strings.Cut(dns, ".")
		if !ok || tail != suffix || phone == "" || (phone != short && phone != dns && !slices.ContainsFunc(p.TailscaleIPs, func(ip netip.Addr) bool { return ip.String() == phone })) {
			continue
		}
		if cfg.PhoneID != "" || p.ID == "" || p.UserID != s.Self.UserID || len(p.Tags) != 0 || len(p.TailscaleIPs) == 0 {
			return tailConfig{}, errTail
		}
		for _, ip := range p.TailscaleIPs {
			if !netip.MustParsePrefix("100.64.0.0/10").Contains(ip) && !netip.MustParsePrefix("fd7a:115c:a1e0::/48").Contains(ip) {
				return tailConfig{}, errTail
			}
		}
		cfg = tailConfig{host, login, p.ID, p.TailscaleIPs}
	}
	if cfg.PhoneID == "" {
		return cfg, errors.New("choose the MagicDNS name or Tailscale IP of a visible phone owned by this account")
	}
	return cfg, nil
}

// The menu has a limited PATH. Never resolve executables relative to the
// checkout, or accept commands from the per-user configuration.
func tailCommand(ctx context.Context, args ...string) *exec.Cmd {
	path := "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
	for _, candidate := range []string{path, "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"} {
		if info, err := os.Stat(candidate); err == nil && info.Mode().IsRegular() {
			path = candidate
			break
		}
	}
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Env = append(os.Environ(), "TAILSCALE_BE_CLI=1")
	return cmd
}
func tailJSON(ctx context.Context, out any, args ...string) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	data, err := tailCommand(ctx, args...).Output()
	if err != nil || json.Unmarshal(data, out) != nil {
		return errTail
	}
	return nil
}
func tailPath() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "Pocketdive", "tailscale.json"), nil
}

// This explicit setup command is the only writer. Building and testing
// don't start Serve, modify tailnet policy or change the selected phone.
func configurePhone(name string) error {
	var status tailStatus
	if err := tailJSON(context.Background(), &status, "status", "--json"); err != nil {
		return err
	}
	cfg, err := status.config(name)
	if err != nil {
		return err
	}
	path, err := tailPath()
	if err != nil {
		return err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(path), ".phone-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	err = json.NewEncoder(file).Encode(cfg)
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(file.Name(), path); err != nil {
		return err
	}
	fmt.Println("Phone selected. Open Pocketdive to start a private session.")
	return nil
}
func configuredTail(ctx context.Context) (tailConfig, error) {
	path, err := tailPath()
	if err != nil {
		return tailConfig{}, err
	}
	var saved tailConfig
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &saved) != nil || len(saved.PhoneIPs) == 0 {
		return tailConfig{}, errTail
	}
	var status tailStatus
	if tailJSON(ctx, &status, "status", "--json") != nil {
		return tailConfig{}, errTail
	}
	current, err := status.config(saved.PhoneIPs[0].String())
	if err != nil || current.Host != saved.Host || current.PhoneID != saved.PhoneID || current.Login != saved.Login || len(current.PhoneIPs) != len(saved.PhoneIPs) {
		return tailConfig{}, errTail
	}
	for _, ip := range current.PhoneIPs {
		if !slices.Contains(saved.PhoneIPs, ip) {
			return tailConfig{}, errTail
		}
	}
	return current, nil
}

type serveConfig struct {
	TCP map[string]struct{ HTTPS bool }
	Web map[string]struct {
		Handlers map[string]struct{ Proxy string }
	}
	AllowFunnel map[string]bool
	Foreground  map[string]serveConfig
}

func (s serveConfig) occupied() bool {
	if _, ok := s.TCP[servePort]; ok {
		return true
	}
	for host := range s.Web {
		if strings.HasSuffix(host, ":"+servePort) {
			return true
		}
	}
	for host, on := range s.AllowFunnel {
		if on && strings.HasSuffix(host, ":"+servePort) {
			return true
		}
	}
	for _, f := range s.Foreground {
		if f.occupied() {
			return true
		}
	}
	return false
}

func (s serveConfig) ready(authority, target string) bool {
	fg := s.Foreground
	s.Foreground = nil
	if s.occupied() {
		return false
	}
	found := false
	for _, f := range fg {
		if !f.occupied() {
			continue
		}
		handlers := f.Web[authority].Handlers
		if found || !f.TCP[servePort].HTTPS || f.AllowFunnel[authority] || len(handlers) != 1 || handlers["/"].Proxy != target {
			return false
		}
		found = true
	}
	return found
}

// Use foreground Serve on a fresh loopback socket for this helper only.
// Check for an existing mapping and verify the actual HTTPS proxy before
// emitting a QR. Never reset unrelated routes or enable Funnel.
func startServe(ctx context.Context, cancel context.CancelFunc, cfg tailConfig, target string) (func(), error) {
	var initial serveConfig
	if tailJSON(ctx, &initial, "serve", "status", "--json") != nil || initial.occupied() {
		return nil, errTail
	}
	// Keep the proxy up while the socket sends its final "ended" notice.
	serveCtx, terminate := context.WithCancel(context.WithoutCancel(ctx))
	cmd := tailCommand(serveCtx, "serve", "--https="+servePort, target)
	if cmd.Start() != nil {
		terminate()
		return nil, errTail
	}
	done := make(chan struct{})
	go func() { _ = cmd.Wait(); cancel(); close(done) }()
	stop := func() { terminate(); <-done }
	wait, end := context.WithTimeout(ctx, 12*time.Second)
	defer end()
	for {
		select {
		case <-wait.Done():
			stop()
			return nil, errTail
		case <-time.After(200 * time.Millisecond):
			var status serveConfig
			if tailJSON(wait, &status, "serve", "status", "--json") == nil && status.ready(cfg.authority(), target) {
				return stop, nil
			}
		}
	}
}
