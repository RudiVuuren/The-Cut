// cyclelock.asi: keeps robbed places shut until the cycle ends.
// The game reopens a robbery place (store, bank, hideout) by resetting it when it streams in after its timer:
// SCRIPT::_SET_ROBBERY_SITE_STATE(site, 0x1660684) + SCRIPT::_FORCE_RESET_ROBBERY_SITE(site, ...), for hideouts also
// MISC::_CLEAR_FORCED_EVENT, _SET_LOOTED_FLAGS_OF_COMPOUND(h, 0), _SET_SCHEDULED_RESET_TIME_OF_COMPOUND(h, 0),
// _SET_STATE_FLAG_OF_COMPOUND(h, 10, false) and, on death/arrest, _FORCE_RESET_ROBBERY_SITE(0, ...) for every site.
// This plugin lets those calls through only for places not robbed this cycle.
// A place is robbed when the game takes items from it (_TRIGGER_ROBBERY_ITEM_EVENT*), its alarm goes off, or a hideout
// is disbanded / looted. Luau: emit "cyclelock.unlock_all" to end the cycle, "cyclelock.ask" for a "cyclelock" state event,
// "cyclelock.lock" {"h":"0x..."} to lock by hand. Events out: "cyclelock" {e=locked|blocked|state|unlocked|seen, ...}.
#include <windows.h>
#include <stdio.h>
#include <stddef.h>
#include <string.h>
#include <stdint.h>
#include <set>
#include <map>
#include <string>
#include "vise.h"

typedef struct { uint64_t* args; uint64_t* result; int32_t arg_count; } GameCtx;
typedef void (*Handler)(GameCtx*);

static const vise_host_api_v1* g_host = nullptr;
static CRITICAL_SECTION g_lock;
static std::set<uint32_t> g_locked, g_known;
static std::map<uint32_t, DWORD> g_since; // when a place was locked this session: the robbery in progress plays out first (2 min)
static char g_path[MAX_PATH], g_log[MAX_PATH];

static void host_log(const char* s) { if (g_host) { vise_str_view_t v{ s, strlen(s) }; g_host->log(g_host->ctx, VISE_LOG_INFO, v); } }
static void emit(const char* json) {
    static const char n[] = "cyclelock";
    vise_str_view_t name{ n, sizeof n - 1 }, payload{ json, strlen(json) };
    g_host->emit_event(g_host->ctx, name, payload, VISE_EVENT_EMIT_DEFERRED);
}
static void filelog(const char* s) {
    FILE* f = fopen(g_log, "a"); if (!f) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(f, "%02u:%02u:%02u %s\n", t.wHour, t.wMinute, t.wSecond, s); fclose(f);
}
static void save() {
    FILE* f = fopen(g_path, "w"); if (!f) return;
    for (uint32_t h : g_locked) fprintf(f, "L %08X\n", h);
    for (uint32_t h : g_known) fprintf(f, "K %08X\n", h);
    fclose(f);
}
static void load() {
    FILE* f = fopen(g_path, "r"); if (!f) return;
    char k; unsigned h;
    while (fscanf(f, " %c %x", &k, &h) == 2) { if (k == 'L') g_locked.insert(h); else g_known.insert(h); }
    fclose(f);
}
static void state_event() {
    char b[96]; snprintf(b, sizeof b, "{\"e\":\"state\",\"locked\":%zu,\"known\":%zu}", g_locked.size(), g_known.size()); emit(b);
}
static void lock(uint32_t h, const char* why) {
    if (!h) return;
    EnterCriticalSection(&g_lock);
    bool added = g_locked.insert(h).second;
    if (added) g_since[h] = GetTickCount();
    g_known.insert(h);
    if (added) save();
    LeaveCriticalSection(&g_lock);
    if (added) {
        char b[160]; snprintf(b, sizeof b, "{\"e\":\"locked\",\"h\":\"0x%08X\",\"why\":\"%s\"}", h, why); emit(b);
        snprintf(b, sizeof b, "[cyclelock] locked 0x%08X (%s)", h, why); host_log(b); filelog(b);
    }
}
static void know(uint32_t h) {
    if (!h) return;
    EnterCriticalSection(&g_lock);
    bool added = g_known.insert(h).second;
    if (added) save();
    LeaveCriticalSection(&g_lock);
    if (added) { char b[96]; snprintf(b, sizeof b, "{\"e\":\"seen\",\"h\":\"0x%08X\"}", h); emit(b); }
}
static bool locked(uint32_t h) {
    EnterCriticalSection(&g_lock);
    bool y = g_locked.count(h) > 0;
    if (y) { auto it = g_since.find(h); if (it != g_since.end() && GetTickCount() - it->second < 120000) y = false; }
    LeaveCriticalSection(&g_lock); return y;
}
static bool any_locked() { EnterCriticalSection(&g_lock); bool y = !g_locked.empty(); LeaveCriticalSection(&g_lock); return y; }
static void blocked(const char* what, uint32_t h) {
    static DWORD last = 0; static uint32_t last_h = 0;
    DWORD now = GetTickCount();
    if (h == last_h && now - last < 5000) return;
    last = now; last_h = h;
    char b[160]; snprintf(b, sizeof b, "{\"e\":\"blocked\",\"n\":\"%s\",\"h\":\"0x%08X\"}", what, h); emit(b);
    snprintf(b, sizeof b, "[cyclelock] kept shut: %s 0x%08X", what, h); host_log(b); filelog(b);
}
static uint32_t lo(uint64_t v) { return (uint32_t)(v & 0xFFFFFFFFull); }

