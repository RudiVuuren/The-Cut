// Fitness Events: a sensor for the Fitness Rewards script. It hooks two single game natives (found with Game Watch)
// and tells scripts on VISE's event bus:
//   "fitness.workout" {"kind":"strength"} / {"kind":"cardio"}  - the game's "workout complete" progress events
//   "fitness.health_boost" {}                                   - a health boost switched on (protein / healthy food)
// It also runs true fast movement on request: scripts send "fitness.speed" {"mult": 2.0} (1.0 = off). That uses the
// Fast Run engine from VISE Menu (MIT), whose technique and offsets are credited to ApolloVulpez / QuicksilverVI (MIT):
// it scales the local player's physics timestep, because the game's root-motion locomotion overwrites speed set by
// natives. All other rules live in scripts/fitness_rewards.luau (hot-reloadable).
#include <windows.h>
#include <stddef.h>
#include <string.h>
#include <stdio.h>
#include "vise.h"
#include <cmath>
#include <cstdlib>
#include "fast_run_hooks.hpp"

static const uint32_t EVT_STRENGTH_DONE = 0x92E7082E;
static const uint32_t EVT_CARDIO_DONE   = 0xC40A8FEC;
static const uint64_t RVA_EMIT_PROGRESS_FLOW_EVENT = 0x044BE030;
static const uint64_t RVA_SET_HEALTH_BOOST_ACTIVE  = 0x04507F50;

typedef struct { uint64_t* args; uint64_t* result; int32_t arg_count; } GameCtx;
typedef void (*Handler)(GameCtx*);
static Handler g_orig_flow = nullptr, g_orig_boost = nullptr;
static const vise_host_api_v1* g_host = nullptr;
static vise_menu::fast_run::FastRunEngine g_fast;
static float g_mult = 1.0f;
static bool g_fast_failed = false;

// natives for the "may it run fast now" check
static const uint64_t H_PLAYER_PED_ID   = 0x6471F11FF69D8A77ULL;

static void emit(const char* name, const char* json) {
    vise_str_view_t n{ name, strlen(name) }, p{ json, strlen(json) };
    g_host->emit_event(g_host->ctx, n, p, VISE_EVENT_EMIT_DEFERRED);
}
static void logs(const char* s) { vise_str_view_t v{ s, strlen(s) }; g_host->log(g_host->ctx, VISE_LOG_INFO, v); }

