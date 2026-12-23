// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/json"
	"net/netip"
	"strings"
	"testing"
)

func pickerStatus(t *testing.T) tailStatus {
	t.Helper()
	var s tailStatus
	if err := json.Unmarshal([]byte(`{
 "BackendState":"Running","Self":{"ID":"mac-1","UserID":7,"DNSName":"mac.example.ts.net."},
 "CurrentTailnet":{"MagicDNSEnabled":true}, "CertDomains":["mac.example.ts.net"],
 "User":{"7":{"LoginName":"example@example.org","DisplayName":"Example Person"}},
 "Peer":{
 "p1":{"ID":"phone-1","UserID":7,"DNSName":"phone.example.ts.net.","OS":"iOS","Online":true,"HostName":"Private device name","TailscaleIPs":["100.80.1.2","fd7a:115c:a1e0::2"]},
 "p2":{"ID":"phone-2","UserID":8,"DNSName":"friend.example.ts.net.","TailscaleIPs":["100.80.1.3"]},
 "p3":{"ID":"phone-3","UserID":7,"DNSName":"tagged.example.ts.net.","Tags":["tag:server"],"TailscaleIPs":["100.80.1.4"]},
 "p4":{"ID":"phone-4","UserID":7,"DNSName":"lan.example.ts.net.","TailscaleIPs":["100.80.1.5","192.168.0.5"]},
 "p5":{"ID":"phone-5","UserID":7,"DNSName":"other.tailnet.ts.net.","TailscaleIPs":["100.80.1.6"]},
 "p6":{"ID":"phone-6","UserID":7,"DNSName":"other.example.ts.net."},
 "p7":{"UserID":7,"DNSName":"unknown.example.ts.net.","TailscaleIPs":["100.80.1.7"]},
 "p8":{"ID":"mac-1","UserID":7,"DNSName":"othermac.example.ts.net.","TailscaleIPs":["100.80.1.8"]},
 "p9":{"ID":"phone-9","UserID":7,"DNSName":"mobile.example.ts.net.","OS":"Android","Online":false,"TailscaleIPs":["100.80.1.9"]},
 "p10":{"ID":"laptop-1","UserID":7,"DNSName":"laptop.example.ts.net.","OS":"macOS","Online":true,"TailscaleIPs":["100.80.1.10"]},
 "p11":{"ID":"phone-11","UserID":7,"DNSName":"another.example.ts.net.","OS":"iOS","Online":true,"TailscaleIPs":["fd7a:115c:a1e0::11"]}
 }}`), &s); err != nil {
		t.Fatal(err)
	}
	return s
}

func TestDeviceList(t *testing.T) {
	status := pickerStatus(t)
	list, err := status.devices()
	if err != nil {
		t.Fatal(err)
	}
	// Check exact JSON for the Mac picker, including ordering and omission
	// of addresses, account information, and unrelated peers.
	want := `{"host":"mac.example.ts.net","devices":[{"id":"phone-11","name":"another","os":"iOS","online":true},{"id":"phone-1","name":"phone","os":"iOS","online":true},{"id":"laptop-1","name":"laptop","os":"macOS","online":true},{"id":"phone-9","name":"mobile","os":"Android","online":false}]}`
	if data, err := json.Marshal(list); err != nil || string(data) != want {
		t.Fatal("invalid, unsorted, or overly broad device list")
	}
	if _, err := list.selectPhone("phone-9", sampleTail.Host); err != nil {
		t.Fatal("offline phone must remain selectable")
	}
	status.Peer = nil
	list, err = status.devices()
	if err != nil {
		t.Fatal(err)
	}
	if data, err := json.Marshal(list); err != nil || string(data) != `{"host":"mac.example.ts.net","devices":[]}` {
		t.Fatal("empty device list must be an array")
	}
}

func TestSelectPhone(t *testing.T) {
	status := pickerStatus(t)
	list, err := status.devices()
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := list.selectPhone(sampleTail.PhoneID, sampleTail.Host)
	if err != nil || !sampleTail.sameDevice(cfg) {
		t.Fatal("selection failed")
	}
	for _, id := range []string{"", "phone", "phone.example.ts.net", "100.80.1.2", "fd7a:115c:a1e0::2", "PHONE-1", "phone-2", "phone-3", "phone-4", "phone-5", "phone-6", "mac-1"} {
		if _, err := list.selectPhone(id, sampleTail.Host); err == nil {
			t.Error("accepted unapproved ID or name instead of ID")
		}
	}
	for _, host := range []string{"", "mac", "mac.example.ts.net.", "mac.example.ts.net:9443", "other.example.ts.net", "mac.example.ts.net.evil"} {
		if _, err := list.selectPhone(sampleTail.PhoneID, host); err == nil {
			t.Error("accepted unexpected Mac host")
		}
	}
}

func TestPinnedDevice(t *testing.T) {
	status := pickerStatus(t)
	peer := status.Peer["p1"]
	peer.DNSName = "renamed.example.ts.net."
	peer.TailscaleIPs[0], peer.TailscaleIPs[1] = peer.TailscaleIPs[1], peer.TailscaleIPs[0]
	status.Peer["p1"] = peer
	list, err := status.devices()
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := list.selectPhone(sampleTail.PhoneID, sampleTail.Host)
	if err != nil || !sampleTail.sameDevice(cfg) {
		t.Fatal("name and IP order should not affect stable identity")
	}
	peer.TailscaleIPs[0] = netip.MustParseAddr("fd7a:115c:a1e0::99")
	status.Peer["p1"] = peer
	updated, err := status.devices()
	if err != nil {
		t.Fatal(err)
	}
	other, err := updated.selectPhone(cfg.PhoneID, cfg.Host)
	if err != nil || cfg.sameDevice(other) {
		t.Fatal("changed IP set should require a new pairing")
	}
	peer.ID = "replacement"
	peer.DNSName = "phone.example.ts.net."
	peer.TailscaleIPs = sampleTail.PhoneIPs
	status.Peer["p1"] = peer
	updated, err = status.devices()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := updated.selectPhone(cfg.PhoneID, cfg.Host); err == nil {
		t.Fatal("reused phone name and IPs must not grant access to a new node")
	}
	other = cfg
	other.Login = "other@example.org"
	if cfg.sameDevice(other) {
		t.Fatal("account changed during session")
	}
}

func TestDeviceListErrors(t *testing.T) {
	for _, mutate := range []func(*tailStatus){
		func(s *tailStatus) { s.BackendState = "NeedsLogin" },
		func(s *tailStatus) { s.Self.Tags = []string{"tag:server"} },
		func(s *tailStatus) { s.Self.UserID = 0 },
		func(s *tailStatus) { s.User = nil },
		func(s *tailStatus) { s.CurrentTailnet.MagicDNSEnabled = false },
		func(s *tailStatus) { s.CertDomains = nil },
		func(s *tailStatus) { s.Peer["duplicate"] = s.Peer["p1"] },
	} {
		status := pickerStatus(t)
		mutate(&status)
		if _, err := status.devices(); err == nil || !strings.Contains(err.Error(), "Tailscale") ||
			strings.Contains(err.Error(), sampleTail.Login) || strings.Contains(err.Error(), sampleTail.Host) {
			t.Error("expected a user-facing error without personal details")
		}
	}
	for _, host := range []string{"mac.example.ts.net.evil", "localhost", "user@mac.example.ts.net", "mac.example.ts.net/path"} {
		status := pickerStatus(t)
		status.Self.DNSName = host
		status.CertDomains = []string{host}
		if _, err := status.devices(); err == nil {
			t.Error("accepted invalid host")
		}
	}
}
