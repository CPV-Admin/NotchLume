// Ponte para o framework privado MediaRemote.
//
// Desde o macOS 15.4, o MediaRemote só devolve informação de "a tocar agora" a processos
// assinados pela Apple. O /usr/bin/perl é um desses processos e consegue carregar bibliotecas
// dinâmicas através do DynaLoader. A app NotchLume arranca o perl com esta biblioteca e fala com ela
// por pipes: comandos no stdin, estado em JSON no stdout (uma linha por mensagem).
//
// Modo "várias fontes" (por defeito): lista todas as apps que estão a reproduzir (Música, browsers,
// Spotify…), cada uma com a sua faixa, estado e capa, e envia comandos a uma fonte específica.
// Modo "uma fonte" (NOTCHLUME_MODE=single): só a app que o sistema considera ativa. A app usa-o
// automaticamente se o modo de várias fontes falhar numa versão do macOS diferente.
//
// Mensagens emitidas:
//   {"type":"ready","mode":"multi"|"single"}
//   {"type":"sources","active":"<id>","items":[{id,title,artist,album,duration,elapsed,timestamp,rate,playing,bundle,name}]}
//   {"type":"artwork","id":"<id>","data":"<base64>"}   (sem "data" = sem capa)
// Comandos recebidos:
//   cmd <id> toggle|play|pause|next|previous      seek <id> <segundos>      refresh

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <math.h>
#import <stdio.h>
#import <unistd.h>
#import "NotchLumeMediaBridge.h"

@interface NSObject (NotchLumeMRPlayerPath)
- (instancetype)initWithOrigin:(id)origin client:(id)client player:(id)player;
@end

typedef void (*MRGetNowPlayingInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, CFDictionaryRef);
typedef void (*MRSetElapsedTimeFn)(double);
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef void (*MRGetClientsFn)(dispatch_queue_t, void (^)(NSArray *));
typedef CFStringRef (*MRClientGetStringFn)(id);
typedef int (*MRClientGetPIDFn)(id);
typedef id (*MRGetLocalOriginFn)(void);
typedef void (*MRGetInfoForPlayerFn)(id, Boolean, dispatch_queue_t, void (^)(CFDictionaryRef, void *));
typedef void (*MRGetStateForPlayerFn)(id, dispatch_queue_t, void (^)(unsigned int));
typedef Boolean (*MRSendCommandToPlayerFn)(int, CFDictionaryRef, id, unsigned int, dispatch_queue_t, void (^)(id));

// Valores de MRMediaRemoteCommand
enum { kCmdPlay = 0, kCmdPause = 1, kCmdToggle = 2, kCmdNext = 4, kCmdPrevious = 5, kCmdAdvanceShuffle = 6, kCmdAdvanceRepeat = 7, kCmdSeekToPosition = 24 };

static MRGetNowPlayingInfoFn sGetInfo;
static MRGetIsPlayingFn sGetIsPlaying;
static MRRegisterFn sRegister;
static MRSendCommandFn sSendCommand;
static MRSetElapsedTimeFn sSetElapsed;
static MRGetClientFn sGetClient;
static MRGetClientsFn sGetClients;
static MRClientGetStringFn sClientBundleID;
static MRClientGetStringFn sClientParentBundleID;
static MRClientGetStringFn sClientDisplayName;
static MRClientGetPIDFn sClientPID;
static MRGetLocalOriginFn sGetLocalOrigin;
static MRGetInfoForPlayerFn sGetInfoForPlayer;
static MRGetStateForPlayerFn sGetStateForPlayer;
static MRSendCommandToPlayerFn sSendToPlayer;

static BOOL sMultiMode;
static NSString *kTitle, *kArtist, *kAlbum, *kDuration, *kElapsed, *kTimestamp, *kRate, *kArtwork, *kOptionPosition, *kShuffle, *kRepeat;

static NSMutableDictionary<NSString *, NSData *> *sLastArtwork;   // id -> última capa enviada
static NSMutableDictionary<NSString *, NSString *> *sArtworkTrack; // id -> faixa a que pertence a capa enviada
static NSMutableDictionary<NSString *, id> *sPlayerPaths;         // id -> MRPlayerPath
static BOOL sRefreshScheduled;
static BOOL sRefreshRunning;
static BOOL sRefreshPending;
static NSMutableData *sStdinBuffer;

static void scheduleRefresh(void);

