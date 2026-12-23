# Private phone sessions

[Setup and controls](README.md) · [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) · [T3 Code’s authentication design](https://github.com/pingdotgg/t3code/blob/main/docs/internals/04_environment-auth.md)

## Trust boundaries

On opening the setup menu or choosing **Refresh**, the bundled helper reads local `tailscale status --json`. The picker shows the MagicDNS name, operating system and online status of visible, untagged peers owned by the same user. Discovery requires neither a Tailscale API key nor a network listener. No device is preapproved. A sleeping device can still be selected.

Each session starts with an explicit choice. The menu passes the chosen node’s stable ID, the expected Mac DNS name, exactly one display ID and the chosen audio and camera permissions to the helper. The helper checks local Tailscale status again, pins the login and addresses in memory, listens on a fresh IPv4 loopback port and starts foreground HTTPS Serve on port 9443. It verifies the proxy configuration before sending the QR through the private parent pipe. A mismatched host, missing device, ineligible account or occupied Serve port prevents startup. It rechecks identity and addresses at pairing and reconnection. Reusing a phone’s name cannot transfer its pairing. No global Serve reset or policy edit runs.

Every HTTP request must come over loopback with the expected hostname, forwarded HTTPS scheme, host, phone IP and Tailscale login. The helper rejects Funnel traffic. State changes and WebSocket upgrades require the exact HTTPS origin. Static content comes from a small set of bundled assets with a restrictive content security policy. Screen images, audio and camera chunks share a single WebSocket over the same HTTPS service. This avoids separate WebRTC routes, public signalling and application STUN or TURN servers. TCP packet loss can delay other media on a slow link.

Tailscale terminates HTTPS on the Mac. Its network may use encrypted relays. Other processes on the Mac can imitate loopback headers, so local approval and proof of possession remain necessary. The Mac, phone, Tailscale installation, browser, build dependencies and code served from this origin must be trusted. Never reuse this origin for unrelated sites. A compromised browser tab or same-origin script could use the signing key while the session is active. Pocketdive intentionally makes no recordings. Skydive, other applications and the operating system have their own behaviour and data policies.

## Pair once, reconnect with short-lived proofs

The design borrows the separation of pairing, authenticated sessions and single-use connection credentials from T3 Code. This is a Pocketdive protocol and does not implement OAuth or DPoP.

1. The Mac creates a 256-bit invitation and puts it only in the QR URL fragment. The phone removes the fragment from the address bar, creates a fresh non-exportable Web Crypto P-256 private key in memory and sends the invitation, public point and signature in the first encrypted WebSocket message. The invitation can be used once within a two-minute handshake.
2. The Mac issues a six-digit challenge to that phone. It accepts a single local answer for up to 60 seconds and requires an acknowledgement that the menu actually closed before granting access. The Mac retains the approved public key in memory. A local pipe closure revokes the grant. The phone stores no reusable bearer token, cookie or key in persistent browser storage.
3. After a network interruption, the same tab requests a fresh challenge from `POST /ticket`. The challenge is a 256-bit nonce valid for 15 seconds and one redemption attempt. Its signature covers the protocol version, HTTPS origin, action and challenge. The helper accepts one live connection, verifies the proof and rechecks the Tailscale device selection. A valid proof cannot add displays, enable camera or reverse a Mac voice revocation.
4. **Close** sends an authenticated socket message. A separate signed `close` challenge allows best-effort revocation over HTTPS during reconnection. Each challenge is specific to its action. Offline Close drops the local key but might leave the Mac waiting. The Mac’s **End session** is authoritative even during an outage.

An idle network connection is dropped after roughly 20 seconds without control traffic. A microphone stall mutes audio after roughly two seconds. Neither timeout expires the pairing. A healthy session can continue indefinitely. While sharing or waiting for the paired tab, the menu asks macOS to prevent idle system sleep. It never unlocks the Mac.

## Verification

Run these checks from this checkout. The browser tests use fake devices. The integration test maps a synthetic hostname to a loopback TLS listener on port 9443. It simulates the Serve headers and local menu and uses the real production phone bundle, Web Crypto, WebSocket handler, audio worklet and synthetic display. It does not use your tailnet.

```sh
(cd Web && npm ci --ignore-scripts && npm run build && npm run build:private)
(cd Web && npx --no-install playwright install chromium && npm run test:private)
(cd Host && POCKETDIVE_TEST_BROWSER=1 go test -race -count=1 ./... && go vet ./...)
python3 -m unittest discover -s scripts
bash setup-mac.sh
```

The final step requires an Apple silicon Mac. To use an existing test Chromium, set `CHROMIUM_PATH` to the browser binary for both browser tests. Leave port 9443 free for the integration test. Keep live QR codes, keys and device details out of test logs.

Before relying on a real session, check the following with a non-sensitive display.

- Check the names and online status against Tailscale. Confirm only the selected device can load the page. End the session, choose a different device and confirm the original phone no longer has access. Check that a wrong code, a dismissed prompt and a reused QR cannot grant access.
- Verify the one chosen display, the visible menu status, the camera opt-in, microphone level, mute and restoration of the previous Mac input. Verify voice stays blocked after **Turn off voice for this session**, including across Wi-Fi to mobile data handoff.
- Test a long interruption and return to the same tab. Confirm camera and mic remain off, even with existing browser permissions. Try ending on both devices, during an outage and by locking the Mac. Check the old tab cannot rejoin a new pairing and the temporary Serve route disappears.
- Verify reopening creates a new code and resets the access choices. Confirm the public website, native R1 pairing and browser voice bridge are absent from the menu. The upstream standalone tools and web build in this repository remain separate development targets with different security properties.
