#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/download.sh

app="$1"
image="$2"
tools_dir="$PWD/build/dmgbuild"
cache="$PWD/build/service-downloads"
mkdir -p "$tools_dir" "$cache"
while read -r hash url; do
  wheel="$cache/${url##*/}"
  download "$url" "$wheel" "$hash"
  python3 -m zipfile -e "$wheel" "$tools_dir"
done <<'WHEELS'
3d4f33f3a0def7ae2a43701a40aa6ae341f90445433694abd4bc67aab779d2f8 https://files.pythonhosted.org/packages/c7/e6/c05f595fd48046d85e8dd47f6ef9d0f2ce82ad2c263f8e04c2fdf8fdcae3/dmgbuild-2.0.0-py3-none-any.whl
6d8ae662921846c96b03c244a92aab19a5b4fb3d9cada118fc83cace9250f049 https://files.pythonhosted.org/packages/48/9d/ced6d5b2d74d6b30e8afbb384fe7425e521ce963053a72984865aa6a326c/ds_store-1.3.4-py3-none-any.whl
c20f95f75d7f966dd8ea2f84c317d4ff4abee0db9cc8a13b454891c15aa04226 https://files.pythonhosted.org/packages/ef/5f/27dfff0e5ae012b4ddcf9db0357f64d51213b881dcef7d9acdedbf5ba42b/mac_alias-2.2.4-py3-none-any.whl
WHEELS

background="$tools_dir/background.png"
xcrun swift -module-cache-path "$PWD/build/module-cache" scripts/dmg-background.swift "$background" 1
xcrun swift -module-cache-path "$PWD/build/module-cache" scripts/dmg-background.swift "$tools_dir/background@2x.png" 2
PYTHONPATH="$tools_dir" python3 -m dmgbuild -s scripts/dmg-settings.py -D "app=$app" -D "background=$background" \
  "RAVP Installer" "$image"
