# Private phone sessions

[Setup and controls](README.md) · [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) · [T3 Code’s authentication design](https://github.com/pingdotgg/t3code/blob/main/docs/internals/04_environment-auth.md)

## Trust boundaries

On opening the setup menu or choosing **Refresh**, the bundled helper reads local `tailscale status --json`. The picker shows the MagicDNS name, operating system and online status of visible, untagged peers owned by the same user. Discovery requires neither a Tailscale API key nor a network listener. No device is preapproved. A sleeping device can still be selected.

Each session starts with an explicit choice. The menu passes the chosen node’s stable ID, the expected Mac DNS name, exactly one display ID and the chosen audio and camera permissions to the helper. The helper checks local Tailscale status again, pins the login and addresses in memory, listens on a fresh IPv4 loopback port and starts foreground HTTPS Serve on port 9443. It verifies the proxy configuration before sending the QR through the private parent pipe. A mismatched host, missing device, ineligible account or occupied Serve port prevents startup. It rechecks identity and addresses at pairing and reconnection. Reusing a phone’s name cannot transfer its pairing. No global Serve reset or policy edit runs.

Every HTTP request must come over loopback with the expected hostname, forwarded HTTPS scheme, host, phone IP and Tailscale login. The helper rejects Funnel traffic. State changes and WebSocket upgrades require the exact HTTPS origin. Static content comes from a small set of bundled assets with a restrictive content security policy. Screen images, audio and camera chunks share a single WebSocket over the same HTTPS service. This avoids separate WebRTC routes, public signalling and application STUN or TURN servers. TCP packet loss can delay other media on a slow link.

Tailscale terminates HTTPS on the Mac. Its network may use encrypted relays. Other processes on the Mac can imitate loopback headers, so local approval and proof of possession remain necessary. The Mac, phone, Tailscale installation, browser, build dependencies and code served from this origin must be trusted. Never reuse this origin for unrelated sites. A compromised browser tab or same-origin script could use the signing key while the session is active. Pocketdive intentionally makes no recordings. Skydive, other applications and the operating system have their own behaviour and data policies.

## Sharp zoom

The phone initially receives a JPEG overview capped at 1,280 pixels wide. Only an approved private session advertising detail support accepts a region request. Once gestures settle, the client maps the visible image back to the selected display. Coordinates are fractions of this display, independent of the position of other monitors. The Mac checks the bounds and captures a new rectangle in display points with ScreenCaptureKit at up to the display’s pixel density. The detail image is capped at 2,560 pixels wide, 3.5 million pixels and 2 MiB per frame. Elapsed network and capture time affect how soon fine text resolves. Zoom past the source resolution cannot reveal extra detail.

The same request loop handles the overview and the crop. A sequence number prevents old responses from replacing a newer crop. Resetting zoom or changing orientation drops the overlay. No pointer event, keystroke or absolute desktop position is sent to the Mac.

## Updating the Mac

Checking for updates contacts the GitHub Releases API. Installing checks the archive hash and runs [GitHub’s attestation verifier](https://cli.github.com/manual/gh_attestation_verify) against this repository, the tested commit, the Tailscale build workflow and its branch. Self-hosted runners are rejected. The app checks archive contents before extraction, verifies both code signatures, and swaps app folders only after validation. If the new process cannot launch it attempts to swap back. An update never authorises a sharing session.

An attestation identifies the origin of a build. Anyone who can change this fork’s trusted branch and workflow could change what gets built. Protect the GitHub account and review releases before installation. Local signing is optional. It uses a selected Apple Development certificate on this Mac. It does not notarise this build or give anyone the right to redistribute a personally signed copy.

## Pair once, reconnect with short-lived proofs

The design borrows the separation of pairing, authenticated sessions and single-use connection credentials from T3 Code. This is a Pocketdive protocol and does not implement OAuth or DPoP.

1. In Browser / iOS mode the Mac creates a 256-bit invitation and puts it only in the QR URL fragment. In Home Screen mode a separate one-use exchange below issues the same kind of invitation. Safari removes the fragment from the address bar and creates a fresh non-exportable Web Crypto P-256 private key in memory. The iPhone app reads the fragment in its native scanner and creates a Secure Enclave key. All three clients send the invitation, public point and signature in the first encrypted WebSocket message. The invitation can be used once within a two-minute handshake.
2. The Mac issues a six-digit challenge to that phone. It accepts a single local answer for up to 60 seconds and requires an acknowledgement that the menu actually closed before granting access. The Mac retains the approved public key in memory. A local pipe closure revokes the grant. No client saves a reusable bearer token or pairing code. Only the installed Home Screen viewer uses persistent web storage.
3. After a network interruption or when returning, the app or the same browser tab requests a fresh challenge from `POST /ticket`. The challenge is a 256-bit nonce valid for 15 seconds and one redemption attempt. Its signature covers the protocol version, HTTPS origin, action and challenge. The helper accepts one live connection, verifies the proof and rechecks the Tailscale device selection. A valid proof cannot add displays, enable camera or reverse a Mac voice revocation.
4. **Close** in the browser and **Help → End pairing** in either installed app send an authenticated socket message. In the browser a separate signed `close` challenge allows best-effort revocation over HTTPS during reconnection. Each challenge is specific to its action. Offline Close drops the local key but might leave the Mac waiting. The Mac’s **End session** is authoritative even during an outage.

An idle network connection is dropped after roughly 20 seconds without control traffic. A microphone stall mutes audio after roughly two seconds. Neither timeout expires the pairing. A healthy session can continue indefinitely. While sharing or waiting for the paired phone, the menu asks macOS to prevent idle system sleep. It never unlocks the Mac.

## Home Screen app

The Mac enables the stable `/app` address and its manifest and icon only when you choose Home Screen. The address contains no credentials. In Safari the page shows installation instructions. In a standalone window it offers to pair or reconnect. Display mode is a user interface choice. Security depends on the host checks, codes and keys.

A cryptographically random eight-digit code appears only in the Mac menu. The selected phone submits it once over same-origin HTTPS to `POST /install`. An incorrect submission ends the attempt. A successful response carries a fresh 256-bit invitation to the WebSocket handshake. The separate six-digit confirmation on the Mac is still required. The two-minute deadline covers both steps.

Only after approval does the installed web app save its non-exportable Web Crypto P-256 signing key in IndexedDB. iOS can clear this data and require another pairing. The key lacks the native app’s Secure Enclave protection. Trust the Mac and all code served from this exact origin. A malicious script there could use the stored key to sign a challenge while the Mac still accepts that pairing. No service worker caches a copy of the viewer. The icon requires a live Mac and Tailscale. The Mac can revoke the key even if it remains stored on an offline phone.

Leaving the web app drops the media tracks and socket. Reopening signs a new challenge. **Disconnect** keeps the key. **Help → End pairing** requests revocation and removes the local key. During an outage, choose **End session** on the Mac as well. A fresh Mac pairing discards the stale key when no approved session exists.

## Native iPhone app

The native scanner accepts only a canonical HTTPS invitation for one Mac under `.ts.net` on port 9443. Confirm the Mac’s displayed address before proceeding. The fresh, nonpersistent WebKit view loads only the root page over system-trusted TLS. It rejects redirects, new windows, other origins, frames and unexpected documents. A response header identifies the supported viewer version. The header is a compatibility check. Authentication relies on TLS, Tailscale device checks, local approval and challenge signatures.

The native bridge checks the exact origin and main frame before each request. The viewer receives a one-time enrollment command and can request only protocol-specific resume signatures. After welcome, a passcode-protected device-only Keychain entry stores the origin and an opaque Secure Enclave key representation. A local marker excluded from backups ties the record to this installation. The private key never enters JavaScript. An unlocked paired phone can reconnect without an additional biometric prompt. A malicious script served by the approved Mac could still use this bridge while the app is open.

Backgrounding a live viewer closes the socket without sending the permanent end command. No background modes are enabled. The app masks sensitive content when inactive, removes the viewer in the background, and restores the device key on return. Reopening uses a fresh challenge, never the six digits. A locked or sleeping Mac loses its in-memory grant. If the phone cannot reach the old host it cannot tell a revoked grant from a network outage. Use **Forget pairing** to remove the local key, and **End session** on the Mac to cancel any remaining grant.

## Verification

Run these checks from this checkout. The browser tests use fake devices. The integration test maps a synthetic hostname to a loopback TLS listener on port 9443. It simulates the Serve headers and local menu and uses the real production phone bundle, Web Crypto, WebSocket handler, audio worklet and synthetic display. It does not use your tailnet.

```sh
(cd Web && npm ci --ignore-scripts && npm run build && npm run build:private)
(cd Web && npx --no-install playwright install chromium webkit && npm run test:private && node tests/private-ios.mjs && node tests/private-home.mjs && node tests/private-home.mjs --webkit)
(cd Host && POCKETDIVE_TEST_BROWSER=1 go test -race -count=1 ./... && go vet ./...)
python3 -m unittest discover -s scripts
bash setup-mac.sh
```

The final step requires an Apple silicon Mac. The [Apple workflow](.github/workflows/tailscale-mac.yml) separately builds the device target and exercises the app on an iPhone simulator. A software key in the simulator tests the signature format, restore and revocation. The native viewer test uses a simulated WebKit bridge. The Home Screen tests simulate standalone mode in Chromium and WebKit. Only a physical phone can verify the Secure Enclave, Keychain, real media prompts, scanner, Home Screen installation and iOS suspension. To use an existing test Chromium, set `CHROMIUM_PATH` to the browser binary for both browser tests. Leave port 9443 free for the integration test. Keep live QR codes, keys and device details out of test logs.

Before relying on a real session, check the following with a non-sensitive display.

- Check the names and online status against Tailscale. Confirm only the selected device can load the page. End the session, choose a different device and confirm the original phone no longer has access. Check that a wrong code, a dismissed prompt and a reused QR cannot grant access.
- Verify the one chosen display, the visible menu status, the camera opt-in, microphone level, mute and restoration of the previous Mac input. Verify voice stays blocked after **Turn off voice for this session**, including across Wi-Fi to mobile data handoff.
- Test a long interruption and return to the same tab. Confirm camera and mic remain off, even with existing browser permissions. Try ending on both devices, during an outage and by locking the Mac. Check the old tab cannot rejoin a new pairing and the temporary Serve route disappears.
- Verify reopening creates a new code and resets the access choices. Confirm the public website, native R1 pairing and browser voice bridge are absent from the menu. The upstream standalone tools and web build in this repository remain separate development targets with different security properties.
