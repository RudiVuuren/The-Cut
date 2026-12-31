// loottake.asi (The Cut): takes loot pieces (or an emptied bag) out of an inventory the way a fence does, through
// INVENTORY::_INVENTORY_USE_STACKABLE_ITEM (0x57630A15EAAA0AC4) with a remove request: Luau can't build it (it holds a
// pointer to a second block). Request layout from VC Network's shop.rs / shopfence.rs (boink821-ux, after Merge Da Bags
// by NaveeleaL, MIT): s[0] -> block (block[2] = 0x5C1D1191FBC36CF7), s[1] kind ("sold" 0x644AFCBE / "removed"
// 0x2580F5BB), s[2] item << 32, s[3..4] the item's script guid, s[5] count.
//
// Luau: vise.events.emit("loottake.remove", { inv = <id>, item = <u32>, g = "<32 hex script guid>", n = <count>, kind = <u32> })
// Done on the next tick (the game's script thread).
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include "vise.h"

static const vise_host_api_v1* g_host;
static const uint64_t USE_STACKABLE = 0x57630A15EAAA0AC4ull;
struct Req { int32_t inv; uint32_t item; uint8_t g[16]; char gs[33]; int64_t n; uint32_t kind; };
static Req g_q[64]; static int g_qn = 0;
static CRITICAL_SECTION g_cs;

static bool json_field(const char* js, size_t n, const char* key, char* out, size_t cap) {
    char pat[32]; snprintf(pat, sizeof pat, "\"%s\"", key);
    const char* p = strstr(js, pat); if (!p || p >= js + n) return false;
    p += strlen(pat);
    while (p < js + n && (*p == ':' || *p == ' ' || *p == '"')) ++p;
    size_t k = 0;
    while (p < js + n && *p != '"' && *p != ',' && *p != '}' && k + 1 < cap) out[k++] = *p++;
    out[k] = 0; return k > 0;
}
static void VISE_CALL on_remove(void*, vise_str_view_t, vise_str_view_t payload) {
    char buf[1024]; size_t n = payload.len < sizeof buf - 1 ? payload.len : sizeof buf - 1;
    memcpy(buf, payload.data, n); buf[n] = 0;
    char inv_s[32], item_s[32], g_s[64], n_s[32], k_s[32];
    Req r{};
    if (!json_field(buf, n, "inv", inv_s, sizeof inv_s) || !json_field(buf, n, "item", item_s, sizeof item_s)
        || !json_field(buf, n, "g", g_s, sizeof g_s) || strlen(g_s) != 32 || !json_field(buf, n, "n", n_s, sizeof n_s)) {
        return;
    }
    r.inv = (int32_t)strtoll(inv_s, nullptr, 0);
    r.item = (uint32_t)strtoull(item_s, nullptr, 0);
    r.n = strtoll(n_s, nullptr, 0);
    r.kind = json_field(buf, n, "kind", k_s, sizeof k_s) ? (uint32_t)strtoull(k_s, nullptr, 0) : 0x2580F5BBu;
    memcpy(r.gs, g_s, 33);
    for (int i = 0; i < 16; ++i) { char h[3] = { g_s[i * 2], g_s[i * 2 + 1], 0 }; r.g[i] = (uint8_t)strtoul(h, nullptr, 16); }
    EnterCriticalSection(&g_cs);
    if (g_qn < 64) g_q[g_qn++] = r;
    LeaveCriticalSection(&g_cs);
}
static void VISE_CALL on_tick(void*, double) {
    Req q[64]; int qn;
    EnterCriticalSection(&g_cs); qn = g_qn; memcpy(q, g_q, sizeof(Req) * qn); g_qn = 0; LeaveCriticalSection(&g_cs);
    for (int i = 0; i < qn; ++i) {
        alignas(16) static uint64_t block[4]; alignas(16) static uint64_t s[16];
        memset(block, 0, sizeof block); memset(s, 0, sizeof s);
        block[2] = 0x5C1D1191FBC36CF7ull;
        s[0] = (uint64_t)(uintptr_t)block;
        s[1] = q[i].kind;
        s[2] = (uint64_t)q[i].item << 32;
        uint32_t g4[4]; memcpy(g4, q[i].g, 16);
        s[3] = (uint64_t)g4[0] | (uint64_t)g4[1] << 32;
        s[4] = (uint64_t)g4[2] | (uint64_t)g4[3] << 32;
        s[5] = (uint64_t)(q[i].n > 0 ? q[i].n : 1);
        vise_native_ctx_v1 c{}; c.size = sizeof c; c.arg_count = 2;
        c.args[0] = (uint64_t)(uint32_t)q[i].inv;
        c.args[1] = (uint64_t)(uintptr_t)s;
        g_host->invoke_native(g_host->ctx, USE_STACKABLE, &c);
    }
}
extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    InitializeCriticalSection(&g_cs);
    static const char n[] = "loottake", v[] = "1.2.0", a[] = "The Cut";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    static const char ev[] = "loottake.remove";
    vise_handle_t h{}, t{};
    vise_status_t st = host->subscribe_event(host->ctx, vise_str_view_t{ ev, sizeof ev - 1 }, on_remove, nullptr, &h);
    vise_status_t st2 = host->register_tick(host->ctx, on_tick, nullptr, &t);
    (void)st; (void)st2;
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) {}
