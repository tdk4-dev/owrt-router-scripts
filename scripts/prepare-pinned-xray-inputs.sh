#!/bin/sh
set -eu
umask 077
lock=release/xray-core-lock.json
directory="$1"
mkdir "$directory"
upstream="$(jq -er '.upstream | sub("/releases/tag/"; "/releases/download/")' "$lock")"
old="$(jq -er .rollback_version "$lock")"
fetch() {
  local url="$1" name="$2" sha="$3"
  curl -q --proto '=https' --proto-redir '=https' --retry 2 -fsSL "$url" -o "$directory/$name"
  printf '%s  %s\n' "$sha" "$directory/$name" | sha256sum -c -
}
for arch in x86_64 aarch64_cortex-a53; do
  case "$arch" in x86_64) version=24.10.5 ;; aarch64_cortex-a53) version=24.10.8 ;; esac
  name="$(jq -er --arg arch "$arch" '.architectures[$arch].upstream_filename' "$lock")"
  fetch "$upstream/$name" "$name" "$(jq -er --arg arch "$arch" '.architectures[$arch].upstream_sha256' "$lock")"
  name="xray-core_${old}_$arch.ipk"
  fetch "https://downloads.openwrt.org/releases/$version/packages/$arch/packages/$name" \
    "$name" "$(jq -er --arg arch "$arch" '.architectures[$arch].stock_sha256' "$lock")"
done
