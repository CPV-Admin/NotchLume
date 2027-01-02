# NotchLume

**O notch do teu MacBook, finalmente útil.** Uma app nativa (Swift + SwiftUI) que transforma o notch num painel
vivo: música com letras, volume, bateria, partilha de ficheiros com o telemóvel, desbloqueio com o rosto e muito mais.

> Feita para **MacBooks com notch e chip Apple Silicon**, com macOS 14 ou mais recente.
> Funciona melhor em Macs **com notch** (MacBook Pro/Air recentes). Em ecrãs sem notch (ou com a barra de menus cheia) aparece como uma pílula ao centro, mas a experiência não é a pensada.

## O que faz

| | |
|---|---|
| 🎵 **Música** | Capa, controlos e **letras sincronizadas** (Apple Music, Spotify, YouTube Music no browser…). Próximas músicas da fila, com um clique para as tocar (YouTube Music). Várias fontes ao mesmo tempo. |
| 🔊 **Volume e saída de som** | Volume do Mac e de cada app, escolha da saída, avisos de volume/brilho no próprio notch. |
| 🎧 **Fones** | Nome, Emparelhar/Ligar e bateria L/C/R. |
| 📤 **Prateleira** | Arrasta ficheiros para o notch; AirDrop e **envio para o Android na mesma rede**. |
| 🙂 **Rosto** *(módulo)* | Desbloqueia apps, o ecrã e o `sudo` com o rosto, com prova de vida. Tudo local. |
| ☀️ **Hoje** | Relógio, tempo, calendário, bateria do Mac e dos acessórios. |
| ⏱️ **Foco** | Pomodoro, cronómetro com voltas, notas rápidas, gravação de ecrã, encomendas a caminho. |
| 📊 **Monitor do Sistema** | Janela própria com CPU por núcleo, memória e swap, rede, discos e processos agrupados por app, com pesquisa. Abre em Sistema › MONITOR. Tudo lido no Mac, nada é enviado. |
| ⭕ **Anel de ferramentas** | Arrasta um ficheiro, carrega em ⌥ e larga numa fatia: converter (automático, para o formato que escolheres), comprimir, redimensionar, tirar o fundo, copiar texto, juntar PDF, zip, AirDrop… Sem ficheiro, segura ⌥⌘. Ações e formatos mudam-se em Definições › Anel. Tudo feito no Mac. |
| 🫥 **Ícones da barra recolhidos** | Uma seta esconde os ícones da barra de menus, e também os do macOS se quiseres. Clica nela para abrir um menu flutuante com as apps. Precisa do macOS 27; liga-se em Definições › Aparência. |
| 🖥️ **Vários monitores** | O notch também nos monitores externos, com uma barra preta no topo como a do Mac, também com apps em ecrã inteiro (em Definições › Aparência). |

Cada módulo liga e desliga nas Definições. O que está desligado não corre.

## Requisitos
- MacBook com **Apple Silicon** (M1 ou mais recente). **Não há versão Intel**: o reconhecimento facial usa o Apple Neural Engine.
- macOS 14 (Sonoma) ou mais recente.
- Recomendado: Mac com notch. Sem notch funciona, mas é um segundo plano.

## Instalar

**Pacote (recomendado):** descarrega `NotchLume.pkg` em [Releases](../../releases) e abre-o. Pede a palavra-passe de administrador
(o módulo do `sudo` com o rosto instala-se em `/usr/local/lib/pam`). O pacote ainda não é notarizado: na primeira vez, **Definições do Sistema › Privacidade e Segurança › Abrir Mesmo Assim**.

**A partir do código:**
```bash
git clone https://github.com/CPV-Admin/NotchLume && cd NotchLume
./scripts/build-app.sh --install     # compila, assina e instala em /Applications
./scripts/make-pkg.sh                # gera dist/NotchLume.pkg
```
Precisa de Xcode (Swift 5.10+). Para as autorizações não se perderem a cada compilação, assina com uma identidade estável (`NOTCHLUME_SIGN_IDENTITY`).

## Autorizações (todas pedidas só quando precisas)
| Autorização | Para quê |
|---|---|
| Acessibilidade | Teclas de volume/brilho, ecrã inteiro, desbloqueio do ecrã bloqueado |
| Calendário | Próximos eventos |
| Câmara | Só no módulo **Rosto** e no espelho. Só liga durante a verificação |
| Bluetooth | Detetar e ligar fones |
| Rede Local | Partilha de ficheiros com o telemóvel |
| Automação | Controlar o YouTube Music/Brave por JavaScript (opcional) |

