#!/bin/bash
set -euo pipefail
# Use the newest stable Xcode 27 patch on the runner, excluding beta/RC bundles.
XCODE_PATH="$(python3 - <<'PY'
import pathlib, re
candidates = []
for path in pathlib.Path('/Applications').glob('Xcode_*.app'):
    match = re.fullmatch(r'Xcode_(27(?:\.\d+)*)\.app', path.name)
    if match:
        version = tuple(int(n) for n in match.group(1).split('.'))
        candidates.append((version, str(path / 'Contents/Developer')))
if not candidates:
    raise SystemExit('Stable Xcode 27 is required. Use the xcode-27 runner image.')
print(max(candidates)[1])
PY
)"
sudo xcode-select --switch "$XCODE_PATH"
xcodebuild -version
for platform in iphoneos iphonesimulator; do
  sdk="$(xcrun --sdk "$platform" --show-sdk-version)"
  echo "$platform SDK: $sdk"
  if [[ "${sdk%%.*}" != 27 ]]; then
    echo "Expected iOS SDK 27.x for $platform, found $sdk." >&2
    exit 1
  fi
done
