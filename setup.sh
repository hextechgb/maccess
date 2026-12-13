#!/usr/bin/env bash
# One-time setup on your Mac: installs XcodeGen (free, via Homebrew) and generates the Xcode project.
set -euo pipefail
cd "$(dirname "$0")"
if ! command -v xcodegen >/dev/null 2>&1; then
  if ! command -v brew >/dev/null 2>&1; then
    echo "Install Homebrew first: https://brew.sh" >&2
    exit 1
  fi
  brew install xcodegen
fi
xcodegen generate
open Deskport.xcodeproj
