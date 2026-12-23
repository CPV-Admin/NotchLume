#!/bin/bash
# Compila o NotchLume e monta dist/NotchLume.app (e dist/NotchLume.zip, para enviar a alguém).
# Uso: ./scripts/build-app.sh [--install]
#   --install  copia para /Applications e reabre o NotchLume.
# Assinatura: usa NOTCHLUME_SIGN_IDENTITY, senão a primeira identidade "Apple Development" ou
# "… Local Development" do porta-chaves, senão ad-hoc. Com uma identidade estável, as autorizações
# (Calendário, Automação) não se perdem a cada compilação.
set -euo pipefail
INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="NotchLume"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

echo "▸ A compilar (release)…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"

echo "▸ A montar $APP_NAME.app…"
rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$BIN/libNotchLumeMediaBridge.dylib" "$APP/Contents/Frameworks/libNotchLumeMediaBridge.dylib"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/NaoIncomodar.shortcut "$APP/Contents/Resources/NaoIncomodar.shortcut"
cp pam/facenotch-sudo.sh pam/rosto-remover.sh "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "▸ A gerar o ícone…"
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-icon.swift "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

IDENTITY="${NOTCHLUME_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  IDENTITY="$(echo "$IDS" | grep -m1 '"Apple Development' | awk '{print $2}' || true)"
  [[ -z "$IDENTITY" ]] && IDENTITY="$(echo "$IDS" | grep -m1 'Local Development"' | awk '{print $2}' || true)"
fi
IDENTITY="${IDENTITY:--}"
echo "▸ A assinar ($([[ "$IDENTITY" == "-" ]] && echo ad-hoc || echo "identidade $IDENTITY"))…"
codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/libNotchLumeMediaBridge.dylib"
OPTIONS=()
if [[ "$IDENTITY" != "-" ]]; then
  # O cofre da palavra-passe: sempre o mesmo ficheiro, para ela não se perder nas atualizações.
  ./scripts/build-vault.sh "$IDENTITY" "$APP/Contents/XPCServices/app.notchlume.vault.xpc"
  # NLVault é o que o cofre exige à app. Anda sempre com estas opções, que impedem outros programas de
  # meterem código dentro dela (e assim pedirem a palavra-passe em nome dela).
  plutil -insert NLVault -bool YES "$APP/Contents/Info.plist"
  OPTIONS=(--options library,restrict)
fi
# O .pkg instala tudo em nome do root: o que não for legível por todos, a app não consegue abrir.
chmod -R a+rX "$APP"
codesign --force --sign "$IDENTITY" ${OPTIONS[@]+"${OPTIONS[@]}"} --entitlements Resources/NotchLume.entitlements "$APP"
codesign --verify --deep --strict "$APP"

echo "▸ A criar o zip…"
ditto -c -k --keepParent "$APP" "$DIST/$APP_NAME.zip"

echo "✓ Pronto:"
echo "  $APP   (arrasta para a pasta Aplicações e abre)"
echo "  $DIST/$APP_NAME.zip   (a mesma app comprimida, para enviar)"

if [[ $INSTALL == 1 ]]; then
  echo "▸ A instalar em /Applications…"
  if [[ -e "/Applications/$APP_NAME.app" && ! -w "/Applications/$APP_NAME.app/Contents" ]]; then
    echo "✗ /Applications/$APP_NAME.app pertence ao root (instalado pelo .pkg). Gera o pacote com ./scripts/make-pkg.sh e instala-o." >&2
    exit 1
  fi
  pkill -x "$APP_NAME" 2>/dev/null || true
  for _ in {1..20}; do pgrep -x "$APP_NAME" >/dev/null || break; sleep 0.2; done
  rm -rf "/Applications/$APP_NAME.app"
  ditto "$APP" "/Applications/$APP_NAME.app"
  open "/Applications/$APP_NAME.app"
  echo "✓ Instalado e aberto."
fi