static void emit(NSDictionary *payload) {
    NSData *json = nil;
    // O JSON não aceita alguns valores e avisa com uma exceção: perde-se a mensagem, nunca o processo.
    @try {
        json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    } @catch (NSException *exception) {
        json = nil;
    }
    if (json == nil) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static NSString *stringKey(void *handle, const char *symbol, NSString *fallback) {
    CFStringRef *ptr = (CFStringRef *)dlsym(handle, symbol);
    if (ptr != NULL && *ptr != NULL) return (__bridge NSString *)*ptr;
    return fallback;
}

static id jsonString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if (value == nil || value == [NSNull null]) return @"";
    return [value description];
}

/// Emissões em direto e separadores privados do browser dão durações infinitas, que o JSON não aceita.
static NSNumber *jsonNumber(id value, double fallback) {
    if ([value isKindOfClass:[NSNumber class]] && isfinite([value doubleValue])) return value;
    return @(fallback);
}

static NSString *bundleOf(id client) {
    if (client == nil || sClientBundleID == NULL) return nil;
    CFStringRef parent = sClientParentBundleID ? sClientParentBundleID(client) : NULL;
    CFStringRef own = sClientBundleID(client);
    return (__bridge NSString *)(parent ?: own);
}

static NSString *idOf(id client) {
    if (client == nil) return nil;
    int pid = sClientPID ? sClientPID(client) : 0;
    NSString *bundle = sClientBundleID ? (__bridge NSString *)sClientBundleID(client) : nil;
    return [NSString stringWithFormat:@"%d:%@", pid, bundle ?: @"?"];
}

/// Constrói a entrada de uma fonte; nil se não tiver nada para mostrar.
static NSMutableDictionary *entryFrom(NSString *sourceID, NSDictionary *info, BOOL playing, NSString *bundle, NSString *name) {
    NSString *title = jsonString(info[kTitle]);
    NSString *artist = jsonString(info[kArtist]);
    if (title.length == 0 && artist.length == 0) return nil;
    NSDate *ts = info[kTimestamp];
    NSMutableDictionary *e = [NSMutableDictionary dictionary];
    e[@"id"] = sourceID;
    e[@"title"] = title;
    e[@"artist"] = artist;
    e[@"album"] = jsonString(info[kAlbum]);
    e[@"duration"] = jsonNumber(info[kDuration], 0);
    e[@"elapsed"] = jsonNumber(info[kElapsed], 0);
    e[@"rate"] = jsonNumber(info[kRate], playing ? 1 : 0);
    BOOL validDate = [ts isKindOfClass:[NSDate class]] && isfinite(ts.timeIntervalSince1970);
    e[@"timestamp"] = @(validDate ? ts.timeIntervalSince1970 : [NSDate date].timeIntervalSince1970);
    e[@"playing"] = @(playing);
    e[@"shuffle"] = jsonNumber(info[kShuffle], 0);
    e[@"repeat"] = jsonNumber(info[kRepeat], 0);
    e[@"bundle"] = bundle ?: @"";
    e[@"name"] = name ?: @"";
    return e;
}

static void emitArtworkIfChanged(NSString *sourceID, NSDictionary *info) {
    NSData *art = info[kArtwork];
    if (![art isKindOfClass:[NSData class]] || art.length == 0) art = nil;
    NSData *last = sLastArtwork[sourceID];
    NSString *track = [NSString stringWithFormat:@"%@|%@", jsonString(info[kTitle]), jsonString(info[kArtist])];
    if (art == nil && last == nil) return;
    if (art != nil && last != nil && [art isEqualToData:last]) return;
    // Alguns browsers só enviam a capa em algumas leituras: mantém-na enquanto a faixa for a mesma.
    if (art == nil && [sArtworkTrack[sourceID] isEqualToString:track]) return;
    if (art) {
        sLastArtwork[sourceID] = art;
        sArtworkTrack[sourceID] = track;
        emit(@{ @"type": @"artwork", @"id": sourceID, @"data": [art base64EncodedStringWithOptions:0] });
    } else {
        [sLastArtwork removeObjectForKey:sourceID];
        [sArtworkTrack removeObjectForKey:sourceID];
        emit(@{ @"type": @"artwork", @"id": sourceID });
    }
}

// MARK: Modo de várias fontes

