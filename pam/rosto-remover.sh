#!/bin/bash
# Remove só o módulo Rosto do NotchLume: sudo com o rosto, módulo PAM, socket e dados faciais. Corre como root.
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "Corre com sudo."; exit 1; }

LW=/Library/Preferences/com.apple.loginwindow
if [[ "$(defaults read "$LW" LoginwindowText 2>/dev/null || true)" == NotchLume:* ]]; then
  defaults delete "$LW" LoginwindowText 2>/dev/null || true
fi

# sudo primeiro (nunca deixar o sudo_local a apontar para um módulo removido)
if [[ -f /etc/pam.d/sudo_local ]]; then
  chmod 644 /etc/pam.d/sudo_local
  sed -i '' -e '/pam_facenotch.so/d' /etc/pam.d/sudo_local
  chmod 444 /etc/pam.d/sudo_local
fi
rm -f /usr/local/lib/pam/pam_facenotch.so
rm -f /private/var/tmp/com.facenotch.*.sock

for home in /Users/*; do
  rm -rf "$home/Library/Application Support/FaceNotch" 2>/dev/null
done
echo "Dados do rosto removidos."
