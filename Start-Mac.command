#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Optional local build. Device discovery and selection happen in the app.
set -euo pipefail
cd "$(dirname "$0")"
exec bash setup-mac.sh