enum { FORCE_RESET, SITE_STATE, LOOTED, SCHED_RESET, STATE_FLAG, CLEAR_FORCED, RECOVERY, ITEM_EVENT_E, ITEM_EVENT, ALARM, kN };
struct H { const char* name; uint64_t rva; Handler orig; };
static H g_h[kN] = {
    { "SCRIPT::_FORCE_RESET_ROBBERY_SITE", 0x04468D70, nullptr },
    { "SCRIPT::_SET_ROBBERY_SITE_STATE", 0x0446A470, nullptr },
    { "MISC::_SET_LOOTED_FLAGS_OF_COMPOUND", 0x03C15830, nullptr },
    { "MISC::_SET_SCHEDULED_RESET_TIME_OF_COMPOUND", 0x03C15E70, nullptr },
    { "MISC::_SET_STATE_FLAG_OF_COMPOUND", 0x03C16330, nullptr },
    { "MISC::_CLEAR_FORCED_EVENT", 0x0445C860, nullptr },
    { "MISC::_SET_RECOVERY_TIME_OF_COMPOUND", 0x03C15D30, nullptr },
    { "SCRIPT::_TRIGGER_ROBBERY_ITEM_EVENT_WITH_ENTITY", 0x0446A6E0, nullptr },
    { "SCRIPT::_TRIGGER_ROBBERY_ITEM_EVENT", 0x0446A780, nullptr },
    { "SCRIPT::_TRIGGER_ROBBERY_SITE_ALARM", 0x0446A810, nullptr },
};
static uint64_t arg(GameCtx* c, int i) { return (c->arg_count > i) ? c->args[i] : 0; }

