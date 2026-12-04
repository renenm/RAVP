#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "$(uname -s):$(uname -m)" == "Darwin:arm64" ]] || { echo "RAVP requires Apple Silicon macOS." >&2; exit 1; }

npm run build
bash scripts/build-services.sh
version="$(node -p 'require("./package.json").version')"
app="build/RAVP.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
rm -rf "$app/Contents/Resources/web" "$app/Contents/Resources/services"
ditto dist "$app/Contents/Resources/web"
mkdir "$app/Contents/Resources/services"
for service in httpd php mariadb caddy; do
  ditto "build/services/$service" "$app/Contents/Resources/services/$service"
done

iconset="build/RAVP.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" src/assets/ravp.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" src/assets/ravp.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/RAVP.icns"

# A classic deferred script loads in WKWebView without a server or a CORS preflight.
python3 - "$app/Contents/Resources/web/index.html" <<'PY'
from pathlib import Path
import re
import subprocess
import sys
path = Path(sys.argv[1])
content = path.read_text()
entries = re.findall(r'<script type="module" crossorigin src="(/assets/[A-Za-z0-9._-]+\.js)"></script>', content)
if len(entries) != 1:
    raise SystemExit("Expected one Vite entry point in the packaged frontend.")
entry = path.parent / entries[0].lstrip('/')
check = subprocess.run(['node', '--input-type=commonjs', '--check'], input=entry.read_bytes(), capture_output=True)
if check.returncode:
    reason = next((line for line in check.stderr.decode().splitlines() if line.startswith('SyntaxError:')), 'Invalid JavaScript')
    raise SystemExit(f"Packaged frontend must run as a classic script. {reason}")
path.write_text(content.replace('<script type="module" crossorigin', '<script defer', 1))
PY

licenses="$app/Contents/Resources/licenses"
mkdir -p "$licenses"
cp LICENSE "$licenses/RAVP.txt"
for package in react react-dom scheduler; do
  cp "node_modules/$package/LICENSE" "$licenses/$package.txt"
done

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>RAVP</string>
  <key>CFBundleDisplayName</key><string>RAVP</string>
  <key>CFBundleIdentifier</key><string>app.ravp.local</string>
  <key>CFBundleExecutable</key><string>RAVP</string>
  <key>CFBundleIconFile</key><string>RAVP.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

mkdir -p build/module-cache
xcrun swiftc -swift-version 5 -target arm64-apple-macos14.0 -O -module-cache-path build/module-cache \
  native/*.swift -o "$app/Contents/MacOS/RAVP"
if [[ -n "${RAVP_SIGN_IDENTITY:-}" ]]; then
  sign_args=(--options runtime --timestamp --sign "$RAVP_SIGN_IDENTITY")
else
  sign_args=(--sign -)
fi
while IFS= read -r -d '' file; do
  [[ "$(/usr/bin/file -b "$file")" == Mach-O* ]] || continue
  codesign --force "${sign_args[@]}" "$file" 2>build/sign.log || { cat build/sign.log >&2; exit 1; }
done < <(find "$app/Contents/Resources/services" -type f -print0)
codesign --force "${sign_args[@]}" "$app"
codesign --verify --deep --strict "$app"
[[ "$(lipo -archs "$app/Contents/MacOS/RAVP")" == "arm64" ]]
/usr/bin/plutil -lint "$app/Contents/Info.plist"
printf 'Built %s\n' "$app"
