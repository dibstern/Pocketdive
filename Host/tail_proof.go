// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/sha256"
	"crypto/subtle"
	"math/big"
	"sync"
	"time"
)

// A QR capability is consumed once. The Mac keeps only the locally approved
// public key. Fresh, purpose-bound challenges replace bearer resume secrets.
type tailGrant struct {
	mu      sync.Mutex
	invite  string
	phone   *ecdsa.PublicKey
	tickets map[string]tailTicket
}
type tailTicket struct {
	action  string
	expires time.Time
}

func (g *tailGrant) approve(phone *ecdsa.PublicKey) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.phone = phone
	g.tickets = make(map[string]tailTicket)
}
func (g *tailGrant) issue(action string) (string, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.phone == nil || (action != "resume" && action != "close") {
		return "", false
	}
	now := time.Now()
	for id, t := range g.tickets {
		if !now.Before(t.expires) {
			delete(g.tickets, id)
		}
	}
	if len(g.tickets) >= 8 {
		return "", true
	}
	ticket := tailSecret()
	g.tickets[ticket] = tailTicket{action, now.Add(15 * time.Second)}
	return ticket, true
}

// Web Crypto signs with ECDSA P-256/SHA-256 and uses fixed-width r || s.
// The origin, protocol version and action are part of the signed message.
func (c tailConfig) proof(phone *ecdsa.PublicKey, action, ticket, sig string) bool {
	raw, err := b64.Strict().DecodeString(sig)
	if err != nil || len(sig) != 86 || len(raw) != 64 || phone == nil {
		return false
	}
	hash := sha256.Sum256([]byte("Pocketdive/1\nhttps://" + c.authority() + "\n" + action + "\n" + ticket))
	return ecdsa.Verify(phone, hash[:], new(big.Int).SetBytes(raw[:32]), new(big.Int).SetBytes(raw[32:]))
}

func (h *tailSession) bootstrap(invite, public, sig string) *ecdsa.PublicKey {
	g := &h.grant
	g.mu.Lock()
	defer g.mu.Unlock()
	if len(invite) != 43 || subtle.ConstantTimeCompare([]byte(invite), []byte(g.invite)) != 1 {
		return nil
	}
	g.invite = ""
	raw, err := b64.Strict().DecodeString(public)
	if err != nil || len(public) != 87 {
		return nil
	}
	key, err := ecdsa.ParseUncompressedPublicKey(elliptic.P256(), raw)
	if err != nil || !h.cfg.proof(key, "auth", invite, sig) {
		return nil
	}
	return key
}

func (h *tailSession) redeem(action, ticket, sig string) bool {
	g := &h.grant
	g.mu.Lock()
	defer g.mu.Unlock()
	t, ok := g.tickets[ticket]
	delete(g.tickets, ticket)
	return ok && t.action == action && time.Now().Before(t.expires) && h.cfg.proof(g.phone, action, ticket, sig)
}
