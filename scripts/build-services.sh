#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/download.sh

# Keep the bundled MariaDB on 11.8 so replacing RAVP can reopen its data.
recipe_commit=0a8629bee868043337162900c3c3dfe2196fb12e
recipe_sha=e388c7f769ac87bffe5ac4e9719bd991593d7cbb9397912fdebda8aa0a71e347
caddy_version=2.11.9
caddy_sha=d075afc620376679a77b453399bf7ada264cab3280b2833e4ed1372abc0c1c13
minimum_macos=14.0
cache="$PWD/build/service-downloads"
work="$PWD/build/service-source/$recipe_commit-macos$minimum_macos"
if [[ "$work" == *' '* ]]; then
  work="/tmp/ravp-services-$(printf '%s' "$work" | shasum -a 256 | cut -c1-24)"
fi
mkdir -p "$cache" "$work"

recipe_archive="$cache/nexus-recipes.tar.gz"
download "https://codeload.github.com/NexusLocal/binaries/tar.gz/$recipe_commit" "$recipe_archive" "$recipe_sha"
recipe="$work/recipes"
if [[ ! -f "$recipe/.ready" ]]; then
  mkdir -p "$recipe"
  tar -xzf "$recipe_archive" -C "$recipe" --strip-components=1
  sed -i '' -e "s/^MACOS_MIN=27[.]0$/MACOS_MIN=$minimum_macos/" \
    -e 's/^JOBS=.*$/JOBS=$CMAKE_BUILD_PARALLEL_LEVEL/' "$recipe/lib/env.sh"
  touch "$recipe/.ready"
fi

build() {
  local name="$1" series="${2:-}" version
  version="$(awk -v name="${name}${series:+-$series}" '$1 == name { print $2 }' "$recipe/sources.lock")"
  [[ -n "$version" ]]
  if [[ ! -f "$work/$name/out/$name-$version-macos-arm64.tar.xz" ]]; then
    echo "Building $name $version for macOS $minimum_macos"
    /usr/bin/env -i HOME="$work" PATH=/usr/bin:/bin:/usr/sbin:/sbin NEXUS_CLEAN_ENV=1 \
      NEXUS_BUILD_ROOT="$work/$name" CMAKE_BUILD_PARALLEL_LEVEL="${RAVP_SERVICE_JOBS:-4}" \
      /bin/bash "$recipe/build.sh" "$name" ${series:+"$series"} \
      > "$work/$name.log" 2>&1 || { tail -60 "$work/$name.log" >&2; return 1; }
  fi
}

caddy_archive="$cache/caddy_${caddy_version}_mac_arm64.tar.gz"
download "https://github.com/caddyserver/caddy/releases/download/v$caddy_version/${caddy_archive##*/}" "$caddy_archive" "$caddy_sha"

build httpd &
apache_pid=$!
build php 8.4 &
php_pid=$!
build mariadb 11.8 &
mariadb_pid=$!
failed=0
for pid in "$apache_pid" "$php_pid" "$mariadb_pid"; do
  wait "$pid" || failed=1
done
[[ "$failed" == 0 ]]

stage="$(mktemp -d "$PWD/build/services.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/caddy/bin"
tar -xzf "$caddy_archive" -C "$stage/caddy"
mv "$stage/caddy/caddy" "$stage/caddy/bin/caddy"
for spec in httpd php-8.4 mariadb-11.8; do
  name="${spec%%-*}"
  version="$(awk -v name="$spec" '$1 == name { print $2 }' "$recipe/sources.lock")"
  mkdir "$stage/$name"
  tar -xf "$work/$name/out/$name-$version-macos-arm64.tar.xz" --strip-components=1 -C "$stage/$name"
  printf '%s\n' "$version" > "$stage/$name/VERSION"
done
printf '%s\n' "$caddy_version" > "$stage/caddy/VERSION"

# Keep the exact used source archives with the release, along with the patched build recipes.
mkdir "$stage/source"
cp "$recipe_archive" "$stage/source/"
cp "$recipe/lib/env.sh" "$stage/source/env.sh"
for name in httpd php mariadb; do
  while read -r source version checksum url; do
    [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || continue
    file="$source-$version-${url##*/}"
    if [[ ! -f "$stage/source/$file" ]]; then
      ln "$work/$name/cache/$file" "$stage/source/$file" 2>/dev/null || cp "$work/$name/cache/$file" "$stage/source/$file"
    fi
  done < "$stage/$name/SOURCE"
done

rm -rf build/services
mv "$stage" build/services
