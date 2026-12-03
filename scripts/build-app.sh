#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "$(uname -s):$(uname -m)" == "Darwin:arm64" ]] || { echo "RAVP requires Apple Silicon macOS." >&2; exit 1; }

npm run build
version="$(node -p 'require("./package.json").version')"
app="build/RAVP.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
rm -rf "$app/Contents/Resources/web"
ditto dist "$app/Contents/Resources/web"

# A classic deferred script loads in WKWebView without a server or a CORS preflight.
python3 - "$app/Contents/Resources/web/index.html" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
content = path.read_text()
needle = '<script type="module" crossorigin'
if content.count(needle) != 1:
    raise SystemExit("Expected one Vite entry point in the packaged frontend.")
path.write_text(content.replace(needle, '<script defer'))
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
  codesign --force --options runtime --timestamp --sign "$RAVP_SIGN_IDENTITY" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
[[ "$(lipo -archs "$app/Contents/MacOS/RAVP")" == "arm64" ]]
/usr/bin/plutil -lint "$app/Contents/Info.plist"
printf 'Built %s\n' "$app"
