# Segurança

## Reportar uma vulnerabilidade
Abre um *security advisory* privado no GitHub (Security › Report a vulnerability). Não publiques detalhes numa issue pública.

## Notas sobre o módulo Rosto
- Reconhecimento facial **não é** tão forte como a palavra-passe ou o Touch ID. Não o uses para proteger o que, se perdido, não podes recuperar.
- O `sudo` com o rosto é opcional. Para o desativar: Definições do Rosto › sudo › Desativar, ou apaga a linha `pam_facenotch.so` de `/etc/pam.d/sudo_local`.
- O NotchLume nunca desativa o FileVault nem as proteções nativas do macOS.
- A palavra-passe do ecrã bloqueado é opcional e fica no Porta-chaves, à guarda do cofre (`vault/vault.c`). O cofre só responde à app assinada com o mesmo certificado e a partir da 1.1.3. Até à 1.1.2, um programa malicioso a correr na tua conta conseguia meter código dentro do NotchLume e chegar à palavra-passe guardada. A partir da 1.1.3, a app apaga esse registo antigo ao abrir e pede-te que a escrevas outra vez.
- Uma atualização do macOS pode quebrar as APIs privadas usadas para mostrar o aviso por cima do ecrã de bloqueio (SkyLight). Nesse caso o desbloqueio simplesmente não aparece; a palavra-passe continua a funcionar.