## Privacidade
- Tudo é processado **no teu Mac**. Não há contas, nem telemetria.
- O rosto fica num ficheiro local (modo 0600); nada sai do computador. A palavra-passe do ecrã bloqueado (opcional) fica no Porta-chaves do macOS e não se perde quando atualizas a app.
- Pedidos à rede: letras (LRCLIB, só título/artista/álbum/duração), tempo (Open-Meteo, localização arredondada a ~1 km) e, se ativares, tracking de encomendas.
- A partilha de ficheiros só aceita ligações da **mesma rede local** e é cifrada (P-256 + AES-GCM). Cada pedido tem de ser aceite à mão.

## Segurança do módulo Rosto
O módulo Rosto mexe em coisas sensíveis (`sudo`, ecrã de bloqueio). O que foi feito:
- Nunca guarda palavras-passe em texto simples nem as escreve em logs.
- A palavra-passe do ecrã bloqueado está à guarda de um pequeno serviço dentro da app ([`vault/`](vault)), que só a entrega ao NotchLume assinado com o mesmo certificado.
- A app recusa código de outros programas, para que nenhum possa pedir a palavra-passe em nome dela.
- O `sudo` com o rosto é opcional, e se o rosto falhar ou for ambíguo, volta à palavra-passe normal.
- O módulo PAM só confia num executável do NotchLume com dono *root*; rejeita qualquer outro processo.
- Prova de vida (piscar/virar a cabeça), deteção de mãos/ecrãs e flash de cores contra fotos e vídeos.
- **Não é um substituto da palavra-passe do macOS nem do FileVault.** Lê [SECURITY.md](SECURITY.md).

## Encomendas com o 17TRACK

Podes guardar códigos e abrir o seguimento no navegador sem configurar uma chave. Para receberes atualizações automáticas na edição pública, usa uma chave da tua própria conta de API.

1. Abre o [painel da API do 17TRACK](https://admin.17track.net/api/dashboard) e inicia sessão. Se ainda não tiveres conta de API, cria uma no 17TRACK.
2. Em **Settings**, copia a **Security Key**. Consulta o [guia oficial](https://plus.17track.net/docs/guides/authentication) para saberes como gerir a chave e a quota.
3. No notch, abre **Encomendas** pelo ícone da caixa. Cola a chave no campo **A tua chave 17TRACK** e escolhe **Guardar**. Também podes usar **Energia → Definições → Módulos → Encomendas a caminho**.
4. Adiciona o código de seguimento com **+**. A app envia o código e a transportadora, quando indicada, ao 17TRACK. As consultas usam a quota da tua conta. A primeira atualização pode demorar.
5. O botão **Localizar** (a bússola, ao passar o rato na encomenda) abre a encomenda no site da própria transportadora. Quando esse site não aceita o código no link, a app copia-o para o colares. Só vai ao 17TRACK se não souber qual é a transportadora.

A chave fica no Porta-chaves do Mac. Usa **Substituir** para mudar de chave ou **Remover** para parar as consultas automáticas. A remoção local mantém os códigos e não revoga a chave no 17TRACK. Se o serviço recusar um pedido, confirma a chave e a quota no painel. Nunca coloques a chave no site de demonstração, em capturas ou no repositório.

## NotchShare (Android)
Em [`android-share/`](android-share) há uma app Android pequena só para a **partilha de ficheiros Mac ↔ telemóvel** (rede local, cifrada, com pop-up de aceitar/recusar). Compila com `./gradlew assembleRelease` ou descarrega o APK em Releases.

## Documentação técnica
[docs/ARQUITETURA.md](docs/ARQUITETURA.md) descreve a estrutura do código, o protocolo da partilha e as decisões de desenho.

## Licença e créditos
**Apache License 2.0**, com a obrigação de **manter o ficheiro [NOTICE](NOTICE) e os créditos do autor** em qualquer redistribuição ou obra derivada.
Podes usar, alterar e partilhar à vontade, desde que o crédito fique à vista, no formato **"Gui - NotchLume"**. Ver [LICENSE](LICENSE) e [NOTICE](NOTICE).

O NotchLume não é afiliado à Apple. "MacBook" e "Apple" são marcas dos respetivos donos.
