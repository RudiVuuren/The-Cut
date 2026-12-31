// worldwatch.asi (The Cut): passes the game's calls to a few activity, arrest and loot functions to Luau as the event
// "worldwatch" {n = name, a = {args as hex}}. Repeats of the same call within 2 s, and more than 15 a second of one
// function, are dropped.
#include <windows.h>
#include <stdio.h>
#include <stddef.h>
#include <string.h>
#include <stdint.h>
#include "vise.h"

typedef struct { uint64_t* args; uint64_t* result; int32_t arg_count; } GameCtx;
typedef void (*Handler)(GameCtx*);
struct W { const char* name; uint64_t rva; Handler orig; uint64_t last_key; DWORD last_ms; DWORD sec; int in_sec; };
static W g_w[] = {
    { "STATS::_STAT_BASKETBALL_SHOT_MADE", 0x044633E0 },
    { "STATS::_STAT_FISH_CAUGHT", 0x04463730 },
    { "STATS::_STAT_GOLF_HOLE_COMPLETE", 0x044637E0 },
    { "STATS::_STAT_GOLF_ROUND_ENDED", 0x044638A0 },
    { "STATS::_STAT_GOLF_ROUND_STARTED", 0x04463900 },
    { "STATS::_STAT_GYM_EXERCISE_RESULT", 0x04463A50 },
    { "STATS::_STAT_GYM_EXITED", 0x04463B00 },
    { "STATS::_STAT_HUNTER_ITEM_SOLD", 0x04463BA0 },
    { "STATS::_STAT_HUNTER_PED_SOLD", 0x04463C00 },
    { "STATS::_STAT_PLAYER_ARRESTED", 0x04464550 },
    { "STATS::_STAT_POOL_GAME_ENDED", 0x04464590 },
    { "STATS::_STAT_POOL_GAME_EXIT", 0x04464600 },
    { "STATS::_STAT_POOL_SOLO_GAME_ENDED", 0x04464690 },
    { "STATS::_STAT_RECORD_VEHICLE_RACE_RESULT", 0x04464740 },
    { "INVENTORY::_INVENTORY_CREATE_ITEM_COLLECTION_BY_SLOT", 0x03E89CA0 },
    { "MISC::_ANNOUNCE_ACTIVITY_END", 0x044BCB30 },
    { "MISC::_ANNOUNCE_ACTIVITY_START", 0x044BCB90 },
};
static const int kN = (int)(sizeof g_w / sizeof g_w[0]);
static const vise_host_api_v1* g_host = nullptr;

static void report(int i, GameCtx* c) {
    W& w = g_w[i];
    int na = c->arg_count < 10 ? c->arg_count : 10;
    uint64_t key = 1469598103934665603ull;
    for (int a = 0; a < na; ++a) key = (key ^ c->args[a]) * 1099511628211ull;
    DWORD now = GetTickCount();
    if (key == w.last_key && now - w.last_ms < 2000) return;
    if (now / 1000 != w.sec) { w.sec = now / 1000; w.in_sec = 0; }
    if (++w.in_sec > 15) return;
    w.last_key = key; w.last_ms = now;
    char p[1024]; int pl = snprintf(p, sizeof p, "{\"n\":\"%s\",\"a\":[", w.name);
    for (int a = 0; a < na && pl < 900; ++a)
        pl += snprintf(p + pl, sizeof p - pl, a ? ",\"0x%llX\"" : "\"0x%llX\"", (unsigned long long)c->args[a]);
    snprintf(p + pl, sizeof p - pl, "]}");
    static const char ev[] = "worldwatch";
    vise_str_view_t name{ ev, sizeof ev - 1 }, payload{ p, strlen(p) };
    g_host->emit_event(g_host->ctx, name, payload, VISE_EVENT_EMIT_DEFERRED);
}

static void detour_0(GameCtx* c){ g_w[0].orig(c); report(0,c); }
static void detour_1(GameCtx* c){ g_w[1].orig(c); report(1,c); }
static void detour_2(GameCtx* c){ g_w[2].orig(c); report(2,c); }
static void detour_3(GameCtx* c){ g_w[3].orig(c); report(3,c); }
static void detour_4(GameCtx* c){ g_w[4].orig(c); report(4,c); }
static void detour_5(GameCtx* c){ g_w[5].orig(c); report(5,c); }
static void detour_6(GameCtx* c){ g_w[6].orig(c); report(6,c); }
static void detour_7(GameCtx* c){ g_w[7].orig(c); report(7,c); }
static void detour_8(GameCtx* c){ g_w[8].orig(c); report(8,c); }
static void detour_9(GameCtx* c){ g_w[9].orig(c); report(9,c); }
static void detour_10(GameCtx* c){ g_w[10].orig(c); report(10,c); }
static void detour_11(GameCtx* c){ g_w[11].orig(c); report(11,c); }
static void detour_12(GameCtx* c){ g_w[12].orig(c); report(12,c); }
static void detour_13(GameCtx* c){ g_w[13].orig(c); report(13,c); }
static void detour_14(GameCtx* c){ g_w[14].orig(c); report(14,c); }
static void detour_15(GameCtx* c){ g_w[15].orig(c); report(15,c); }
static void detour_16(GameCtx* c){ g_w[16].orig(c); report(16,c); }
static Handler g_d[] = { detour_0, detour_1, detour_2, detour_3, detour_4, detour_5, detour_6, detour_7, detour_8, detour_9, detour_10, detour_11, detour_12, detour_13, detour_14, detour_15, detour_16 };

extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR || host->size < offsetof(vise_host_api_v1, unregister_hook)) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    static const char n[] = "worldwatch", v[] = "1.5.0", a[] = "The Cut";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    for (int i = 0; i < kN; ++i) {
        vise_hook_desc_v1 d{}; d.size = sizeof d; d.target_rva = g_w[i].rva; d.detour = (void*)g_d[i]; d.original = (void**)&g_w[i].orig;
        vise_handle_t h{};
        host->register_hook(host->ctx, &d, &h);
    }
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) {}