static void d_force_reset(GameCtx* c) {
    uint32_t s = lo(arg(c, 0));
    if (s == 0) { if (any_locked()) { blocked("reset of every site", 0); return; } }
    else { know(s); if (locked(s)) { blocked("site reset", s); return; } }
    g_h[FORCE_RESET].orig(c);
}
static void d_site_state(GameCtx* c) {
    uint32_t s = lo(arg(c, 0));
    know(s);
    if (lo(arg(c, 1)) == 0x01660684u && locked(s)) { blocked("site state", s); return; } // the state the game resets a site to
    g_h[SITE_STATE].orig(c);
}
static void d_looted(GameCtx* c) {
    uint32_t h = lo(arg(c, 0)); uint32_t v = lo(arg(c, 1));
    if (v != 0) lock(h, "hideout looted");
    else if (locked(h)) { blocked("hideout loot refill", h); return; }
    g_h[LOOTED].orig(c);
}
static void d_sched(GameCtx* c) {
    uint32_t h = lo(arg(c, 0));
    if (lo(arg(c, 1)) == 0 && locked(h)) { blocked("hideout reset time", h); return; }
    g_h[SCHED_RESET].orig(c);
}
static void d_state_flag(GameCtx* c) {
    uint32_t h = lo(arg(c, 0)); uint32_t bit = lo(arg(c, 1)); bool on = (arg(c, 2) & 0xFF) != 0;
    if (bit == 10) {
        if (on) lock(h, "hideout disbanded");
        else if (locked(h)) { blocked("hideout regroup", h); return; }
    }
    g_h[STATE_FLAG].orig(c);
}
static void d_clear_forced(GameCtx* c) {
    uint32_t s = lo(arg(c, 0));
    if (locked(s)) { blocked("store lockdown end", s); return; }
    g_h[CLEAR_FORCED].orig(c);
}
static void d_recovery(GameCtx* c) {
    uint32_t h = lo(arg(c, 0));
    if (lo(arg(c, 1)) == 0 && locked(h)) { blocked("hideout recovery", h); return; }
    g_h[RECOVERY].orig(c);
}
static void d_item_e(GameCtx* c) { g_h[ITEM_EVENT_E].orig(c); lock(lo(arg(c, 0)), "items taken"); }
static void d_item(GameCtx* c) { g_h[ITEM_EVENT].orig(c); lock(lo(arg(c, 0)), "items taken"); }
static void d_alarm(GameCtx* c) { g_h[ALARM].orig(c); lock(lo(arg(c, 0)), "alarm"); }
static Handler g_d[kN] = { d_force_reset, d_site_state, d_looted, d_sched, d_state_flag, d_clear_forced, d_recovery, d_item_e, d_item, d_alarm };

static void VISE_CALL on_unlock(void*, vise_str_view_t, vise_str_view_t) {
    EnterCriticalSection(&g_lock); size_t n = g_locked.size(); g_locked.clear(); g_since.clear(); save(); LeaveCriticalSection(&g_lock);
    char b[96]; snprintf(b, sizeof b, "{\"e\":\"unlocked\",\"count\":%zu}", n); emit(b);
    snprintf(b, sizeof b, "[cyclelock] cycle over: %zu places may reopen", n); host_log(b); filelog(b);
}
static void VISE_CALL on_ask(void*, vise_str_view_t, vise_str_view_t) { state_event(); }
static void VISE_CALL on_lock(void*, vise_str_view_t, vise_str_view_t p) {
    std::string s(p.data ? p.data : "", p.len);
    size_t i = s.find("0x"); if (i == std::string::npos) return;
    lock((uint32_t)strtoul(s.c_str() + i + 2, nullptr, 16), "by hand");
}

extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR || host->size < offsetof(vise_host_api_v1, unregister_hook)) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    static const char n[] = "cyclelock", v[] = "1.0.0", a[] = "Cycle";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    InitializeCriticalSection(&g_lock);
    char dir[MAX_PATH]; GetModuleFileNameA(nullptr, dir, MAX_PATH);
    char* slash = strrchr(dir, '\\'); if (slash) *(slash + 1) = 0;
    snprintf(g_path, sizeof g_path, "%scyclelock_state.txt", dir);
    snprintf(g_log, sizeof g_log, "%scyclelock.log", dir);
    load();
    int ok = 0;
    for (int i = 0; i < kN; ++i) {
        vise_hook_desc_v1 d{}; d.size = sizeof d; d.target_rva = g_h[i].rva; d.detour = (void*)g_d[i]; d.original = (void**)&g_h[i].orig;
        vise_handle_t h{};
        if (host->register_hook(host->ctx, &d, &h) == VISE_OK) ++ok;
        else { char b[160]; snprintf(b, sizeof b, "[cyclelock] hook FAILED: %s", g_h[i].name); host_log(b); }
    }
    struct { const char* n; vise_event_fn f; } subs[] = { { "cyclelock.unlock_all", on_unlock }, { "cyclelock.ask", on_ask }, { "cyclelock.lock", on_lock } };
    for (auto& s : subs) { vise_handle_t h{}; vise_str_view_t nm{ s.n, strlen(s.n) }; host->subscribe_event(host->ctx, nm, s.f, nullptr, &h); }
    char b[160]; snprintf(b, sizeof b, "[cyclelock] ready: %d of %d hooks, %zu places shut, %zu known", ok, kN, g_locked.size(), g_known.size());
    host_log(b); filelog(b);
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) {}
