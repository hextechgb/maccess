#!/usr/bin/env bash
# Builds Deskport-Windows-x64.zip: a self-contained Deskport.exe (no .NET install needed) plus ffmpeg.exe.
# Runs on Linux, macOS or Windows (Git Bash) with the .NET 8 SDK. Output: dist/Deskport-Windows-x64.zip
set -euo pipefail
cd "$(dirname "$0")"

# FFmpeg LGPL build (no GPL parts such as x264; Deskport uses the GPU encoders or Windows' own encoder).
# The checksum is checked against the list published in the same GitHub release.
FFMPEG_BASE="https://github.com/BtbN/FFmpeg-Builds/releases/download/latest"
FFMPEG_ZIP="ffmpeg-master-latest-win64-lgpl.zip"
CACHE=".cache"
OUT="dist/Deskport"

mkdir -p "$CACHE"
if [ ! -f "$CACHE/$FFMPEG_ZIP" ]; then
  echo "Downloading FFmpeg…"
  curl -fsSL -o "$CACHE/$FFMPEG_ZIP.part" "$FFMPEG_BASE/$FFMPEG_ZIP"
  mv "$CACHE/$FFMPEG_ZIP.part" "$CACHE/$FFMPEG_ZIP"
fi
expected=$(curl -fsSL "$FFMPEG_BASE/checksums.sha256" | awk -v f="$FFMPEG_ZIP" '$2==f {print $1}')
actual=$( (sha256sum "$CACHE/$FFMPEG_ZIP" 2>/dev/null || shasum -a 256 "$CACHE/$FFMPEG_ZIP") | awk '{print $1}')
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
  # "latest" moves daily: a stale cache doesn't match the new list, so fetch again once.
  echo "FFmpeg checksum mismatch; downloading a fresh copy…"
  rm -f "$CACHE/$FFMPEG_ZIP"
  curl -fsSL -o "$CACHE/$FFMPEG_ZIP" "$FFMPEG_BASE/$FFMPEG_ZIP"
  actual=$( (sha256sum "$CACHE/$FFMPEG_ZIP" 2>/dev/null || shasum -a 256 "$CACHE/$FFMPEG_ZIP") | awk '{print $1}')
  expected=$(curl -fsSL "$FFMPEG_BASE/checksums.sha256" | awk -v f="$FFMPEG_ZIP" '$2==f {print $1}')
  [ "$expected" = "$actual" ] || { echo "FFmpeg checksum still doesn't match. Stopping." >&2; exit 1; }
fi

rm -rf dist && mkdir -p "$OUT"
dotnet publish Deskport.Windows -c Release -r win-x64 --self-contained true \
  -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
  -p:DebugType=none -o "$OUT"

unzip -q -j -o "$CACHE/$FFMPEG_ZIP" "*/bin/ffmpeg.exe" -d "$OUT"
unzip -q -o -p "$CACHE/$FFMPEG_ZIP" "*/LICENSE.txt" > "$OUT/FFmpeg-LICENSE.txt"
cat > "$OUT/THIRD-PARTY-NOTICES.txt" <<NOTICE
ffmpeg.exe is FFmpeg (https://ffmpeg.org), licensed under the GNU LGPL v3 (see FFmpeg-LICENSE.txt).
This copy is the LGPL Windows build from https://github.com/BtbN/FFmpeg-Builds ($FFMPEG_ZIP,
SHA-256 $actual). Its complete source code and build scripts are available from that repository
and from https://ffmpeg.org/download.html. Deskport runs it as a separate program and does not modify it.
NOTICE
cat > "$OUT/README.txt" <<'README'
Deskport for Windows

1. Double-click Deskport.exe and choose Install (no admin rights needed).
2. If Windows Firewall asks, allow Deskport on private networks.
3. On your iPhone, open Deskport and scan the QR code.

Away from home: right-click the Deskport icon in the tray and choose "Set up away-from-home access".
Uninstall: Settings > Apps > Deskport, or "Uninstall Deskport" in the tray menu.
README

(cd dist && rm -f Deskport-Windows-x64.zip && zip -q -r -9 Deskport-Windows-x64.zip Deskport)
ls -lh dist/Deskport-Windows-x64.zip
