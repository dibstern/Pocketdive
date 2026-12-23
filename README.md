# Pocketdive for Tailscale

Use your phone to view one Mac display and talk to Skydive. The Mac serves the phone app, handles pairing and carries the display, microphone and optional camera over a private Tailscale connection. You don’t need a web deployment, router forwarding or a TURN account.

The Mac menu in this fork uses **Tailscale Serve only**. The upstream download, public website and standalone clients use a different connection model.

## Download for Apple silicon

1. On a Mac with Apple silicon and macOS 14 or later, open [Releases](https://github.com/dibstern/Pocketdive/releases) and find the latest personal Tailscale build.
2. Under **Assets**, download [Pocketdive-Tailscale-arm64.zip](https://github.com/dibstern/Pocketdive/releases/latest/download/Pocketdive-Tailscale-arm64.zip). To verify the file before opening it, compare `shasum -a 256 ~/Downloads/Pocketdive-Tailscale-arm64.zip` with the SHA-256 in the release notes.
3. Quit any previous copy. Unzip the download, drag **Pocketdive.app** into Applications and open it. The development build is ad hoc signed and has no Apple notarization. If macOS blocks it, review [Apple’s guidance](https://support.apple.com/en-au/guide/mac-help/mh40617/mac) and only allow this app if you trust this build. Keep Gatekeeper enabled.

The Mac download includes the **iPhone Home Screen web app**. This option has no developer signing or testing expiry. It runs in its own window and reconnects after quitting while the Mac still approves the session. You can also use an ordinary Safari tab or the [native iPhone app](iOS/README.md#native-iphone-app), which requires Apple signing. The three options share the same viewer. Choose one per Mac session.

## Set up once

1. Install [Tailscale](https://tailscale.com/download) on your Mac and phone. Sign both in with the same user account on the same tailnet. Keep both devices untagged. No Tailscale API key or phone name is required.
2. Open [Tailscale’s DNS settings](https://console.tailscale.com/admin/dns). Check **MagicDNS** and **HTTPS Certificates**. If you see **Enable MagicDNS** or **Enable HTTPS**, that feature is off. Both settings apply to the tailnet. [MagicDNS](https://tailscale.com/docs/features/magicdns) gives devices names on the private network. Serve obtains the Mac’s [HTTPS certificate](https://tailscale.com/docs/how-to/set-up-https-certificates) automatically. The full name on each issued certificate appears in permanent public Certificate Transparency logs. Choose a neutral Mac name first. The phone needs no certificate to view the Mac.
3. Check the phone can reach the Mac on **TCP 9443** in your tailnet policy. Restrict that port to your phone where possible. Tailscale grants are additive, so review broad existing grants too. Leave port 9443 free on this Mac. Pocketdive manages a [foreground Serve proxy](https://tailscale.com/docs/features/tailscale-serve) during pairing and sharing. Never enable Funnel or expose a local helper port.

## Connect and disconnect

1. Click the parachute in the Mac menu bar. Under **Tailscale device**, choose your phone by name. The list shows each eligible device’s operating system and online status. Use **Refresh** after connecting a missing device. You can select a sleeping phone and wake it before scanning. Grant **Screen Recording** and choose one display. Keep passwords, notifications and confidential windows off it.
2. **Allow phone microphone** and **Sync Skydive’s mic** start on. Voice uses BlackHole 2ch. If prompted, review the terms, install the driver and restart. Sync also requires Skydive and Accessibility. To skip voice setup, switch off **Allow phone microphone**. The camera starts blocked unless you enable **Allow phone camera**.
3. For the **Home Screen** app, choose that option and click **Show pairing code**. Keep the Mac menu open. The first time, scan the QR with Camera, check the Mac’s HTTPS name ending in `.ts.net:9443/app` and [add it from Safari](iOS/README.md#home-screen-app). Open the Pocketdive icon and enter the **eight digits from your Mac** on your phone. For **Browser / iOS**, scan its QR in Camera for a tab or in the signed native app. With any option, type the **six digits from your phone** into the Mac menu and click **Connect my phone**. The handshake lasts two minutes. You have one attempt per code, with up to a minute for the final Mac confirmation. Dismissing the menu cancels an unfinished pairing.
4. Tap **Connect with mic on** and allow microphone access, or **Stay muted**. The phone must explicitly start capture. With sync enabled, wait for Skydive to indicate it is listening. A spoken instruction can act through your signed-in accounts. Other Mac apps using the same input may hear the phone.

| What you want | Control |
| --- | --- |
| Temporarily mute or resume | When mic sync is on, green **Start listening** turns on the phone microphone and starts Skydive. **Stop listening** mutes the phone and checks Skydive. **Retry stop** means the Mac could not confirm a mute. You can also tap **Mute** or **Unmute**. |
| Block phone audio for the rest of this pairing | Choose **Turn off voice for this session** on the Mac. Viewing continues. Only a new pairing can grant voice again. |
| Show the phone camera | Allow it on the Mac before pairing, then tap **Camera** on the phone. Tap again to stop. |
| Pause sharing | Leave the iPhone app, tap **Disconnect** or switch away from the browser tab. Return to the app or same tab to reconnect. |
| End access | Choose **End session** on the Mac, **Help → End pairing** in the connected iPhone app or **Close** in the browser. If the phone is offline, end it on the Mac. |
| Start fresh or switch devices | End the session. Click **Review access** or reopen the menu, choose a device, check the display and permissions, then select **Show pairing code**. Each new pairing defaults to voice enabled and camera blocked. |

**An approved pairing has no time limit.** In either installed app, reopen Pocketdive to reconnect with your device key, even after quitting. In Safari, keep the same tab open. A reload, closed tab or discarded page loses its in-memory key. After a disconnect or interruption, the microphone and camera stay off. To switch clients, end the session on your Mac and pair again. Keep the Home Screen icon across sessions. If you rename the Mac or change its tailnet address, add the icon again. Locking the Mac, switching Mac users, sleep, quitting or losing the selected display revokes the session.

Mute stops the phone audio path. It cannot undo an action already taken by Skydive. Check the Mac’s input and Skydive’s microphone after stopping, especially if the phone reports an uncertain mute.

## Zoom on large displays

Pinch around the text you want to read, double-tap or use the zoom button. Pan with one finger. Gestures stay on the phone. When you pause, the viewer asks the Mac to capture just the visible area at higher detail. During movement the lower-resolution overview keeps panning responsive. The same viewer runs in Safari, the Home Screen app and the native iPhone app. After updating the Mac, start a fresh session and reopen the viewer.

## Updates and Mac permissions

Install this version from [Releases](https://github.com/dibstern/Pocketdive/releases/latest) once. Keep **Pocketdive.app** in a writable Applications folder on your Mac, either system-wide or inside your home folder. Future updates use the following controls.

1. End any session. At the bottom of the Mac menu choose **Updates → Check for updates**. A separate toggle enables daily checks when you open the menu. Both options contact this fork’s public GitHub Releases. Automatic checks are off by default.
2. To install an update from the menu, install the current [GitHub CLI](https://cli.github.com/) with Homebrew on Apple silicon and run `gh auth login` for GitHub.com once. Pocketdive uses `/opt/homebrew/bin/gh` to verify the build. You can still download releases manually without the CLI.
3. To give future updates a consistent identity, first create or select a personal **Apple Development** certificate in Xcode Settings → Apple Accounts → Manage Certificates. With the latest release installed, choose **Updates → Set up local signing…**. Check your personal identity and choose **Sign and restart**. The app downloads this release again, verifies it, and uses the certificate in your Mac’s Keychain to sign both the helper and the app. No compiler or certificate upload is needed.
4. When a new version is offered, choose **Install … and restart**. The update requires an idle Mac app and a verified release from this fork. A locally signed installation requires the same available certificate and matching code requirements. A plain ad hoc installation receives ad hoc updates.

**Permissions depend on code identity.** Switching from ad hoc to local signing can require fresh Screen Recording and Accessibility consent once. Keeping the same certificate and bundle IDs helps macOS recognise subsequent updates. macOS can still request consent. If your certificate expires or you switch Macs, install the newest release manually and repeat signing if needed. Keep Gatekeeper and privacy protections enabled. [Apple’s code identity explanation](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)

## Troubleshooting

- If the QR never appears, check that both devices are visible in Tailscale and that HTTPS is enabled. The helper looks for the standard Mac app in Applications or the CLI in the usual Homebrew locations. Check `tailscale serve status --json` for a conflicting route on 9443. Pocketdive leaves existing routes alone.
- If the first HTTPS connection takes too long while Tailscale obtains a certificate, request a new code. If you replaced or re-enrolled the phone, renamed the Mac or changed accounts, end the old session, refresh the list and choose a device again.
- Older builds saved device details in `~/Library/Application Support/Pocketdive/tailscale.json`. This version ignores that file and clears the selection when a session ends. You can remove the old file if you no longer use those builds.
- After a forced helper crash, check for a leftover foreground `tailscale serve --https=9443` process. Stop only the matching Pocketdive proxy before pairing again. Avoid resetting unrelated Serve services.

## Optional local build

Install Apple’s Command Line Tools, Go 1.26.12 or newer and Node.js 24 with npm. Then run

```sh
git clone --branch tailscale-private --single-branch https://github.com/dibstern/Pocketdive.git
cd Pocketdive
bash Start-Mac.command
```

The script builds and tests the app without connecting to a device or changing permissions. It downloads the pinned BlackHole installer for license and signature checks. Installation requires separate consent in the app. Move **Pocketdive.app** from the printed release folder to Applications. macOS may request fresh permissions after a rebuild.

Read [how private pairing works and how to verify it](TAILSCALE.md). This fork has no independent security audit. The original Pocketdive project is available [upstream](https://github.com/Samraaj/Pocketdive). [GPL-3.0-only](LICENSE).
