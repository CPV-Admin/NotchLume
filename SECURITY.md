# Segurança

## Reportar uma vulnerabilidade
Abre um *security advisory* privado no GitHub (Security › Report a vulnerability). Não publiques detalhes numa issue pública.

## Notas sobre o módulo Rosto
- Reconhecimento facial **não é** tão forte como a palavra-passe ou o Touch ID. Não o uses para proteger o que, se perdido, não podes recuperar.
- O `sudo` com o rosto é opcional. Para o desativar: Definições do Rosto › sudo › Desativar, ou apaga a linha `pam_facenotch.so` de `/etc/pam.d/sudo_local`.
- O NotchLume nunca desativa o FileVault nem as proteções nativas do macOS.
- Uma atualização do macOS pode quebrar as APIs privadas usadas para mostrar o aviso por cima do ecrã de bloqueio (SkyLight). Nesse caso o desbloqueio simplesmente não aparece; a palavra-passe continua a funcionar.
