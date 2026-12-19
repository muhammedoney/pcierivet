#!/usr/bin/env bash
# Copyright 2026 Rivet contributors
# SPDX-License-Identifier: Apache-2.0
#
# Clone openPCIE_BFM (https://github.com/chili-chips/openPCIE_BFM) at a pinned
# commit into build/openpcie_bfm and build its VIP (pcieVHost, VProc). The BFM
# is under its own licences and is never committed to Rivet; build/ is
# gitignored. Run in WSL or Linux:  bash scripts/bfm_openpcie/fetch.sh
set -euo pipefail

REPO_URL=https://github.com/chili-chips/openPCIE_BFM.git
PIN=e38f4cc8829700c186deb464cb13fe9311be24ee

root=$(cd "$(dirname "$0")/../.." && pwd)
dst=$root/build/openpcie_bfm

if [ ! -d "$dst/.git" ]; then
    git clone --quiet "$REPO_URL" "$dst"
fi
git -C "$dst" fetch --quiet origin "$PIN" 2>/dev/null || git -C "$dst" fetch --quiet origin
git -C "$dst" checkout --quiet "$PIN"

# The VIP build caches itself (~/.cache/openPCIE_BFM) and prints VIP_DIR.
bash "$dst/4.build/build-vip.sh" > /dev/null
echo "openPCIE_BFM at $(git -C "$dst" rev-parse --short=12 HEAD) in $dst"
