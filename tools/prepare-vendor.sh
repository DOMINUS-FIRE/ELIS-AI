#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Vendor
fetch_package() {
  local name="$1" repo="$2" tag="$3"
  local destination="Vendor/$name"
  if [[ -f "$destination/Package.swift" && -f "$destination/.elis-version" && "$(cat "$destination/.elis-version")" == "$tag" ]]; then
    echo "Using cached $name $tag"
    return
  fi
  local temp
  temp="$(mktemp -d)"
  echo "Downloading source archive: $repo $tag"
  curl -fL --connect-timeout 20 --max-time 180 --retry 2 --retry-max-time 360 \
    "https://codeload.github.com/$repo/tar.gz/refs/tags/$tag" -o "$temp/source.tar.gz"
  mkdir "$temp/package"
  tar -xzf "$temp/source.tar.gz" -C "$temp/package" --strip-components=1
  test -s "$temp/package/Package.swift"
  printf '%s\n' "$tag" > "$temp/package/.elis-version"
  rm -rf "$destination"
  mv "$temp/package" "$destination"
  rm -rf "$temp"
}
fetch_package onnxruntime-libs csukuangfj/onnxruntime-libs v1.28.2
fetch_package sherpa-onnx k2-fsa/sherpa-onnx v1.13.8
# Keep the upstream source and binary checksums unchanged; use a local path
# for its pinned ONNX dependency instead of fetching another Git repository.
python3 - <<'PY'
from pathlib import Path
p = Path("Vendor/sherpa-onnx/Package.swift")
s = p.read_text()
old = '.package(url: "https://github.com/csukuangfj/onnxruntime-libs", exact: "1.28.2")'
new = '.package(path: "../onnxruntime-libs")'
if old in s:
    p.write_text(s.replace(old, new))
elif new not in s:
    raise SystemExit("Unexpected Sherpa package manifest; refusing to change dependency.")
PY
test -s Vendor/sherpa-onnx/swift-api-examples/SherpaOnnx.swift
