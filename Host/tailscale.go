// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/netip"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const servePort = "9443"

var errTail = errors.New("check Tailscale, HTTPS, the selected device and Serve port 9443")
var magicHost = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.][a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.]ts[.]net$`)

// The Mac and phone must be untagged nodes on the same account. A session
// pins the selected node ID, login and addresses in memory until it ends.
type tailConfig struct {
	Host, Login, PhoneID string
	PhoneIPs             []netip.Addr
}

func (c tailConfig) authority() string { return c.Host + ":" + servePort }

func (c tailConfig) sameDevice(other tailConfig) bool {
	return c.Host == other.Host && c.Login == other.Login && c.PhoneID == other.PhoneID &&
		slices.Equal(c.PhoneIPs, other.PhoneIPs)
}

type tailNode struct {
	ID, DNSName, OS string
	Online          bool
	UserID          uint64
	Tags            []string
	TailscaleIPs    []netip.Addr
}
type tailStatus struct {
	BackendState   string
	Self           tailNode
	Peer           map[string]tailNode
	User           map[string]struct{ LoginName string }
	CertDomains    []string
	CurrentTailnet *struct{ MagicDNSEnabled bool }
}

// Only the picker fields cross the helper pipe. Keep the login, IPs, raw
// status and details of other users' devices out of the menu's JSON.
type tailDevice struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	OS     string `json:"os"`
	Online bool   `json:"online"`
	cfg    tailConfig
}

type tailDeviceList struct {
	Host    string       `json:"host"`
	Devices []tailDevice `json:"devices"`
}

func (d tailDevice) mobile() bool {
	return strings.EqualFold(d.OS, "iOS") || strings.EqualFold(d.OS, "Android")
}

var tailIPv4 = netip.MustParsePrefix("100.64.0.0/10")
var tailIPv6 = netip.MustParsePrefix("fd7a:115c:a1e0::/48")

func (s tailStatus) devices() (tailDeviceList, error) {
	host := strings.TrimSuffix(s.Self.DNSName, ".")
	login := s.User[strconv.FormatUint(s.Self.UserID, 10)].LoginName
	if s.BackendState != "Running" {
		return tailDeviceList{}, errors.New("Connect Tailscale on this Mac, then refresh the device list.")
	}
	if s.Self.UserID == 0 || len(s.Self.Tags) != 0 || login == "" {
		return tailDeviceList{}, errors.New("Sign in to Tailscale on an untagged Mac with the same account as your phone.")
	}
	if (s.CurrentTailnet != nil && !s.CurrentTailnet.MagicDNSEnabled) || !magicHost.MatchString(host) || !slices.Contains(s.CertDomains, host) {
		return tailDeviceList{}, errors.New("Enable MagicDNS and HTTPS certificates in Tailscale DNS settings, then refresh.")
	}
	list := tailDeviceList{Host: host, Devices: []tailDevice{}}
	_, suffix, _ := strings.Cut(host, ".")
	seen := make(map[string]bool)
	for _, p := range s.Peer {
		dns := strings.TrimSuffix(p.DNSName, ".")
		short, tail, _ := strings.Cut(dns, ".")
		if !magicHost.MatchString(dns) || tail != suffix || dns == host || p.ID == "" || p.ID == s.Self.ID ||
			p.UserID != s.Self.UserID || len(p.Tags) != 0 || len(p.TailscaleIPs) == 0 {
			continue
		}
		if slices.ContainsFunc(p.TailscaleIPs, func(ip netip.Addr) bool {
			return !tailIPv4.Contains(ip) && !tailIPv6.Contains(ip)
		}) {
			continue
		}
		if seen[p.ID] {
			return tailDeviceList{}, errors.New("Tailscale returned duplicate device IDs. Reconnect Tailscale and refresh.")
		}
		seen[p.ID] = true
		ips := slices.Clone(p.TailscaleIPs)
		slices.SortFunc(ips, netip.Addr.Compare)
		list.Devices = append(list.Devices, tailDevice{
			ID: p.ID, Name: short, OS: p.OS, Online: p.Online,
			cfg: tailConfig{Host: host, Login: login, PhoneID: p.ID, PhoneIPs: ips},
		})
	}
	// Keep sleeping phones selectable. Online status is a hint, never an
	// authorization decision. MagicDNS names identify devices in the UI only.
	slices.SortFunc(list.Devices, func(a, b tailDevice) int {
		if a.Online != b.Online {
			if a.Online {
				return -1
			}
			return 1
		}
		if a.mobile() != b.mobile() {
			if a.mobile() {
				return -1
			}
			return 1
		}
		return strings.Compare(a.Name, b.Name)
	})
	return list, nil
}

func (list tailDeviceList) selectPhone(phoneID, expectedHost string) (tailConfig, error) {
	if expectedHost == list.Host && expectedHost != "" && phoneID != "" {
		for _, d := range list.Devices {
			if d.ID == phoneID {
				return d.cfg, nil
			}
		}
	}
	return tailConfig{}, errTail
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

func readTailDevices(ctx context.Context) (tailDeviceList, error) {
	var status tailStatus
	if tailJSON(ctx, &status, "status", "--json") != nil {
		return tailDeviceList{}, errors.New("Install or open Tailscale on this Mac, connect, then refresh the device list.")
	}
	return status.devices()
}

func selectedTail(ctx context.Context, phoneID, expectedHost string) (tailConfig, error) {
	list, err := readTailDevices(ctx)
	if err != nil {
		return tailConfig{}, err
	}
	return list.selectPhone(phoneID, expectedHost)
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
