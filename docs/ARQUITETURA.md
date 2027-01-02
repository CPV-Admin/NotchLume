# NotchLume — notas técnicas

App nativa (Swift + SwiftUI, macOS 14+) que vive no notch do MacBook. Em ecrãs sem notch aparece como uma pílula ao centro da barra de menus.

## Instalar
```bash
./scripts/build-app.sh            # só compila para dist/
./scripts/build-app.sh --install  # compila, instala em /Applications e reabre
```
Assina com uma identidade estável do porta-chaves (`NOTCHLUME_SIGN_IDENTITY`, ou a primeira "Apple Development"/"… Local Development"), para as autorizações de Calendário, Acessibilidade e Automação não se perderem a cada compilação.
Gera `dist/NotchLume.app` (arrasta para a pasta Aplicações e abre) e `dist/NotchLume.zip` (a mesma app, para enviar a alguém).
Sem assinatura Developer ID: num Mac de outra pessoa, na primeira vez é preciso clicar com o botão direito na app › Abrir (ou Definições do Sistema › Privacidade e Segurança › Abrir na mesma).

## Usar
- Passar o rato pelo notch (ou clicar) abre; sair recolhe. Clique direito: Definições / Sair.
- Arrastar ficheiros para o notch abre a Prateleira.
- URLs (para Atalhos ou atalhos de teclado): `open notchlume://alternar`, `notchlume://abrir/musica|hoje|prateleira|foco|pomodoro|cronometro|notas`, `notchlume://cronometro/alternar|volta|zerar`, `notchlume://fechar`, `notchlume://definicoes`.
- **Hoje**: relógio, tempo (Open-Meteo; só sai a localização arredondada a ~1 km), próximos eventos do calendário (com botão para entrar em videochamadas Zoom/Meet/Teams), bateria do Mac e dos dispositivos Bluetooth (AirPods: esq./dir./caixa), volume e brilho.
- **Ecrã inteiro**: com uma app em ecrã inteiro, a bateria fica sempre à volta do notch (amarelo em Pouca Energia, verde a carregar, branco no resto). Usa `AXFullScreen` se houver Acessibilidade; senão, a geometria das janelas.
- **Avisos no notch fechado** (com percentagem): volume/silêncio, brilho do ecrã, brilho do teclado (só se houve teclado/rato nos últimos 3 s, para ignorar o apagar automático), carregador ligado e bateria fraca (20 %/10 %), auscultadores ou AirPods ligados (com a bateria).
- **Esconder os avisos do macOS** (Definições › Módulos): o NotchLume apanha as teclas de volume, silêncio e brilho e mostra só o aviso no notch (⌥⇧ + tecla = passos finos). Precisa de Acessibilidade. Com o notch aberto, as teclas vão para o macOS.
- **Foco**: Pomodoro ou cronómetro com voltas; o que estiver a contar aparece à volta do notch.
- **Encomendas** — A edição pública usa apenas a API 2.4 do 17TRACK para as atualizações automáticas. A chave pessoal fica no Porta-chaves do Mac. Sem chave, os códigos podem ser guardados e abertos no navegador. [Guia de configuração](../README.md#encomendas-com-o-17track).

## Arquitetura
- `Notch/` — `NotchPanel` (NSPanel sem bordas, não ativável, nível statusBar+1), `NotchGeometry` (safeAreaInsets + auxiliaryTopLeft/RightArea), `NotchController` (monitores de rato globais/locais, zona ativa, passa os cliques para a barra de menus quando o rato está fora).
- Várias fontes de áudio ao mesmo tempo (ex.: Música + YouTube no browser): setas ‹ › e contador "1/2" no canto do leitor; clicar no contador mostra a lista de todas. Os comandos vão para a fonte mostrada.
- `Music/` — `MediaRemoteAdapterBackend` corre `/usr/bin/perl` com `libNotchLumeMediaBridge.dylib` (alvo `NotchLumeMediaBridge`, Objective‑C): o MediaRemote só responde a processos da Apple desde o macOS 15.4. Alternativa automática: `AppleScriptBackend` (Música/Spotify).
- `NotchLumeMonitor` (alvo à parte) — coletores (`host_processor_info`, `vm_statistics64`, `getifaddrs`, `libproc`), um só ciclo de amostragem fora da thread principal e a janela. Só mede enquanto a janela está à vista; o histórico fica em memória.
- `NotchLumeRing` (alvo à parte) — conversões (ImageIO, AVFoundation, PDFKit, Vision, `afconvert`, `textutil`) e a lista de ações configurável. Escreve sempre um ficheiro novo ao lado do original. A janela e os gatilhos estão em `NotchLume/Ring`.
- `NotchLumeMenuBarShim` (alvo à parte) — liga à MenuBarClientCore, privada, para recolher os ícones da barra de menus. Nada fica gravado: o macOS repõe tudo quando a app termina. Se a Apple fechar este acesso, a app avisa e deixa a barra como está.
- `MenuBar/` — `MenuBarHider` (seta e estado), `MenuBarReader` (lê ícones e menus das apps por Acessibilidade) e `MenuBarDrawer` (menu flutuante). Os menus das apps são copiados para abrir no monitor do clique; as que abrem uma janela própria fazem-no no sítio do ícone.
- `Audio/` — CoreAudio: lista `kAudioHardwarePropertyDevices` com streams de saída, muda `kAudioHardwarePropertyDefaultOutputDevice`, volume.
- `Widgets/SystemStatus.swift` — bateria (IOKit), Bluetooth (`system_profiler`), brilho (DisplayServices), calendário (EventKit), avisos (`HUDCenter`), cronómetro. `MediaKeyInterceptor.swift` — CGEventTap para as teclas de média.
- `Widgets/` — Prateleira (arrastar/largar, AirDrop), Foco (Pomodoro), Notas (gravadas em `~/Library/Application Support/NotchLume/notas.txt`).
- `Settings/` — preferências em UserDefaults e janela de Definições.
- `vault/` — cofre: serviço XPC mínimo, em C, que guarda segredos no Porta-chaves (na app, `NotchLumeFace/Vault.swift`). Sem um certificado da Apple, o macOS só deixa ler um registo ao executável exato (cdhash) que o guardou, e a palavra-passe perdia-se em cada atualização. Por isso o cofre é o mesmo ficheiro em todas as versões (`scripts/build-vault.sh`; o já publicado está fixado em `vault/publicado.txt`) e só responde à app assinada com o mesmo certificado.


## Partilha de ficheiros com o telemóvel (Android)

Ao estilo do AirDrop, só na mesma rede Wi‑Fi. No Mac: Prateleira › **Telemóvel**. No telemóvel: folha de partilha › **Enviar para o Mac** (ou separador Partilhar da ilha).
- **Descoberta**: Bonjour `_notchlume._tcp` (Mac: `NWListener`/`NWBrowser`; Android: `NsdManager`). Só aceita ligações de endereços locais.
- **Segurança**: ECDH P‑256 efémero + HKDF‑SHA256 + AES‑256‑GCM, e cada envio tem de ser aceite no outro lado. Sem códigos: a app é para uso pessoal, não publicada. Fica guardado um segredo por dispositivo (Mac: `~/Library/Application Support/NotchLume/Partilha/dispositivos.json`, só legível por ti).
- **Receber**: pop-up no notch (nome, ficheiros, tamanho) com Aceitar/Recusar; guarda em Transferências (ficheiro escondido até acabar) e junta à Prateleira. No Android, pop-up pela ilha, por cima de outras apps ou notificação; guarda em Transferências.
- **Código**: Mac `Sources/NotchLumeShare` (+ `Share/` na app, testes em `Tests/NotchLumeShareTests`); Android `ShareCore.kt` (sem dependências de Android, com testes JVM e os mesmos vetores), `ShareService.kt`, `SharePopup.kt`, `ShareActivity.kt`.
- **macOS**: pede a autorização de **Rede Local** (Definições › Privacidade e Segurança › Rede Local). Redes com isolamento de clientes (eduroam, hotéis) bloqueiam a descoberta: usa o hotspot do telemóvel.

**NotchShare** (`android-share/`) é a app Android só com a partilha (sem ilha, música, etc.): `cd android-share && ./gradlew assembleDebug`. Usa o mesmo código e protocolo da app grande.