static void flow_detour(GameCtx* ctx) {
    if (ctx && ctx->args && ctx->arg_count >= 1) {
        uint32_t ev = (uint32_t)ctx->args[0];
        if (ev == EVT_STRENGTH_DONE) emit("fitness.workout", "{\"kind\":\"strength\"}");
        else if (ev == EVT_CARDIO_DONE) emit("fitness.workout", "{\"kind\":\"cardio\"}");
    }
    g_orig_flow(ctx);
}
static void boost_detour(GameCtx* ctx) {
    if (ctx && ctx->args && ctx->arg_count >= 3 && (uint32_t)ctx->args[2] != 0) emit("fitness.health_boost", "{}");
    g_orig_boost(ctx);
}
// ---- fast movement ----
static bool callp(uint64_t hash, const uint64_t ped[2], int extra_bools, uint64_t& out) {
    vise_native_ctx_v1 c{}; c.size = sizeof c; c.arg_count = 2 + extra_bools; c.args[0] = ped[0]; c.args[1] = ped[1];
    if (g_host->invoke_native(g_host->ctx, hash, &c) != VISE_OK || c.return_count < 1) return false;
    out = c.returns[0];
    return true;
}
static bool flag(uint64_t hash, const uint64_t ped[2], int extra_bools = 0) {
    uint64_t v = 0;
    return callp(hash, ped, extra_bools, v) && (uint32_t)v != 0;
}
static void VISE_CALL on_tick(void*, double) {
    if (g_fast_failed) return;
    if (!(g_mult > 1.01f)) { g_fast.update(false, false, 1.0f); return; }
    if (!g_fast.ensure_installed()) {
        g_fast_failed = true;
        logs("[fitness] fast movement: the game's movement code is not as expected (another speed mod already patched it?); off");
        return;
    }
    vise_native_ctx_v1 c{}; c.size = sizeof c;
    uint64_t ped[2] = { 0, 0 };
    if (g_host->invoke_native(g_host->ctx, H_PLAYER_PED_ID, &c) == VISE_OK && c.return_count >= 2) { ped[0] = c.returns[0]; ped[1] = c.returns[1]; }
    if (!ped[0] && !ped[1]) { g_fast.update(false, false, 1.0f); return; }
    // only on foot and on the ground, as VISE Menu does
    bool grounded = !flag(0x0E3B205C046D5EFDULL, ped)          // IS_PED_FALLING
                 && !flag(0xA7E3A4AAB81B1688ULL, ped)          // IS_PED_RAGDOLL
                 && !flag(0xED6A4B3D621CD89CULL, ped)          // IS_PED_SWIMMING
                 && !flag(0x18AFB44582A4E077ULL, ped, 1)       // IS_ENTITY_DEAD
                 && !flag(0xE2DA35F466854298ULL, ped, 3);      // IS_PED_IN_ANY_VEHICLE
    uint64_t sp = 0; float speed = 0;
    if (callp(0x5ACC207E04945AEFULL, ped, 0, sp)) { uint32_t b = (uint32_t)sp; memcpy(&speed, &b, 4); }
    g_fast.update(grounded, speed > 0.35f, g_mult);
}
static void VISE_CALL on_speed(void*, vise_str_view_t, vise_str_view_t payload) {
    // {"mult": 2.0}
    char buf[128] = {0};
    size_t n = payload.len < sizeof buf - 1 ? payload.len : sizeof buf - 1;
    memcpy(buf, payload.data, n);
    const char* m = strstr(buf, "mult");
    float v = 1.0f;
    if (m) { m = strchr(m, ':'); if (m) v = (float)atof(m + 1); }
    if (!std::isfinite(v) || v < 1.0f) v = 1.0f;
    if (v > 3.0f) v = 3.0f;
    g_mult = v;
    char b[96]; snprintf(b, sizeof b, "[fitness] fast movement x%.2f", v);
    logs(b);
}

static void hook(uint64_t rva, void* detour, Handler* orig, const char* name) {
    vise_hook_desc_v1 d{}; d.size = sizeof d; d.target_rva = rva; d.detour = detour; d.original = (void**)orig;
    vise_handle_t h{};
    char b[128]; snprintf(b, sizeof b, "[fitness] sensor hook %s: %s", name,
        g_host->register_hook(g_host->ctx, &d, &h) == VISE_OK ? "on" : "FAILED");
    logs(b);
}

extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR || host->size < offsetof(vise_host_api_v1, unregister_hook)) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    static const char n[] = "fitness_events", v[] = "1.1.0", a[] = "Hood Repair";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    hook(RVA_EMIT_PROGRESS_FLOW_EVENT, (void*)&flow_detour, &g_orig_flow, "workout complete");
    hook(RVA_SET_HEALTH_BOOST_ACTIVE, (void*)&boost_detour, &g_orig_boost, "health boost");
    vise_target_image_info_v1 img{}; img.size = sizeof img;
    if (host->target_image(host->ctx, &img) == VISE_OK) vise_menu::fast_run::g_fr_image_base = (std::uintptr_t)img.base_address;
    vise_handle_t th{}, eh{};
    host->register_tick(host->ctx, &on_tick, nullptr, &th);
    const char* ev = "fitness.speed";
    host->subscribe_event(host->ctx, vise_str_view_t{ ev, strlen(ev) }, &on_speed, nullptr, &eh);
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) { g_fast.deactivate(); }
