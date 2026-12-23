#!/bin/bash
# Põe em <destino> o cofre da palavra-passe (app.notchlume.vault.xpc), assinado com <identidade>.
# Uso: ./scripts/build-vault.sh <identidade> <destino.xpc>
#
# O cofre tem de ser o MESMO ficheiro em todas as versões da app (o porquê está em vault/vault.c). Por isso
# só é compilado uma vez por certificado: a cópia assinada fica em ~/.notchlume-keys/cofre e é essa que segue
# nas versões seguintes. O de cada certificado que já publicou versões está fixado em vault/publicado.txt.
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="$1"; DEST="$2"
ID=app.notchlume.vault
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cdhash() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }

# Certificado que assina: o cofre só responde a uma app NotchLume assinada com ele.
cp /usr/bin/true "$TMP/amostra"
codesign --force --sign "$IDENTITY" --timestamp=none "$TMP/amostra" 2>/dev/null
codesign -d --extract-certificates="$TMP/cert" "$TMP/amostra" 2>/dev/null
[[ -s "$TMP/cert0" ]] || { echo "✗ Sem certificado não há cofre (assinatura ad-hoc)." >&2; exit 1; }
LEAF="$(shasum "$TMP/cert0" | cut -c1-40)"

# NLVault (no Info.plist da app, selado pela assinatura) só existe nas versões que não deixam entrar código
# alheio (ver build-app.sh). As anteriores têm o mesmo certificado, mas não essa proteção.
CALLER="identifier \"app.notchlume\" and certificate leaf = H\"$LEAF\" and info[NLVault] exists"
FLAGS=(-arch arm64 -Os -Wall -Wextra -Werror -Wno-deprecated-declarations -mmacosx-version-min=14.0
       -framework CoreFoundation -framework Security)
SOURCE="$({ cat vault/vault.c vault/Info.plist; echo "$CALLER ${FLAGS[*]}"; } | shasum -a 256 | cut -c1-64)"

KEEP="${NOTCHLUME_VAULT_DIR:-$HOME/.notchlume-keys/cofre}/$LEAF"
VAULT="$KEEP/$ID.xpc"
if [[ ! -d "$VAULT" || "$(cat "$KEEP/origem.sha256" 2>/dev/null)" != "$SOURCE" ]]; then
  VAULT="$TMP/$ID.xpc"
  mkdir -p "$VAULT/Contents/MacOS"
  cp vault/Info.plist "$VAULT/Contents/Info.plist"
  clang "${FLAGS[@]}" "-DNL_CALLER=\"${CALLER//\"/\\\"}\"" -o "$VAULT/Contents/MacOS/$ID" vault/vault.c
  strip -x "$VAULT/Contents/MacOS/$ID" 2>/dev/null
  # runtime: ninguém consegue meter código dentro do cofre nem ligar-lhe um depurador.
  codesign --force --sign "$IDENTITY" --identifier "$ID" --options runtime --timestamp=none "$VAULT" 2>/dev/null
fi

codesign --verify --strict -R="identifier \"$ID\" and certificate leaf = H\"$LEAF\"" "$VAULT"
PINNED="$(awk -v cert="$LEAF" '$1 == cert { print $2 }' vault/publicado.txt)"
if [[ -n "$PINNED" && "$PINNED" != "$(cdhash "$VAULT")" ]]; then
  echo "✗ Este cofre é diferente do que já foi publicado: quem atualizasse perdia a palavra-passe guardada." >&2
  echo "  Se vault/ mudou, desfaz a mudança. Se só mudou o Xcode, tira o cofre de um NotchLume.pkg publicado" >&2
  echo "  (Contents/XPCServices) e põe-no em $KEEP com o ficheiro origem.sha256 a dizer $SOURCE" >&2
  exit 1
fi
if [[ "$VAULT" != "$KEEP/$ID.xpc" ]]; then
  rm -rf "$KEEP"; mkdir -p "$KEEP"
  ditto "$VAULT" "$KEEP/$ID.xpc"
  echo "$SOURCE" > "$KEEP/origem.sha256"
fi
rm -rf "$DEST"; mkdir -p "$(dirname "$DEST")"
ditto "$KEEP/$ID.xpc" "$DEST"
echo "  cofre $(cdhash "$DEST")${PINNED:+ (o mesmo das versões publicadas)}"
