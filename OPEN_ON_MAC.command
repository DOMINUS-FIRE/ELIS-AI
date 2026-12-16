#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash tools/prepare-mac.sh
open ELISMobile.xcodeproj
