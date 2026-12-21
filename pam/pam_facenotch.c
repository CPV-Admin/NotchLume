// pam_facenotch — sudo com o rosto, através da app FaceNotch da sessão do utilizador.
//
// Usado em /etc/pam.d/sudo_local como:
//   auth       sufficient     /usr/local/lib/pam/pam_facenotch.so
//
// Nunca bloqueia o sudo: em qualquer falha devolve PAM_IGNORE e o sudo pede a palavra-passe.
// Segurança:
//  - só funciona numa sessão local (não por SSH);
//  - o socket tem de pertencer ao próprio utilizador e o processo do outro lado tem de ser
//    o executável instalado da FaceNotch, que pertence ao root e não pode ser alterado pelo utilizador.

#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/ucred.h>
#include <sys/time.h>
#include <libproc.h>
#include <poll.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

#define APP_EXE "/Applications/NotchLume.app/Contents/MacOS/NotchLume"
#define TIMEOUT_MS 32000

static void say(pam_handle_t *pamh, int style, const char *text) {
    const struct pam_conv *conv = NULL;
    if (pam_get_item(pamh, PAM_CONV, (const void **)&conv) != PAM_SUCCESS || !conv || !conv->conv) return;
    struct pam_message msg = { .msg_style = style, .msg = (char *)text };
    const struct pam_message *msgs[1] = { &msg };
    struct pam_response *resp = NULL;
    conv->conv(1, msgs, &resp, conv->appdata_ptr);
    if (resp) { free(resp->resp); free(resp); }
}

// Um ficheiro (e as pastas até /) tem de pertencer ao root e não ser gravável por outros.
static int root_owned_chain(const char *path) {
    char buf[PATH_MAX];
    strlcpy(buf, path, sizeof buf);
    while (strlen(buf) > 1) {
        struct stat st;
        if (lstat(buf, &st) != 0) return 0;
        if (st.st_uid != 0) return 0;
        if (st.st_mode & (S_IWGRP | S_IWOTH)) {
            // /Applications é root:admin 775 — aceitar só esse caso
            if (!(strcmp(buf, "/Applications") == 0 && st.st_gid == 80 && !(st.st_mode & S_IWOTH))) return 0;
        }
        char *slash = strrchr(buf, '/');
        if (!slash) break;
        if (slash == buf) { buf[1] = 0; break; }
        *slash = 0;
    }
    return 1;
}

// Escapa uma string para JSON (só o necessário).
static void json_escape(const char *in, char *out, size_t n) {
    size_t j = 0;
    for (size_t i = 0; in[i] && j + 7 < n; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == '"' || c == '\\') { out[j++] = '\\'; out[j++] = c; }
        else if (c < 0x20) { j += snprintf(out + j, n - j, "\\u%04x", c); }
        else out[j++] = c;
    }
    out[j] = 0;
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags; (void)argc; (void)argv;

    // Só sessões locais
    const char *rhost = NULL;
    pam_get_item(pamh, PAM_RHOST, (const void **)&rhost);
    if ((rhost && *rhost) || getenv("SSH_CONNECTION") || getenv("SSH_TTY")) return PAM_IGNORE;

    const char *user = NULL;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || !user) return PAM_IGNORE;
    struct passwd *pw = getpwnam(user);
    if (!pw || pw->pw_uid == 0) return PAM_IGNORE;
    uid_t uid = pw->pw_uid;

    // A app tem de estar instalada como root
    if (!root_owned_chain(APP_EXE)) return PAM_IGNORE;

    char path[104];
    snprintf(path, sizeof path, "/private/var/tmp/com.facenotch.%u.sock", (unsigned)uid);
    struct stat st;
    if (lstat(path, &st) != 0 || !S_ISSOCK(st.st_mode) || st.st_uid != uid) return PAM_IGNORE;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return PAM_IGNORE;
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    strlcpy(addr.sun_path, path, sizeof addr.sun_path);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) { close(fd); return PAM_IGNORE; }

    // Quem está do outro lado?
    struct xucred cred; socklen_t len = sizeof cred;
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len) != 0 || cred.cr_uid != uid) { close(fd); return PAM_IGNORE; }
    pid_t pid = 0; len = sizeof pid;
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) != 0 || pid <= 0) { close(fd); return PAM_IGNORE; }
    char exe[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, exe, sizeof exe) <= 0 || strcmp(exe, APP_EXE) != 0) { close(fd); return PAM_IGNORE; }

    // Pedido (com o comando, para mostrar no notch)
    char cmd[256] = "", esc[600];
    const char *sudo_cmd = getenv("SUDO_COMMAND");
    if (sudo_cmd) strlcpy(cmd, sudo_cmd, sizeof cmd);
    json_escape(cmd, esc, sizeof esc);
    char req[800];
    int n = snprintf(req, sizeof req, "{\"cmd\":\"verify\",\"command\":\"%s\"}\n", esc);
    if (write(fd, req, (size_t)n) != n) { close(fd); return PAM_IGNORE; }

    say(pamh, PAM_TEXT_INFO, "FaceNotch: olha para a câmara… (Ctrl-C para cancelar)");

    char buf[1024]; size_t got = 0;
    struct pollfd pfd = { .fd = fd, .events = POLLIN };
    while (got < sizeof buf - 1) {
        int p = poll(&pfd, 1, TIMEOUT_MS);
        if (p < 0 && errno == EINTR) continue;
        if (p <= 0) break;
        ssize_t r = read(fd, buf + got, sizeof buf - 1 - got);
        if (r <= 0) break;
        got += (size_t)r;
        if (memchr(buf, '\n', got)) break;
    }
    close(fd);
    buf[got] = 0;

    if (strstr(buf, "\"ok\":true")) {
        return PAM_SUCCESS;
    }
    say(pamh, PAM_TEXT_INFO, "FaceNotch: rosto não confirmado — escreve a palavra-passe.");
    return PAM_IGNORE;
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh; (void)flags; (void)argc; (void)argv;
    return PAM_SUCCESS;
}
