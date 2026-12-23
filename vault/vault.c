// Cofre do NotchLume: um serviço mínimo que guarda segredos (a palavra-passe do Mac) no Porta-chaves.
//
// Porque existe: numa app sem certificado da Apple, o macOS só deixa ler um registo do Porta-chaves ao
// executável EXATO que o guardou (a regra é o "cdhash" dele). Guardada pela app, a palavra-passe perdia-se
// em cada atualização. Este serviço é o mesmo ficheiro, byte a byte, em todas as versões da app.
//
// NÃO MUDAR sem necessidade (nem isto, nem o Info.plist, nem as opções em scripts/build-vault.sh):
// qualquer diferença obriga toda a gente a escrever outra vez a palavra-passe. Se um dia for preciso, o
// cofre antigo pode ir junto na app para passar os segredos ao novo.
//
// Só responde ao NotchLume assinado com o mesmo certificado: o macOS confirma quem envia cada mensagem.

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <string.h>
#include <xpc/xpc.h>

#ifndef NL_CALLER
#error "Falta NL_CALLER: a assinatura exigida a quem pede (ver scripts/build-vault.sh)"
#endif

static const CFStringRef kService = CFSTR("app.notchlume.vault");

static CFStringRef text(xpc_object_t msg, const char *key) {
    const char *s = xpc_dictionary_get_string(msg, key);
    return s && *s ? CFStringCreateWithCString(NULL, s, kCFStringEncodingUTF8) : NULL;
}

static CFMutableDictionaryRef item(CFStringRef name) {
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(d, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(d, kSecAttrService, kService);
    CFDictionarySetValue(d, kSecAttrAccount, name);
    return d;
}

static OSStatus load(CFStringRef name, CFDataRef *out) {
    CFMutableDictionaryRef q = item(name);
    CFDictionarySetValue(q, kSecReturnData, kCFBooleanTrue);
    CFTypeRef found = NULL;
    OSStatus st = SecItemCopyMatching(q, &found);
    CFRelease(q);
    if (st == errSecSuccess && (!found || CFGetTypeID(found) != CFDataGetTypeID())) st = errSecDecode;
    if (st == errSecSuccess) *out = found; else if (found) CFRelease(found);
    return st;
}

static OSStatus drop(CFStringRef name) {
    CFMutableDictionaryRef q = item(name);
    OSStatus st = SecItemDelete(q);
    CFRelease(q);
    return st == errSecItemNotFound ? errSecSuccess : st;
}

static OSStatus store(CFStringRef name, CFStringRef label, CFDataRef value) {
    OSStatus st = drop(name);
    if (st != errSecSuccess) return st;
    CFMutableDictionaryRef q = item(name);
    CFDictionarySetValue(q, kSecValueData, value);
    if (label) CFDictionarySetValue(q, kSecAttrLabel, label);
    st = SecItemAdd(q, NULL);
    CFRelease(q);
    if (st != errSecSuccess) return st;
    // Só conta como guardado se este serviço o conseguir voltar a ler sem perguntar nada.
    CFDataRef back = NULL;
    st = load(name, &back);
    if (st == errSecSuccess && !CFEqual(back, value)) st = errSecDecode;
    if (back) CFRelease(back);
    return st;
}

// Pedido: op (read, check, save, remove), name e, para guardar, value e label. Resposta: status e, em read, value.
static void answer(xpc_connection_t peer, xpc_object_t msg) {
    xpc_object_t reply = xpc_dictionary_create_reply(msg);
    if (!reply) return;
    OSStatus st = errSecParam;
    const char *op = xpc_dictionary_get_string(msg, "op");
    CFStringRef name = text(msg, "name");
    if (op && name) {
        if (!strcmp(op, "read") || !strcmp(op, "check")) {
            CFDataRef value = NULL;
            st = load(name, &value);
            if (value && op[0] == 'r') xpc_dictionary_set_data(reply, "value", CFDataGetBytePtr(value), (size_t)CFDataGetLength(value));
            if (value) CFRelease(value);
        } else if (!strcmp(op, "save")) {
            size_t n = 0;
            const void *bytes = xpc_dictionary_get_data(msg, "value", &n);
            if (bytes && n > 0 && n <= 65536) {
                CFDataRef value = CFDataCreate(NULL, bytes, (CFIndex)n);
                CFStringRef label = text(msg, "label");
                st = store(name, label, value);
                if (label) CFRelease(label);
                CFRelease(value);
            }
        } else if (!strcmp(op, "remove")) {
            st = drop(name);
        }
    }
    if (name) CFRelease(name);
    xpc_dictionary_set_int64(reply, "status", st);
    xpc_connection_send_message(peer, reply);
    xpc_release(reply);
}

static void accept_peer(xpc_connection_t peer) {
    int refused = xpc_connection_set_peer_code_signing_requirement(peer, NL_CALLER);
    xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
        if (!refused && xpc_get_type(event) == XPC_TYPE_DICTIONARY) answer(peer, event);
    });
    xpc_connection_resume(peer);
    if (refused) xpc_connection_cancel(peer);
}

int main(void) {
    // Nunca mostra pedidos do Porta-chaves: no ecrã bloqueado ficavam invisíveis e pendurados.
    SecKeychainSetUserInteractionAllowed(false);
    xpc_main(accept_peer);
}
