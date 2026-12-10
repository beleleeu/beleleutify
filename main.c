// beleleutify: janela Win32 pura. Busca com yt-dlp, toca so o audio com mpv.
#define UNICODE
#define _UNICODE
#include <winsock2.h>
#include <windows.h>
#include <shellapi.h>
#include <commctrl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "resolver_py.h"

#define MAXR 100
#define WM_RESULTS (WM_APP + 1)
#define WM_STATE (WM_APP + 2)
#define WM_RADIO (WM_APP + 3)
enum { ID_EDIT = 100, ID_LIST, ID_PREV, ID_PAUSE, ID_NEXT, ID_VOL, ID_STATUS, ID_RADIO };

typedef struct { char id[16]; WCHAR text[300]; } Item;
typedef struct { int n, dead, gen; Item it[MAXR]; } Results;
typedef struct { int pos, t, d, paused; } State;
typedef struct { int gen; char id[16]; } RadioArg;

static HWND wnd, edit, go, list, prevB, pauseB, nextB, radioB, vol, status;
static HANDLE job, mpv;
static WCHAR mpvPath[MAX_PATH], ytPath[MAX_PATH], pipeName[64];
static WCHAR ytRun[1400], ytHook[MAX_PATH], dataDir[MAX_PATH], selfPath[MAX_PATH];
static Item shown[MAXR], queue[MAXR];
static int nShown, nQueue, autoplay, busy, radioGen, dpi = 96;

static void startRadio(const char *id);

static int S(int v) { return MulDiv(v, dpi, 96); }
static int exists(const WCHAR *p) { return GetFileAttributesW(p) != INVALID_FILE_ATTRIBUTES; }

static int locate(const WCHAR *fixed, const WCHAR *exe, WCHAR *out) {
    ExpandEnvironmentStringsW(fixed, out, MAX_PATH);
    return exists(out) || SearchPathW(NULL, exe, NULL, MAX_PATH, out, NULL);
}

// Tudo que abrimos entra no job: fechou a janela, nada fica rodando.
static HANDLE spawn(WCHAR *cmd, HANDLE out) {
    STARTUPINFOW si = { sizeof si };
    PROCESS_INFORMATION pi;
    if (out) {
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdOutput = out;
    }
    if (!CreateProcessW(NULL, cmd, NULL, NULL, out != NULL,
                        CREATE_NO_WINDOW | CREATE_SUSPENDED, NULL, NULL, &si, &pi)) return NULL;
    AssignProcessToJobObject(job, pi.hProcess);
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);
    return pi.hProcess;
}

static int mpvAlive(void) { return mpv && WaitForSingleObject(mpv, 0) == WAIT_TIMEOUT; }