static void refreshMulti(void) {
    if (sRefreshRunning) { sRefreshPending = YES; return; }
    sRefreshRunning = YES;
    dispatch_queue_t q = dispatch_get_main_queue();
    id origin = sGetLocalOrigin();
    sGetClients(q, ^(NSArray *clients) {
        dispatch_group_t group = dispatch_group_create();
        NSMutableArray<NSMutableDictionary *> *items = [NSMutableArray array];
        NSMutableDictionary<NSString *, id> *paths = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        __block NSString *activeID = nil;

        if (sGetClient != NULL) {
            dispatch_group_enter(group);
            sGetClient(q, ^(id client) {
                activeID = idOf(client);
                dispatch_group_leave(group);
            });
        }

        Class pathClass = NSClassFromString(@"MRPlayerPath");
        for (id client in ([clients isKindOfClass:[NSArray class]] ? clients : @[])) {
            NSString *sourceID = idOf(client);
            if (sourceID == nil || [seen containsObject:sourceID]) continue;
            [seen addObject:sourceID];
            id path = [[pathClass alloc] initWithOrigin:origin client:client player:nil];
            if (path == nil) continue;
            paths[sourceID] = path;
            NSString *bundle = bundleOf(client);
            NSString *name = sClientDisplayName ? (__bridge NSString *)sClientDisplayName(client) : nil;

            dispatch_group_enter(group);
            sGetInfoForPlayer(path, YES, q, ^(CFDictionaryRef raw, void *error) {
                NSDictionary *info = raw ? [(__bridge NSDictionary *)raw copy] : @{};
                sGetStateForPlayer(path, q, ^(unsigned int state) {
                    // 1 = a reproduzir, 2 = em pausa, 3 = parado
                    NSMutableDictionary *e = entryFrom(sourceID, info, state == 1, bundle, name);
                    if (e) {
                        [items addObject:e];
                        emitArtworkIfChanged(sourceID, info);
                    }
                    dispatch_group_leave(group);
                });
            });
        }

        dispatch_group_notify(group, q, ^{
            sPlayerPaths = paths;
            // Esquece capas de fontes que desapareceram.
            NSMutableSet *gone = [NSMutableSet setWithArray:sLastArtwork.allKeys];
            for (NSDictionary *e in items) [gone removeObject:e[@"id"]];
            for (NSString *k in gone) {
                [sLastArtwork removeObjectForKey:k];
                [sArtworkTrack removeObjectForKey:k];
            }
            // Ordem estável (pela ordem do sistema), para as setas não baralharem.
            NSMutableArray *ordered = [NSMutableArray array];
            for (id client in clients) {
                NSString *cid = idOf(client);
                for (NSDictionary *e in items) if ([e[@"id"] isEqualToString:cid]) { [ordered addObject:e]; break; }
            }
            emit(@{ @"type": @"sources", @"active": activeID ?: @"", @"items": ordered });
            sRefreshRunning = NO;
            if (sRefreshPending) {
                sRefreshPending = NO;
                scheduleRefresh();
            }
        });
    });
}

// MARK: Modo de uma fonte (compatibilidade)

static void refreshSingle(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    sGetInfo(q, ^(CFDictionaryRef raw) {
        NSDictionary *info = raw ? [(__bridge NSDictionary *)raw copy] : @{};
        sGetIsPlaying(q, ^(Boolean playing) {
            void (^finish)(NSString *, NSString *) = ^(NSString *bundle, NSString *name) {
                NSString *sourceID = @"now";
                NSMutableDictionary *e = entryFrom(sourceID, info, playing, bundle, name);
                if (e) emitArtworkIfChanged(sourceID, info);
                else [sLastArtwork removeObjectForKey:sourceID];
                emit(@{ @"type": @"sources", @"active": e ? sourceID : @"", @"items": e ? @[e] : @[] });
            };
            if (sGetClient != NULL) {
                sGetClient(q, ^(id client) {
                    NSString *name = (client && sClientDisplayName) ? (__bridge NSString *)sClientDisplayName(client) : nil;
                    finish(bundleOf(client), name);
                });
            } else {
                finish(nil, nil);
            }
        });
    });
}

static void refreshNow(void) {
    if (sMultiMode) refreshMulti(); else refreshSingle();
}

static void scheduleRefresh(void) {
    if (sRefreshScheduled) return;
    sRefreshScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(80 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        sRefreshScheduled = NO;
        refreshNow();
    });
}

// MARK: Comandos

