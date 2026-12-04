download() {
  local url="$1" destination="$2" sha="$3"
  if [[ ! -f "$destination" ]] || ! printf '%s  %s\n' "$sha" "$destination" | shasum -a 256 -c --status; then
    curl --fail --silent --show-error --location --retry 3 --output "$destination.partial" "$url"
    printf '%s  %s\n' "$sha" "$destination.partial" | shasum -a 256 -c
    mv -f "$destination.partial" "$destination"
  fi
}
