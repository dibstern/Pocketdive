#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Select the phone locally and build. No listener or pairing until the user
# opens the Mac menu and explicitly chooses Show pairing code.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Use an Apple silicon Mac." >&2; exit 1; }
echo "Connect both devices to Tailscale and enable MagicDNS and HTTPS first."
echo "Enter your phone’s Tailscale name or IP to select it. Leave blank to cancel."
read -r phone
[[ -n "$phone" ]] || exit 0
(cd Host && go run . -configure-phone "$phone")
exec bash setup-mac.sh
