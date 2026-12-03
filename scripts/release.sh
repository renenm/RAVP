#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

npm test
npm run app
version="$(node -p 'require("./package.json").version')"
name="RAVP-${version}-macos-arm64"
stage="$(mktemp -d "${TMPDIR:-/tmp}/ravp-release.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

if [[ -n "${APPLE_NOTARY_PROFILE:-}" || -n "${RAVP_NOTARY_KEY_PATH:-}" ]]; then
  [[ -n "${RAVP_SIGN_IDENTITY:-}" ]] || { echo "Notarization requires a Developer ID signing identity." >&2; exit 1; }
  if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
    notary_args=(--keychain-profile "$APPLE_NOTARY_PROFILE")
  else
    notary_args=(--key "$RAVP_NOTARY_KEY_PATH" --key-id "${APPLE_API_KEY_ID:?}" --issuer "${APPLE_API_ISSUER:?}")
  fi
  ditto -c -k --keepParent --norsrc build/RAVP.app "$stage/app.zip"
  xcrun notarytool submit "$stage/app.zip" "${notary_args[@]}" --wait
  xcrun stapler staple build/RAVP.app
  xcrun stapler validate build/RAVP.app
fi

mkdir -p release
mkdir "$stage/image"
ditto --norsrc build/RAVP.app "$stage/image/RAVP.app"
ditto -c -k --keepParent --norsrc "$stage/image/RAVP.app" "$stage/$name.zip"
unzip -tq "$stage/$name.zip"
artifacts=("$name.zip")
if [[ "${1:-}" != "--zip-only" ]]; then
  hdiutil create -volname RAVP -srcfolder "$stage/image" -format UDZO "$stage/$name-image.dmg" \
    || { echo "Disk image creation failed. Check Disk Arbitration or use --zip-only." >&2; exit 1; }
  mv "$stage/$name-image.dmg" "$stage/$name.dmg"
  if [[ -n "${RAVP_SIGN_IDENTITY:-}" ]]; then
    codesign --sign "$RAVP_SIGN_IDENTITY" "$stage/$name.dmg"
    codesign --verify "$stage/$name.dmg"
  fi
  if [[ -n "${APPLE_NOTARY_PROFILE:-}" || -n "${RAVP_NOTARY_KEY_PATH:-}" ]]; then
    xcrun notarytool submit "$stage/$name.dmg" "${notary_args[@]}" --wait
    xcrun stapler staple "$stage/$name.dmg"
    xcrun stapler validate "$stage/$name.dmg"
  fi
  hdiutil verify "$stage/$name.dmg"
  artifacts+=("$name.dmg")
fi
(
  cd "$stage"
  shasum -a 256 "${artifacts[@]}" > "$name.sha256"
  shasum -a 256 -c "$name.sha256"
)
for artifact in "${artifacts[@]}" "$name.sha256"; do
  mv "$stage/$artifact" "release/$artifact"
done
printf 'Release artifacts are in %s/release\n' "$PWD"
