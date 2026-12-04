#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

npm test
npm run app
npm test -- --bundled
version="$(node -p 'require("./package.json").version')"
name="RAVP-${version}-macos-arm64"
stage="$(mktemp -d "${TMPDIR:-/tmp}/ravp-release.XXXXXX")"
mounted=""
cleanup() {
  if [[ -n "$mounted" ]]; then
    /usr/sbin/diskutil eject "$mounted" >/dev/null || return
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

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
tar -cf "$stage/$name-sources.tar" -C build/services source
artifacts=("$name.zip" "$name-sources.tar")
if [[ "${1:-}" != "--zip-only" ]]; then
  bash scripts/build-dmg.sh "$stage/image/RAVP.app" "$stage/$name.dmg"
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
  mkdir "$stage/verify"
  /usr/sbin/diskutil image attach --readOnly --mountOptions nobrowse --mountPoint "$stage/verify" "$stage/$name.dmg"
  mounted="$stage/verify"
  [[ "$(readlink "$mounted/Applications")" == "/Applications" ]]
  codesign --verify --deep --strict "$mounted/RAVP.app"
  /usr/sbin/diskutil eject "$mounted" >/dev/null
  mounted=""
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
