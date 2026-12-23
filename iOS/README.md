# Pocketdive for iPhone

Start with the Mac app from the [latest release](https://github.com/dibstern/Pocketdive/releases/latest) and [set up Tailscale](../README.md#set-up-once). Each Mac session allows one client. The Home Screen and native apps show the same private controls and reconnect when reopened. A normal Safari tab can reconnect only while that tab retains its key.

## Home Screen app

Use this option to install once on your iPhone without a developer account, app signing or scheduled renewals. Everything loads from your Mac over Tailscale. No IPA or separate server is needed.

1. Open Pocketdive in the Mac menu bar. Select your iPhone and one display. Review the microphone and camera options, choose **Home Screen** and click **Show pairing code**. Leave this menu open.
2. **First time only**, scan the QR with Camera and open it in Safari. Check the address against your Mac’s name and port 9443. Tap **Share → Add to Home Screen**, turn on **Open as Web App** if shown and tap **Add**. See [Apple’s illustrated instructions](https://support.apple.com/en-au/guide/iphone/iphea86e5236/ios). The QR contains only the private app address.
3. Open **Pocketdive** from the iPhone Home Screen. Type the **eight digits from the Mac** on your phone and tap **Pair**. Then type the **six digits from the iPhone** on your Mac and click **Connect my phone**. There is one attempt per code and two minutes overall. If setup expires, get a new code in Home Screen mode and reuse the icon.
4. To talk, tap **Connect with mic on** and approve microphone access. Choose **Stay muted** to just watch. Skydive can act through signed-in apps. Leave the web app or tap **Disconnect** to pause. Return to it or tap **Reconnect** to resume with the microphone and camera off.

**End session** on the Mac revokes access even if the phone is offline. **Help → End pairing** also removes this installation’s key. Locking or sleeping the Mac, switching users, losing the display or quitting the Mac app ends the pairing. To start again, choose **Home Screen** on the Mac and reopen the existing icon. Only the approval needs repeating.

The Mac serves the app only during a Home Screen pairing or session. If the icon can’t reach it, start Home Screen pairing on the Mac, check both Tailscale connections and reopen the icon. If iOS clears website storage, end the old session and pair again. If the Mac’s Tailscale URL changes, add a new icon. See [how the app protects its key](../TAILSCALE.md#home-screen-app).

## Native iPhone app

Use **PocketdiveTailscale** on iOS 18 or later for a native QR scanner, a Secure Enclave key and native background handling. This option needs signing. Free Personal Team provisioning expires after seven days. [TestFlight builds](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/) expire after 90 days.

The release includes an **unsigned** device build for people with their own signing and provisioning process. An unsigned IPA cannot be installed by tapping the file. The simplest supported route for a personal device is Xcode on a Mac.

1. Download **Source code (zip)** under the same release. Unzip it and open **Pocketdive.xcodeproj** in Xcode. You need no Go or npm tools for the phone.
2. In Xcode Settings → Apple Accounts, add your own Apple Account. Connect your iPhone to the Mac. Follow Xcode’s prompts to trust the device and enable Developer Mode if requested.
3. In the project editor select the **PocketdiveTailscale** target. The older **Pocketdive** target uses a separate protocol. In **Signing & Capabilities**, select your team, leave automatic signing on and use a unique bundle identifier under your control. Keep the team and identifier stable for updates.
4. From the scheme menu choose **PocketdiveTailscale** and your iPhone. Press **Run**. A free Personal Team needs periodic reinstallation. See [Apple’s account and provisioning limits](https://developer.apple.com/help/account/basics/about-your-developer-account/). Keep Apple credentials, provisioning profiles and signing certificates off GitHub.

### Scan once

1. Connect both devices to Tailscale and follow the [Mac setup](../README.md#set-up-once). Your phone needs an unlock passcode. Choose your iPhone and display in the Mac menu, review the permissions, choose **Browser / iOS** and select **Show pairing code**.
2. Inside Pocketdive on the iPhone, tap **Scan pairing code**, allow camera access and scan the Mac’s QR. Check the full address against the Mac, then tap **Continue pairing**. The scanner stops after reading the QR. Camera sharing requires its own opt-in.
3. Type the six digits shown on your phone into the Mac menu. Select **Connect my phone**. When voice is enabled, choose **Connect with mic on** or **Stay muted**. Skydive may act on your instructions using accounts already open on your Mac.

### Leave and return

- **Switch apps, lock your iPhone or quit** to stop streaming. Reopen the app to reconnect while the Mac still allows this pairing. Audio and camera stay off until you turn them on. If iOS abruptly kills the app, the Mac may need roughly 20 seconds to detect the lost connection.
- **Disconnect** pauses sharing and leaves you on the home screen. Tap **Reconnect** or reopen the app.
- **Help → End pairing** closes a live connection and removes the local device key. **Forget pairing** on the home screen removes it locally even when the Mac cannot be reached. End any waiting session from the Mac.
- **End session** on the Mac revokes access immediately, including while the iPhone is offline. Locking or sleeping the Mac, quitting the host or losing the display also ends access. If the Mac’s route disappeared while the phone was away, forget the old pairing on the phone, then scan a new QR.

The iPhone app uses native scanning, key storage and lifecycle controls. It displays the same self-hosted viewer as Safari in a separate, nonpersistent WebKit view. The Mac’s page and the unlocked phone must both be trusted. A person who can use your unlocked iPhone can reopen an approved session. End it on the Mac before handing over either device. Read the [trust boundaries and protocol](../TAILSCALE.md).
