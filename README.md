# Pocketdive for Tailscale

Use your phone to view one Mac display and talk to Skydive. The Mac serves the phone app, handles pairing and carries the display, microphone and optional camera over a private Tailscale connection. You don’t need a web deployment, router forwarding or a TURN account.

The Mac menu in this fork uses **Tailscale Serve only**. Build from this checkout. The upstream download and public website use a different connection model. The original standalone clients in the source tree are separate from the menu.

## Set up once

1. Use an Apple silicon Mac with macOS 14 or later, Apple’s Command Line Tools, Go 1.26.12 or newer and Node.js 24 with npm. Install [Tailscale](https://tailscale.com/download) on your Mac and phone. Sign both in with the same user account. Keep both devices untagged.
2. Enable [MagicDNS](https://tailscale.com/docs/features/magicdns) and [HTTPS certificates](https://tailscale.com/docs/how-to/set-up-https-certificates) in the tailnet. Certificate transparency logs disclose the Mac’s DNS name. Choose a neutral device name before enabling HTTPS if this matters to you.
3. Check the phone can reach the Mac on **TCP 9443** in your tailnet policy. Restrict that port to your phone where possible. Tailscale grants are additive, so review broad existing grants too. Leave port 9443 free on this Mac. Pocketdive manages a [foreground Serve proxy](https://tailscale.com/docs/features/tailscale-serve) during pairing and sharing. Never enable Funnel or expose a local helper port.
4. Find your phone’s Tailscale IPv4 address or MagicDNS name in the Tailscale app. Replace `YOUR_PHONE_NAME` below. The setup command records your choice locally. No Tailscale auth key is needed.

```sh
git clone --branch tailscale-private --single-branch https://github.com/dibstern/Pocketdive.git
cd Pocketdive
(cd Host && go run . -configure-phone YOUR_PHONE_NAME)
bash setup-mac.sh
```

Alternatively, run `bash Start-Mac.command` from the checkout to enter the phone name interactively and build in one step.

The build runs host tests and verifies dependencies. It builds the phone client from the npm lockfile and signs the local files into the app. It downloads the pinned BlackHole installer for license and signature checks. Installing it requires a separate decision in the app. The build never starts a real session or changes permissions.

After the self-test passes, move **Pocketdive.app** from the printed release folder to Applications. Quit any older version first. Keep Gatekeeper enabled. Local builds are ad hoc signed by default, so macOS may require fresh permission after a rebuild.

## Connect and disconnect

1. Click the parachute in the Mac menu bar. Grant **Screen Recording**. Select the single display you want the phone to see. Keep passwords, notifications and confidential windows off that display.
2. **Allow phone microphone** and **Sync Skydive’s mic** start on. Voice uses BlackHole 2ch. If prompted, review the terms, install the driver and restart. Sync also requires Skydive and Accessibility. To skip voice setup, switch off **Allow phone microphone**. The camera starts blocked unless you enable **Allow phone camera**.
3. Select **Show pairing code** and scan it in person. Check the phone is opening your Mac’s HTTPS name ending in `.ts.net:9443`. The invitation expires within two minutes. Type the six digits from your phone into the Mac menu and click **Connect my phone**. You have one attempt and up to one minute within that window. Dismissing the menu cancels an unfinished pairing.
4. Tap **Connect with mic on** and allow microphone access, or **Stay muted**. The phone must explicitly start capture. With sync enabled, wait for Skydive to indicate it is listening. A spoken instruction can act through your signed-in accounts. Other Mac apps using the same input may hear the phone.

| What you want | Control |
| --- | --- |
| Temporarily mute or resume | Tap **Mute** or **Unmute** on your phone. **Stop listening** can retry the Skydive mute check. |
| Block phone audio for the rest of this pairing | Choose **Turn off voice for this session** on the Mac. Viewing continues. Only a new pairing can grant voice again. |
| Show the phone camera | Allow it on the Mac before pairing, then tap **Camera** on the phone. Tap again to stop. |
| End access | Choose **End session** on the Mac or **Close** on the connected phone. If the phone is offline, end it on the Mac. |
| Start fresh | Click **Review access** or reopen the menu, check the display and permissions, then select **Show pairing code**. Each new pairing defaults to voice enabled and camera blocked. |

**An approved pairing has no time limit.** Keep the same phone tab open. If the connection drops, capture pauses and the tab can reconnect. Microphone and camera stay off after interruption. A reload, closed tab or discarded browser page loses the in-memory key. End any waiting session on the Mac and scan again. Locking the Mac, switching Mac users, sleep, quitting or losing the selected display revokes the session.

Mute stops the phone audio path. It cannot undo an action already taken by Skydive. Check the Mac’s input and Skydive’s microphone after stopping, especially if the phone reports an uncertain mute.

## Troubleshooting

- If the QR never appears, check that both devices are visible in Tailscale and that HTTPS is enabled. The helper looks for the standard Mac app in Applications or the CLI in the usual Homebrew locations. Check `tailscale serve status --json` for a conflicting route on 9443. Pocketdive leaves existing routes alone.
- If the first HTTPS connection takes too long while Tailscale obtains a certificate, request a new code. If you replaced or re-enrolled the phone, renamed the Mac or changed accounts, end the old session and repeat the phone selection command.
- To forget the selection, quit the app and remove `~/Library/Application Support/Pocketdive/tailscale.json`. It stores the Mac’s DNS name, the login, and the phone’s stable device ID and Tailscale addresses. It contains no pairing secret.
- After a forced helper crash, check for a leftover foreground `tailscale serve --https=9443` process. Stop only the matching Pocketdive proxy before pairing again. Avoid resetting unrelated Serve services.

Read [how private pairing works and how to verify it](TAILSCALE.md). This fork has no independent security audit. The original Pocketdive project is available [upstream](https://github.com/Samraaj/Pocketdive). [GPL-3.0-only](LICENSE).
