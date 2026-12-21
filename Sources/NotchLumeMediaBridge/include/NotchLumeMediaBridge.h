#ifndef NOTCHLUME_MEDIA_BRIDGE_H
#define NOTCHLUME_MEDIA_BRIDGE_H

/// Ponto de entrada chamado pelo /usr/bin/perl (instalado como XSUB via DynaLoader).
/// Lê comandos linha a linha do stdin e escreve o estado da reprodução em JSON (uma linha por evento) no stdout.
/// Termina quando o stdin chega ao fim (a app fechou o pipe).
void notchlume_media_stream(void);

#endif
