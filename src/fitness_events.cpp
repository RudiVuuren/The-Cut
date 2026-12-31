// fitness_events.asi (The Cut): tells scripts when the game reports a finished workout, as the event
// "fitness.workout" {"kind":"strength"} or {"kind":"cardio"}. It hooks the game's progress-event function.
#include <windows.h>
#include <stddef.h>
#include <string.h>
#include "vise.h"

static const uint32_t EVT_STRENGTH_DONE = 0x92E7082E;
static const uint32_t EVT_CARDIO_DONE   = 0xC40A8FEC;
static const uint64_t RVA_EMIT_PROGRESS_FLOW_EVENT = 0x044BE030;

typedef struct { uint64_t* args; uint64_t* result; int32_t arg_count; } GameCtx;
typedef void (*Handler)(GameCtx*);
static Handler g_orig_flow = nullptr;
static const vise_host_api_v1* g_host = nullptr;

static void emit(const char* name, const char* json) {
    vise_str_view_t n{ name, strlen(name) }, p{ json, strlen(json) };
    g_host->emit_event(g_host->ctx, n, p, VISE_EVENT_EMIT_DEFERRED);
}
static void flow_detour(GameCtx* ctx) {
    if (ctx && ctx->args && ctx->arg_count >= 1) {
        uint32_t ev = (uint32_t)ctx->args[0];
        if (ev == EVT_STRENGTH_DONE) emit("fitness.workout", "{\"kind\":\"strength\"}");
        else if (ev == EVT_CARDIO_DONE) emit("fitness.workout", "{\"kind\":\"cardio\"}");
    }
    g_orig_flow(ctx);
}

extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR || host->size < offsetof(vise_host_api_v1, unregister_hook)) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    static const char n[] = "fitness_events", v[] = "2.0.0", a[] = "The Cut";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    vise_hook_desc_v1 d{}; d.size = sizeof d; d.target_rva = RVA_EMIT_PROGRESS_FLOW_EVENT; d.detour = (void*)&flow_detour;
    d.original = (void**)&g_orig_flow;
    vise_handle_t h{};
    host->register_hook(host->ctx, &d, &h);
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) {}