static HANDLE openPipe(void) {
    for (int i = 0; i < 60; i++) {
        HANDLE h = CreateFileW(pipeName, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
        if (h != INVALID_HANDLE_VALUE) return h;
        if (!mpvAlive()) break;
        Sleep(50);
    }
    return INVALID_HANDLE_VALUE;
}

static void sendMpv(const char *s) {
    if (!mpvAlive()) return;
    HANDLE h = openPipe();
    if (h == INVALID_HANDLE_VALUE) return;
    DWORD w;
    WriteFile(h, s, (DWORD)strlen(s), &w, NULL);
    FlushFileBuffers(h);
    CloseHandle(h);
}

static void setVolume(void) {
    char b[80];
    sprintf_s(b, 80, "{\"command\":[\"set_property\",\"volume\",%d]}\n", (int)SendMessageW(vol, TBM_GETPOS, 0, 0));
    sendMpv(b);
}

static int startMpv(void) {
    if (mpvAlive()) return 1;
    if (mpv) CloseHandle(mpv);
    static WCHAR cmd[2048];
    swprintf_s(cmd, 2048,
        L"\"%s\" --no-config --idle=yes --no-video --force-window=no --terminal=no --osc=no"
        L" --load-stats-overlay=no --load-console=no --load-commands=no --load-select=no --load-positioning=no --load-auto-profiles=no --media-controls=no"
        L" --audio-display=no --sid=no --demuxer-max-bytes=32MiB --demuxer-max-back-bytes=2MiB --prefetch-playlist=yes --cache=yes --cache-pause=no"
        L" --demuxer-lavf-probesize=65536 --demuxer-lavf-analyzeduration=0.2 --demuxer-readahead-secs=30 --network-timeout=10"
        L" --ytdl-format=bestaudio/best --ytdl-raw-options=js-runtimes=node,no-playlist=,extractor-args=youtube:player_client=android_vr"
        L" \"--script-opts=ytdl_hook-ytdl_path=%s\" --volume=%d --input-ipc-server=%s",
        mpvPath, ytHook, (int)SendMessageW(vol, TBM_GETPOS, 0, 0), pipeName);
    mpv = spawn(cmd, NULL);
    return mpv != NULL;
}

static void play(int i) {
    if (i < 0 || i >= nShown) return;
    if (!startMpv()) { SetWindowTextW(status, L"Não consegui abrir o mpv."); return; }
    radioGen++;                                     // invalida radio que ainda estava buscando
    if (SendMessageW(radioB, BM_GETCHECK, 0, 0) == BST_CHECKED) {
        char one[200];
        nQueue = 1;
        queue[0] = shown[i];
        sprintf_s(one, sizeof one,
            "{\"command\":[\"loadfile\",\"https://www.youtube.com/watch?v=%s\",\"replace\"]}\n"
            "{\"command\":[\"set_property\",\"pause\",false]}\n", shown[i].id);
        sendMpv(one);
        SetWindowTextW(status, L"Montando rádio (buscando parecidas)...");
        startRadio(shown[i].id);
        return;
    }
    nQueue = nShown - i;
    memcpy(queue, shown + i, nQueue * sizeof(Item));
    static char b[MAXR * 128];
    int n = 0;
    for (int k = 0; k < nQueue; k++)
        n += sprintf_s(b + n, sizeof b - n,
            "{\"command\":[\"loadfile\",\"https://www.youtube.com/watch?v=%s\",\"%s\"]}\n",
            queue[k].id, k ? "append" : "replace");
    strcat_s(b, sizeof b, "{\"command\":[\"set_property\",\"pause\",false]}\n");
    sendMpv(b);
    SetWindowTextW(status, L"Carregando...");
}

// ---------- estado do mpv, uma vez por segundo ----------
static DWORD WINAPI poller(void *arg) {
    static const char *ask =
        "{\"command\":[\"get_property\",\"playlist-pos\"],\"request_id\":1}\n"
        "{\"command\":[\"get_property\",\"time-pos\"],\"request_id\":2}\n"
        "{\"command\":[\"get_property\",\"duration\"],\"request_id\":3}\n"
        "{\"command\":[\"get_property\",\"pause\"],\"request_id\":4}\n";
    char buf[4096];
    for (;; Sleep(1000)) {
        if (!mpvAlive() || IsIconic(wnd)) continue;   // minimizado: nao gasta nada
        HANDLE h = openPipe();
        if (h == INVALID_HANDLE_VALUE) continue;
        DWORD w, r, n = 0;
        WriteFile(h, ask, (DWORD)strlen(ask), &w, NULL);
        buf[0] = 0;
        while (n < sizeof buf - 1 && ReadFile(h, buf + n, sizeof buf - 1 - n, &r, NULL) && r) {
            n += r; buf[n] = 0;
            char *e = strstr(buf, "\"request_id\":4");
            if (e && strchr(e, '\n')) break;
        }
        CloseHandle(h);
        State *s = malloc(sizeof *s);
        s->pos = s->t = s->d = -1; s->paused = 0;
        char *ctx, *line = strtok_s(buf, "\n", &ctx);
        for (; line; line = strtok_s(NULL, "\n", &ctx)) {
            char *d = strstr(line, "\"data\":"), *q = strstr(line, "\"request_id\":");
            if (!d || !q) continue;
            int id = atoi(q + 13); d += 7;
            if (id == 1) s->pos = atoi(d);
            if (id == 2) s->t = atoi(d);
            if (id == 3) s->d = atoi(d);
            if (id == 4) s->paused = !strncmp(d, "true", 4);
        }
        PostMessageW(wnd, WM_STATE, 0, (LPARAM)s);
    }
}

// ---------- yt-dlp: roda um comando e le a lista (id, duracao, titulo) ----------
static void runYt(WCHAR *cmd, Results *res) {
    SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
    HANDLE rd, wr;
    CreatePipe(&rd, &wr, &sa, 0);
    SetHandleInformation(rd, HANDLE_FLAG_INHERIT, 0);
    HANDLE p = spawn(cmd, wr);
    CloseHandle(wr);
    size_t cap = 256 * 1024, n = 0;
    char *buf = malloc(cap);
    DWORD r;
    while (p && n < cap - 1 && ReadFile(rd, buf + n, (DWORD)(cap - 1 - n), &r, NULL) && r) n += r;
    buf[n] = 0;
    CloseHandle(rd);
    if (p) CloseHandle(p); else res->dead = 1;
    char *ctx, *line = strtok_s(buf, "\r\n", &ctx);
    for (; line && res->n < MAXR; line = strtok_s(NULL, "\r\n", &ctx)) {
        char *a = strchr(line, '\t'), *b = a ? strchr(a + 1, '\t') : NULL;
        if (!b) continue;
        *a++ = 0; *b++ = 0;
        // so IDs de video do YouTube (11 caracteres); canais e afins ficam fora
        if (strlen(line) != 11 || strspn(line, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_") != 11) continue;
        Item *it = &res->it[res->n];
        strcpy_s(it->id, 16, line);
        WCHAR t[260] = L"", d[24] = L"";
        // corta titulo longo para caber no buffer
        if (strlen(b) > 250) b[250] = 0;
        MultiByteToWideChar(CP_UTF8, 0, b, -1, t, 260);
        MultiByteToWideChar(CP_UTF8, 0, a, -1, d, 24);
        if (d[0]) swprintf_s(it->text, 300, L"%s  (%s)", t, d); else wcscpy_s(it->text, 300, t);
        res->n++;
    }
    free(buf);
}

// ---------- busca ----------
static DWORD WINAPI searcher(void *arg) {
    WCHAR *q = arg;
    Results *res = calloc(1, sizeof *res);
    int link = !_wcsnicmp(q, L"http://", 7) || !_wcsnicmp(q, L"https://", 8);
    static WCHAR cmd[2048];
    swprintf_s(cmd, 2048,
        L"%s --ignore-config --flat-playlist --playlist-end %d --encoding utf-8 --no-warnings --js-runtimes node"
        L" --print \"%%(id)s\t%%(duration_string|)s\t%%(title)s\" -- \"%s%s\"",
        ytRun, link ? MAXR : 20, link ? L"" : L"ytsearch20:", q);
    free(q);
    runYt(cmd, res);
    PostMessageW(wnd, WM_RESULTS, 0, (LPARAM)res);
    return 0;
}

// ---------- radio: Mix do YouTube (musicas parecidas) ----------
static DWORD WINAPI radioer(void *arg) {
    RadioArg *a = arg;
    Results *res = calloc(1, sizeof *res);
    res->gen = a->gen;
    WCHAR cmd[2048], id[16];
    MultiByteToWideChar(CP_UTF8, 0, a->id, -1, id, 16);
    swprintf_s(cmd, 2048,
        L"%s --ignore-config --flat-playlist --playlist-end 30 --encoding utf-8 --no-warnings --js-runtimes node"
        L" --print \"%%(id)s\t%%(duration_string|)s\t%%(title)s\" -- \"https://www.youtube.com/watch?v=%s&list=RD%s\"",
        ytRun, id, id);
    free(a);
    runYt(cmd, res);
    PostMessageW(wnd, WM_RADIO, 0, (LPARAM)res);
    return 0;
}

static void startRadio(const char *id) {
    RadioArg *a = calloc(1, sizeof *a);
    a->gen = radioGen;
    strcpy_s(a->id, 16, id);
    CloseHandle(CreateThread(NULL, 0, radioer, a, 0, NULL));
}

static void search(void) {
    if (busy) return;
    WCHAR *q = calloc(512, sizeof(WCHAR));
    GetWindowTextW(edit, q, 512);
    WCHAR *o = q;                                   // sem aspas nem barra invertida na linha de comando
    for (WCHAR *c = q; *c; c++) if (*c != L'"' && *c != L'\\') *o++ = *c;
    *o = 0;
    if (!q[0]) { free(q); return; }
    busy = 1;
    EnableWindow(go, FALSE);
    SetWindowTextW(status, L"Buscando...");
    CloseHandle(CreateThread(NULL, 0, searcher, q, 0, NULL));
}

// ---------- janela ----------
static HWND mk(const WCHAR *cls, const WCHAR *txt, DWORD st, int id) {
    return CreateWindowExW(!wcscmp(cls, L"EDIT") || !wcscmp(cls, L"LISTBOX") ? WS_EX_CLIENTEDGE : 0, cls, txt,
        WS_CHILD | WS_VISIBLE | st, 0, 0, 0, 0, wnd, (HMENU)(INT_PTR)id, GetModuleHandleW(NULL), NULL);
}

static void layout(int w, int h) {
    int m = S(8), b = S(28), y = h - m - b;
    MoveWindow(edit, m, m, w - 3 * m - S(80), b, TRUE);
    MoveWindow(go, w - m - S(80), m, S(80), b, TRUE);
    MoveWindow(list, m, 2 * m + b, w - 2 * m, y - S(26) - 3 * m - b, TRUE);
    MoveWindow(status, m, y - S(26), w - 2 * m, S(22), TRUE);
    MoveWindow(prevB, m, y, S(80), b, TRUE);
    MoveWindow(pauseB, m + S(86), y, S(80), b, TRUE);
    MoveWindow(nextB, m + S(172), y, S(80), b, TRUE);
    MoveWindow(radioB, m + S(262), y, S(70), b, TRUE);
    MoveWindow(vol, m + S(340), y, w - 2 * m - S(340), b, TRUE);
}

static void control(int id) {
    if (id == ID_PREV) sendMpv("{\"command\":[\"playlist-prev\"]}\n");
    if (id == ID_PAUSE) sendMpv("{\"command\":[\"cycle\",\"pause\"]}\n");
    if (id == ID_NEXT) sendMpv("{\"command\":[\"playlist-next\"]}\n");
}   // ID_RADIO e um checkbox automatico: nada a fazer no clique

static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM wp, LPARAM lp) {
    switch (m) {
    case WM_SIZE: if (wp != SIZE_MINIMIZED && list) layout(LOWORD(lp), HIWORD(lp)); return 0;
    case WM_GETMINMAXINFO: ((MINMAXINFO *)lp)->ptMinTrackSize = (POINT){ S(420), S(300) }; return 0;
    case WM_HOTKEY: control((int)wp); return 0;
    case WM_HSCROLL: setVolume(); return 0;
    case WM_COMMAND:
        if (LOWORD(wp) == IDOK) { if (GetFocus() == list) play((int)SendMessageW(list, LB_GETCURSEL, 0, 0)); else search(); }
        else if (LOWORD(wp) == ID_LIST && HIWORD(wp) == LBN_DBLCLK) play((int)SendMessageW(list, LB_GETCURSEL, 0, 0));
        else control(LOWORD(wp));
        return 0;
    case WM_RESULTS: {
        Results *r = (Results *)lp;
        busy = 0;
        EnableWindow(go, TRUE);
        if (r->n) {
            nShown = r->n;
            memcpy(shown, r->it, r->n * sizeof(Item));
            SendMessageW(list, LB_RESETCONTENT, 0, 0);
            for (int i = 0; i < nShown; i++) SendMessageW(list, LB_ADDSTRING, 0, (LPARAM)shown[i].text);
            SendMessageW(list, LB_SETCURSEL, 0, 0);
            SetFocus(list);
            SetWindowTextW(status, L"Dê dois cliques em uma música para tocar.");
            if (autoplay) play(0);
        } else SetWindowTextW(status, r->dead ? L"Não consegui abrir o yt-dlp." : L"Nada encontrado. Confira a internet ou tente outra busca.");
        autoplay = 0;
        free(r);
        return 0; }
    case WM_RADIO: {
        Results *r = (Results *)lp;
        // so anexa se ainda for o mesmo radio (nao trocou de musica nem buscou de novo)
        if (r->gen == radioGen && r->n > 0 && nQueue == 1 && mpvAlive()) {
            static char b[MAXR * 128];
            int n = 0, add = 0;
            for (int k = 0; k < r->n && nQueue < MAXR; k++) {
                if (!strcmp(r->it[k].id, queue[0].id)) continue;   // a que ja esta tocando
                queue[nQueue++] = r->it[k];
                n += sprintf_s(b + n, sizeof b - n,
                    "{\"command\":[\"loadfile\",\"https://www.youtube.com/watch?v=%s\",\"append\"]}\n", r->it[k].id);
                add++;
            }
            if (add) sendMpv(b);
        }
        free(r);
        return 0; }
    case WM_STATE: {
        State *s = (State *)lp;
        SetWindowTextW(pauseB, s->paused ? L"Continuar" : L"Pausar");
        if (!busy && s->pos >= 0 && s->pos < nQueue) {
            WCHAR b[400];
            if (s->t < 0) swprintf_s(b, 400, L"Carregando: %s", queue[s->pos].text);
            else swprintf_s(b, 400, L"%s %d:%02d / %d:%02d  %s", s->paused ? L"[pausado]" : L"Tocando",
                s->t / 60, s->t % 60, max(s->d, 0) / 60, max(s->d, 0) % 60, queue[s->pos].text);
            SetWindowTextW(status, b);
        } else if (!busy && nQueue && s->pos < 0) { SetWindowTextW(status, L"Fim da lista."); nQueue = 0; }
        free(s);
        return 0; }
    case WM_DESTROY: PostQuitMessage(0); return 0;
    }
    return DefWindowProcW(h, m, wp, lp);
}

// ---------- yt-dlp rapido: o .exe empacotado leva ~3s so para abrir; pelo Python cai para ~1s ----------
static int findPython(WCHAR *out) {
    static const WCHAR *bases[] = { L"%ProgramFiles%\\Python3*", L"%LOCALAPPDATA%\\Programs\\Python\\Python3*" };
    for (int i = 0; i < 2; i++) {
        WCHAR pat[MAX_PATH], dir[MAX_PATH];
        ExpandEnvironmentStringsW(bases[i], pat, MAX_PATH);
        wcscpy_s(dir, MAX_PATH, pat);
        WCHAR *sl = wcsrchr(dir, L'\\'); if (sl) *sl = 0;
        WIN32_FIND_DATAW fd; HANDLE h = FindFirstFileW(pat, &fd);
        if (h == INVALID_HANDLE_VALUE) continue;
        do {
            swprintf_s(out, MAX_PATH, L"%s\\%s\\python.exe", dir, fd.cFileName);
            if (exists(out)) { FindClose(h); return 1; }
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    return 0;
}

// Tenta o resolvedor persistente (yt-dlp ja carregado). Se responder, sai com o codigo dele.
static void viaDaemon(const WCHAR *dir) {
    WCHAR pf[MAX_PATH]; swprintf_s(pf, MAX_PATH, L"%s\\resolver.port", dir);
    char info[128] = ""; DWORD got = 0;
    HANDLE h = CreateFileW(pf, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return;
    ReadFile(h, info, sizeof info - 1, &got, NULL); CloseHandle(h);
    info[got] = 0;
    char *tok = strchr(info, ' '); if (!tok) return;
    *tok++ = 0;
    WSADATA wd; WSAStartup(MAKEWORD(2, 2), &wd);
    SOCKET sk = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET; a.sin_port = htons((u_short)atoi(info)); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (sk == INVALID_SOCKET || connect(sk, (struct sockaddr *)&a, sizeof a)) return;
    int n; LPWSTR *av = CommandLineToArgvW(GetCommandLineW(), &n);
    static char req[16384]; int o = sprintf_s(req, sizeof req, "%s\n", tok);
    for (int i = 1; i < n && o < (int)sizeof req - 2000; i++) {
        o += WideCharToMultiByte(CP_UTF8, 0, av[i], -1, req + o, 1900, NULL, NULL) - 1;
        req[o++] = '\n';
    }
    send(sk, req, o, 0);
    shutdown(sk, SD_SEND);
    static char buf[65536]; int r, first = 1; DWORD code = 1, w;
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    while ((r = recv(sk, buf, sizeof buf, 0)) > 0) {
        int off = 0;
        if (first) { code = (unsigned char)buf[0]; off = 1; first = 0; }
        if (r > off && out && out != INVALID_HANDLE_VALUE) WriteFile(out, buf + off, r - off, &w, NULL);
    }
    closesocket(sk);
    if (!first) ExitProcess(code);                  // sem resposta: segue pelo caminho normal
}
// Quando este mesmo exe e chamado como "yt-dlp.exe" (pelo mpv), so repassa para python + yt-dlp.pyz.
static int wrapperMode(void) {
    GetModuleFileNameW(NULL, selfPath, MAX_PATH);
    WCHAR *name = wcsrchr(selfPath, L'\\');
    if (!name || _wcsicmp(name + 1, L"yt-dlp.exe")) return 0;
    WCHAR dir[MAX_PATH], py[MAX_PATH], zip[MAX_PATH], real[MAX_PATH];
    wcscpy_s(dir, MAX_PATH, selfPath); *wcsrchr(dir, L'\\') = 0;
    swprintf_s(zip, MAX_PATH, L"%s\\yt-dlp.pyz", dir);
    static WCHAR cmd[8192];
    const WCHAR *rest = GetCommandLineW();
    if (*rest == L'"') { rest = wcschr(rest + 1, L'"'); if (rest) rest++; }
    else { while (*rest && *rest != L' ') rest++; }
    if (!rest) rest = L"";
    if (exists(zip)) viaDaemon(dir);
    if (findPython(py) && exists(zip)) swprintf_s(cmd, 8192, L"\"%s\" \"%s\"%s", py, zip, rest);
    else if (locate(L"%LOCALAPPDATA%\\Microsoft\\WinGet\\Packages\\yt-dlp.yt-dlp_Microsoft.Winget.Source_8wekyb3d8bbwe\\yt-dlp.exe", L"yt-dlp.exe", real)
             && _wcsicmp(real, selfPath)) swprintf_s(cmd, 8192, L"\"%s\"%s", real, rest);
    else ExitProcess(1);
    SetEnvironmentVariableW(L"PYTHONUTF8", L"1");
    STARTUPINFOW si = { sizeof si };
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
    si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) ExitProcess(1);
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 1; GetExitCodeProcess(pi.hProcess, &code);
    ExitProcess(code);
}

static DWORD WINAPI fetchPyz(void *arg) {           // baixa o yt-dlp (3 MB) uma unica vez; vale a partir da proxima abertura
    WCHAR zip[MAX_PATH], part[MAX_PATH], cmd[1200];
    swprintf_s(zip, MAX_PATH, L"%s\\yt-dlp.pyz", dataDir);
    swprintf_s(part, MAX_PATH, L"%s\\yt-dlp.part", dataDir);
    swprintf_s(cmd, 1200, L"curl.exe -sL --max-time 120 -o \"%s\" https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp", part);
    HANDLE p = spawn(cmd, NULL);
    if (p) { WaitForSingleObject(p, 130000); CloseHandle(p); }
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (GetFileAttributesExW(part, GetFileExInfoStandard, &a) && a.nFileSizeLow > 1000000) MoveFileExW(part, zip, MOVEFILE_REPLACE_EXISTING);
    else DeleteFileW(part);
    return 0;
}

static void setupFast(void) {
    WCHAR py[MAX_PATH], zip[MAX_PATH], wrap[MAX_PATH];
    ExpandEnvironmentStringsW(L"%LOCALAPPDATA%\\beleleutify", dataDir, MAX_PATH);
    CreateDirectoryW(dataDir, NULL);
    swprintf_s(zip, MAX_PATH, L"%s\\yt-dlp.pyz", dataDir);
    swprintf_s(wrap, MAX_PATH, L"%s\\yt-dlp.exe", dataDir);
    GetModuleFileNameW(NULL, selfPath, MAX_PATH);
    CopyFileW(selfPath, wrap, FALSE);               // atualiza o wrapper; falha inofensiva se estiver em uso
    int py_ok = findPython(py);
    if (py_ok && !exists(zip)) CloseHandle(CreateThread(NULL, 0, fetchPyz, NULL, 0, NULL));
    if (py_ok && exists(zip) && exists(wrap)) {
        WCHAR rp[MAX_PATH], pf[MAX_PATH], dcmd[2400];
        swprintf_s(rp, MAX_PATH, L"%s\\resolver.py", dataDir);
        swprintf_s(pf, MAX_PATH, L"%s\\resolver.port", dataDir);
        DeleteFileW(pf);
        HANDLE fh = CreateFileW(rp, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, 0, NULL);
        if (fh != INVALID_HANDLE_VALUE) {
            DWORD w;
            for (int i = 0; RESOLVER_PY[i]; i++) WriteFile(fh, RESOLVER_PY[i], (DWORD)strlen(RESOLVER_PY[i]), &w, NULL);
            CloseHandle(fh);
            swprintf_s(dcmd, 2400, L"\"%s\" \"%s\" \"%s\" \"%s\"", py, rp, zip, pf);
            spawn(dcmd, NULL);                      // fica vivo ate a janela fechar (job)
        }
        wcscpy_s(ytHook, MAX_PATH, wrap);
        swprintf_s(ytRun, 1400, L"\"%s\"", wrap);
    } else {
        wcscpy_s(ytHook, MAX_PATH, ytPath);
        swprintf_s(ytRun, 1400, L"\"%s\"", ytPath);
    }
}

int WINAPI wWinMain(HINSTANCE hi, HINSTANCE prev, PWSTR args, int show) {
    if (wrapperMode()) return 0;
    SetEnvironmentVariableW(L"PYTHONUTF8", L"1");
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE);
    dpi = GetDpiForSystem();
    if (!locate(L"%ProgramFiles%\\MPV Player\\mpv.exe", L"mpv.exe", mpvPath) ||
        !locate(L"%LOCALAPPDATA%\\Microsoft\\WinGet\\Packages\\yt-dlp.yt-dlp_Microsoft.Winget.Source_8wekyb3d8bbwe\\yt-dlp.exe", L"yt-dlp.exe", ytPath)) {
        MessageBoxW(NULL, L"Falta o mpv ou o yt-dlp. Instale com:\n\nwinget install shinchiro.mpv\nwinget install yt-dlp.yt-dlp", L"beleleutify", MB_ICONERROR);
        return 1;
    }
    setupFast();
    swprintf_s(pipeName, 64, L"\\\\.\\pipe\\beleleutify-%lu", GetCurrentProcessId());
    job = CreateJobObjectW(NULL, NULL);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION li = { 0 };
    li.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &li, sizeof li);

    INITCOMMONCONTROLSEX ic = { sizeof ic, ICC_BAR_CLASSES | ICC_STANDARD_CLASSES };
    InitCommonControlsEx(&ic);
    WNDCLASSW wc = { 0, proc, 0, 0, hi, LoadIconW(NULL, IDI_APPLICATION), LoadCursorW(NULL, IDC_ARROW), (HBRUSH)(COLOR_BTNFACE + 1), NULL, L"beleleutify" };
    RegisterClassW(&wc);
    wnd = CreateWindowW(L"beleleutify", L"beleleutify", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, S(560), S(480), NULL, NULL, hi, NULL);
    edit = mk(L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL, ID_EDIT);
    go = mk(L"BUTTON", L"Buscar", WS_TABSTOP | BS_DEFPUSHBUTTON, IDOK);
    list = mk(L"LISTBOX", L"", WS_TABSTOP | WS_VSCROLL | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT, ID_LIST);
    status = mk(L"STATIC", L"Digite uma música ou cole um link do YouTube.", SS_ENDELLIPSIS | SS_NOPREFIX, ID_STATUS);
    prevB = mk(L"BUTTON", L"Anterior", WS_TABSTOP, ID_PREV);
    pauseB = mk(L"BUTTON", L"Pausar", WS_TABSTOP, ID_PAUSE);
    nextB = mk(L"BUTTON", L"Próxima", WS_TABSTOP, ID_NEXT);
    radioB = mk(L"BUTTON", L"Rádio", WS_TABSTOP | BS_AUTOCHECKBOX, ID_RADIO);
    vol = mk(TRACKBAR_CLASSW, L"", WS_TABSTOP | TBS_NOTICKS, ID_VOL);
    SendMessageW(vol, TBM_SETPOS, TRUE, 70);
    SendMessageW(edit, EM_SETCUEBANNER, TRUE, (LPARAM)L"Nome da música ou link");
    SendMessageW(edit, EM_LIMITTEXT, 500, 0);
    HFONT f = CreateFontW(-S(14), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Segoe UI");
    for (HWND c = GetWindow(wnd, GW_CHILD); c; c = GetWindow(c, GW_HWNDNEXT)) SendMessageW(c, WM_SETFONT, (WPARAM)f, TRUE);
    // teclas de midia do teclado funcionam mesmo minimizado
    RegisterHotKey(wnd, ID_PAUSE, 0, VK_MEDIA_PLAY_PAUSE);
    RegisterHotKey(wnd, ID_NEXT, 0, VK_MEDIA_NEXT_TRACK);
    RegisterHotKey(wnd, ID_PREV, 0, VK_MEDIA_PREV_TRACK);
    ShowWindow(wnd, show);
    SetFocus(edit);
    RECT rc; GetClientRect(wnd, &rc); layout(rc.right, rc.bottom);
    CloseHandle(CreateThread(NULL, 0, poller, NULL, 0, NULL));
    startMpv();                                     // mpv ja aquecido: a 1a musica nao paga a abertura
    if (args && args[0]) { SetWindowTextW(edit, args); autoplay = 1; search(); }

    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0) > 0)
        if (!IsDialogMessageW(wnd, &msg)) { TranslateMessage(&msg); DispatchMessageW(&msg); }
    return 0;
}