static int commandCode(NSString *name) {
    if ([name isEqualToString:@"play"]) return kCmdPlay;
    if ([name isEqualToString:@"pause"]) return kCmdPause;
    if ([name isEqualToString:@"toggle"]) return kCmdToggle;
    if ([name isEqualToString:@"next"]) return kCmdNext;
    if ([name isEqualToString:@"previous"]) return kCmdPrevious;
    if ([name isEqualToString:@"shuffle"]) return kCmdAdvanceShuffle;
    if ([name isEqualToString:@"repeat"]) return kCmdAdvanceRepeat;
    return -1;
}

static void handleCommand(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *verb = parts.firstObject;
    if ([verb isEqualToString:@"refresh"]) { refreshNow(); return; }

    if ([verb isEqualToString:@"cmd"] && parts.count >= 3) {
        int code = commandCode(parts[2]);
        if (code < 0) return;
        NSString *target = parts[1];
        id path = sMultiMode ? sPlayerPaths[target] : nil;
        if (path != nil && sSendToPlayer != NULL) {
            sSendToPlayer(code, NULL, path, 0, dispatch_get_main_queue(), ^(id result) { scheduleRefresh(); });
            emit(@{ @"type": @"log", @"message": [NSString stringWithFormat:@"cmd %@ -> %@", parts[2], target] });
        } else if (sMultiMode && ![target isEqualToString:@"now"]) {
            // Fonte pedida não está no mapa (lista acabada de mudar): atualiza e tenta só essa fonte.
            // Nunca cai no "a reproduzir" geral, que mandaria o comando para outra app (ex.: um vídeo no Brave).
            emit(@{ @"type": @"log", @"message": [NSString stringWithFormat:@"cmd %@ -> %@ sem caminho; a atualizar", parts[2], target] });
            refreshNow();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                id retry = sPlayerPaths[target];
                if (retry != nil && sSendToPlayer != NULL) {
                    sSendToPlayer(code, NULL, retry, 0, dispatch_get_main_queue(), ^(id result) { scheduleRefresh(); });
                    emit(@{ @"type": @"log", @"message": [NSString stringWithFormat:@"cmd %@ -> %@ (2.ª tentativa)", parts[2], target] });
                } else {
                    emit(@{ @"type": @"log", @"message": [NSString stringWithFormat:@"cmd %@ -> %@ ignorado: fonte desapareceu", parts[2], target] });
                }
            });
        } else {
            sSendCommand(code, NULL);
        }
    } else if ([verb isEqualToString:@"seek"] && parts.count >= 3) {
        double position = parts[2].doubleValue;
        id path = sMultiMode ? sPlayerPaths[parts[1]] : nil;
        if (path != nil && sSendToPlayer != NULL && kOptionPosition != nil) {
            NSDictionary *options = @{ kOptionPosition: @(position) };
            sSendToPlayer(kCmdSeekToPosition, (__bridge CFDictionaryRef)options, path, 0, dispatch_get_main_queue(),
                          ^(id result) { scheduleRefresh(); });
        } else if (sSetElapsed != NULL) {
            sSetElapsed(position);
        }
    }
    scheduleRefresh();
}

static void startStdinReader(void) {
    sStdinBuffer = [NSMutableData data];
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        char buf[4096];
        ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
        if (n <= 0) exit(0); // a app fechou o pipe: termina
        [sStdinBuffer appendBytes:buf length:(NSUInteger)n];
        NSData *newline = [NSData dataWithBytes:"\n" length:1];
        while (true) {
            NSRange nl = [sStdinBuffer rangeOfData:newline options:0 range:NSMakeRange(0, sStdinBuffer.length)];
            if (nl.location == NSNotFound) break;
            NSData *lineData = [sStdinBuffer subdataWithRange:NSMakeRange(0, nl.location)];
            [sStdinBuffer replaceBytesInRange:NSMakeRange(0, nl.location + 1) withBytes:NULL length:0];
            NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
            line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (line.length > 0) handleCommand(line);
        }
    });
    dispatch_resume(src);
    static dispatch_source_t keep;
    keep = src;
}

