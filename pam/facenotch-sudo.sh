#!/bin/bash
# Ativa/desativa o sudo com o rosto (NotchLume · Rosto) em /etc/pam.d/sudo_local. Corre como root.
#   facenotch-sudo.sh enable|disable|status
set -euo pipefail
LOCAL=/etc/pam.d/sudo_local
MODULE=/usr/local/lib/pam/pam_facenotch.so
LINE="auth       sufficient     $MODULE"

case "${1:-status}" in
  enable)
    [[ -f "$MODULE" ]] || { echo "Módulo em falta: $MODULE"; exit 1; }
    if [[ ! -f "$LOCAL" ]]; then
      if [[ -f /etc/pam.d/sudo_local.template ]]; then
        grep -v "pam_tid.so" /etc/pam.d/sudo_local.template > "$LOCAL" || true
      else
        echo "# sudo_local: local config file which survives system update and is included for sudo" > "$LOCAL"
      fi
    fi
    if ! grep -q "pam_facenotch.so" "$LOCAL"; then
      echo "$LINE" >> "$LOCAL"
    else
      sed -i '' -e "s|^#*[[:space:]]*auth.*pam_facenotch.so.*$|$LINE|" "$LOCAL"
    fi
    chown root:wheel "$LOCAL"; chmod 444 "$LOCAL"
    echo "sudo com o rosto ATIVADO."
    ;;
  disable)
    if [[ -f "$LOCAL" ]]; then
      chmod 644 "$LOCAL"
      sed -i '' -e '/pam_facenotch.so/d' "$LOCAL"
      chmod 444 "$LOCAL"
    fi
    echo "sudo com o rosto desativado."
    ;;
  status)
    grep -q "^auth.*pam_facenotch.so" "$LOCAL" 2>/dev/null && echo "ativo" || echo "inativo"
    ;;
esac
