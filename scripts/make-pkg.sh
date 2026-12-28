#!/bin/bash
# Gera dist/NotchLume.pkg: NotchLume.app (com o módulo Rosto) + módulo PAM do sudo com o rosto.
# Uso: ./scripts/make-pkg.sh
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh >/dev/null
APP=dist/NotchLume.app
OUT=dist

echo "▸ Módulo PAM…"
clang -arch arm64 -arch arm64e -O2 -Wall -dynamiclib -mmacosx-version-min=14.0 \
      -o "$OUT/pam_facenotch.so" pam/pam_facenotch.c -lpam 2>&1 | grep -v arm64e || true
IDENTITY="${NOTCHLUME_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  IDENTITY="$(echo "$IDS" | grep -m1 '"Apple Development' | awk '{print $2}' || true)"
fi
codesign --force --sign "${IDENTITY:--}" --timestamp=none "$OUT/pam_facenotch.so"

echo "▸ Pacote…"
ROOT="$OUT/pkgroot"
rm -rf "$ROOT"
mkdir -p "$ROOT/Applications" "$ROOT/usr/local/lib/pam"
ditto "$APP" "$ROOT/Applications/NotchLume.app"
cp "$OUT/pam_facenotch.so" "$ROOT/usr/local/lib/pam/"
xattr -cr "$ROOT" 2>/dev/null || true
export COPYFILE_DISABLE=1
pkgbuild --analyze --root "$ROOT" "$OUT/components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$OUT/components.plist"
pkgbuild --root "$ROOT" --component-plist "$OUT/components.plist" --scripts pkg/scripts \
         --identifier app.notchlume.pkg --version 1.1.10 --install-location / "$OUT/NotchLume-component.pkg"
productbuild --distribution pkg/Distribution.xml --resources pkg/resources \
             --package-path "$OUT" "$OUT/NotchLume.pkg"
rm -rf "$ROOT" "$OUT/NotchLume-component.pkg" "$OUT/components.plist"
echo "✓ $OUT/NotchLume.pkg (precisa de administrador para instalar)"