void notchlume_media_stream(void) {
    @autoreleasepool {
        void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (mr == NULL) {
            emit(@{ @"type": @"error", @"message": @"MediaRemote indisponível" });
            exit(2);
        }
        sGetInfo = (MRGetNowPlayingInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
        sGetIsPlaying = (MRGetIsPlayingFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        sRegister = (MRRegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
        sSendCommand = (MRSendCommandFn)dlsym(mr, "MRMediaRemoteSendCommand");
        sSetElapsed = (MRSetElapsedTimeFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
        sGetClient = (MRGetClientFn)dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
        sGetClients = (MRGetClientsFn)dlsym(mr, "MRMediaRemoteGetNowPlayingClients");
        sClientBundleID = (MRClientGetStringFn)dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
        sClientParentBundleID = (MRClientGetStringFn)dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
        sClientDisplayName = (MRClientGetStringFn)dlsym(mr, "MRNowPlayingClientGetDisplayName");
        sClientPID = (MRClientGetPIDFn)dlsym(mr, "MRNowPlayingClientGetProcessIdentifier");
        sGetLocalOrigin = (MRGetLocalOriginFn)dlsym(mr, "MRMediaRemoteGetLocalOrigin");
        sGetInfoForPlayer = (MRGetInfoForPlayerFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfoForPlayer");
        sGetStateForPlayer = (MRGetStateForPlayerFn)dlsym(mr, "MRMediaRemoteGetPlaybackStateForPlayer");
        sSendToPlayer = (MRSendCommandToPlayerFn)dlsym(mr, "MRMediaRemoteSendCommandToPlayer");
        if (!sGetInfo || !sGetIsPlaying || !sRegister || !sSendCommand) {
            emit(@{ @"type": @"error", @"message": @"Funções do MediaRemote em falta" });
            exit(3);
        }
        const char *mode = getenv("NOTCHLUME_MODE");
        BOOL wantsSingle = mode != NULL && strcmp(mode, "single") == 0;
        sMultiMode = !wantsSingle && sGetClients && sGetLocalOrigin && sGetInfoForPlayer && sGetStateForPlayer
            && sClientPID && sClientBundleID && NSClassFromString(@"MRPlayerPath") != nil;

        kTitle = stringKey(mr, "kMRMediaRemoteNowPlayingInfoTitle", @"kMRMediaRemoteNowPlayingInfoTitle");
        kArtist = stringKey(mr, "kMRMediaRemoteNowPlayingInfoArtist", @"kMRMediaRemoteNowPlayingInfoArtist");
        kAlbum = stringKey(mr, "kMRMediaRemoteNowPlayingInfoAlbum", @"kMRMediaRemoteNowPlayingInfoAlbum");
        kDuration = stringKey(mr, "kMRMediaRemoteNowPlayingInfoDuration", @"kMRMediaRemoteNowPlayingInfoDuration");
        kElapsed = stringKey(mr, "kMRMediaRemoteNowPlayingInfoElapsedTime", @"kMRMediaRemoteNowPlayingInfoElapsedTime");
        kTimestamp = stringKey(mr, "kMRMediaRemoteNowPlayingInfoTimestamp", @"kMRMediaRemoteNowPlayingInfoTimestamp");
        kRate = stringKey(mr, "kMRMediaRemoteNowPlayingInfoPlaybackRate", @"kMRMediaRemoteNowPlayingInfoPlaybackRate");
        kArtwork = stringKey(mr, "kMRMediaRemoteNowPlayingInfoArtworkData", @"kMRMediaRemoteNowPlayingInfoArtworkData");
        kOptionPosition = stringKey(mr, "kMRMediaRemoteOptionPlaybackPosition", nil);
        kShuffle = stringKey(mr, "kMRMediaRemoteNowPlayingInfoShuffleMode", @"kMRMediaRemoteNowPlayingInfoShuffleMode");
        kRepeat = stringKey(mr, "kMRMediaRemoteNowPlayingInfoRepeatMode", @"kMRMediaRemoteNowPlayingInfoRepeatMode");

        sLastArtwork = [NSMutableDictionary dictionary];
        sArtworkTrack = [NSMutableDictionary dictionary];
        sPlayerPaths = [NSMutableDictionary dictionary];

        signal(SIGPIPE, SIG_DFL);
        sRegister(dispatch_get_main_queue());
        NSArray *names = @[
            @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
            @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange",
            @"kMRMediaRemotePlaybackStateDidChangeNotification",
            @"kMRMediaRemoteNowPlayingPlayerDidChange",
            @"kMRMediaRemoteActivePlayerDidChange",
        ];
        for (NSString *name in names) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification *note) { scheduleRefresh(); }];
        }
        startStdinReader();
        // As notificações não cobrem todas as mudanças das fontes em segundo plano.
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
        dispatch_source_set_event_handler(timer, ^{ refreshNow(); });
        dispatch_resume(timer);

        emit(@{ @"type": @"ready", @"mode": sMultiMode ? @"multi" : @"single" });
        refreshNow();
    }
    while (true) {
        @autoreleasepool {
            [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        }
    }
}
