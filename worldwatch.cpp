// worldwatch.asi: logs the game's calls to activity stats, robbery sites, content locations, compounds and
// cooldowns, and passes each one to Luau as the event "worldwatch" {n = name, a = {args as hex}}.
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
    { "STATS::CHAL_ADD_GOAL_PROGRESS_FLOAT_BY_SCORE_ID", 0x03CCDD90 },
    { "STATS::CHAL_ADD_GOAL_PROGRESS_INT_BY_SCORE_ID", 0x03CCDDE0 },
    { "STATS::_FENCE_STOLEN_VEHICLES_METRIC", 0x0445D690 },
    { "STATS::_STATSTRACKER_LOG_VEHICLE", 0x04464D70 },
    { "STATS::_STATS_CHALLENGE_CANCEL", 0x044649C0 },
    { "STATS::_STATS_CHALLENGE_END_WITH_SCORE", 0x04464A00 },
    { "STATS::_STATS_CHALLENGE_END_WITH_TIME", 0x04464A50 },
    { "STATS::_STATS_CHALLENGE_NEW_BEST", 0x04464AA0 },
    { "STATS::_STATS_CHALLENGE_START", 0x04464AF0 },
    { "STATS::_STATS_CHALLENGE_UNLOCKED", 0x04464B40 },
    { "STATS::_STAT_BASKETBALL_SHOT_MADE", 0x044633E0 },
    { "STATS::_STAT_DRONE_RACE_BEGIN", 0x044635E0 },
    { "STATS::_STAT_DRONE_RACE_RESULT", 0x04463630 },
    { "STATS::_STAT_FISH_CAUGHT", 0x04463730 },
    { "STATS::_STAT_FISH_WEIGHED", 0x04463790 },
    { "STATS::_STAT_GOLF_HOLE_COMPLETE", 0x044637E0 },
    { "STATS::_STAT_GOLF_ROUND_COMPLETE", 0x04463850 },
    { "STATS::_STAT_GOLF_ROUND_ENDED", 0x044638A0 },
    { "STATS::_STAT_GOLF_ROUND_STARTED", 0x04463900 },
    { "STATS::_STAT_GYM_ENTERED", 0x04463A00 },
    { "STATS::_STAT_GYM_EXERCISE_RESULT", 0x04463A50 },
    { "STATS::_STAT_GYM_EXITED", 0x04463B00 },
    { "STATS::_STAT_HUNTER_ITEM_SOLD", 0x04463BA0 },
    { "STATS::_STAT_HUNTER_PED_SOLD", 0x04463C00 },
    { "STATS::_STAT_HUSTLE_RESULT", 0x04463C70 },
    { "STATS::_STAT_LOG_MONEY_EARNED", 0x044641C0 },
    { "STATS::_STAT_LOG_MONEY_FROM_SALE", 0x04464210 },
    { "STATS::_STAT_MINIGAME_AWARD", 0x044642B0 },
    { "STATS::_STAT_MISSION_START", 0x04464300 },
    { "STATS::_STAT_MISSION_STOP", 0x04464340 },
    { "STATS::_STAT_MODE_ACTIVATE", 0x04464840 },
    { "STATS::_STAT_MODE_DEACTIVATE", 0x04464890 },
    { "STATS::_STAT_OBJECTIVE_PROGRESS", 0x04464380 },
    { "STATS::_STAT_OBJECTIVE_SUCCEEDED", 0x044643D0 },
    { "STATS::_STAT_PAID_FOR_ITEM", 0x04464420 },
    { "STATS::_STAT_PAID_IN_CASH", 0x04464470 },
    { "STATS::_STAT_PAID_VALUE", 0x044644C0 },
    { "STATS::_STAT_PARTNER_ACTIVITY_START", 0x04464510 },
    { "STATS::_STAT_PLAYER_ARRESTED", 0x04464550 },
    { "STATS::_STAT_POOL_GAME_ENDED", 0x04464590 },
    { "STATS::_STAT_POOL_GAME_EXIT", 0x04464600 },
    { "STATS::_STAT_POOL_GAME_RESET", 0x04464650 },
    { "STATS::_STAT_POOL_SOLO_GAME_ENDED", 0x04464690 },
    { "STATS::_STAT_RACE_FINISHED", 0x044646E0 },
    { "STATS::_STAT_RECORD_VEHICLE_RACE_RESULT", 0x04464740 },
    { "STATS::_STAT_RECORD_WANTED_HEAT_LOST", 0x044647A0 },
    { "STATS::_STAT_SET_ACTIVITY_ACTIVE", 0x044647F0 },
    { "ENTITY::_SET_ENTITY_FULLY_LOOTED", 0x03C13A60 },
    { "INVENTORY::_INVENTORY_SELL_ITEM", 0x03E8B110 },
    { "MISC::_ADD_FORCED_EVENT_AT_COORDS", 0x0445C500 },
    { "MISC::_ADD_VALUE_TO_TRACKED_ACTIVITY", 0x03CCD790 },
    { "MISC::_ANNOUNCE_ACTIVITY_END", 0x044BCB30 },
    { "MISC::_ANNOUNCE_ACTIVITY_START", 0x044BCB90 },
    { "MISC::_CLEAR_STATE_FLAG_OF_CONTENT_LOCATION", 0x03CCE580 },
    { "MISC::_CONFIGURE_COOLDOWN_CONDITION_MULTIPLIER", 0x04A7FEF0 },
    { "MISC::_CONFIGURE_COOLDOWN_OUTCOME_DURATION", 0x04A7FF40 },
    { "MISC::_MARK_CONTENT_LOCATION_GROUP_FLAG", 0x03CD4C80 },
    { "MISC::_RECORD_OUTCOME_FOR_COOLDOWN", 0x04A8C980 },
    { "MISC::_REQUEST_UPDATE_CONTENT_LOCATION", 0x03CD6060 },
    { "MISC::_ROBBERY_SET_LOCATION_STATE", 0x04461440 },
    { "MISC::_SET_ACTIVE_CONTENT_LOCATION", 0x03CD63A0 },
    { "MISC::_SET_ACTIVITY_TYPE_ENABLED", 0x04A8DD10 },
    { "MISC::_SET_CONTENT_LOCATION_DEFAULT_STATE", 0x03CD6A60 },
    { "MISC::_SET_COOLDOWN_EXPIRY_TIME", 0x04A8EB10 },
    { "MISC::_SET_DISCOVERED_CONTENT_LOCATION", 0x03CD6C10 },
    { "MISC::_SET_HIDDEN_CONTENT_LOCATION", 0x03CD75F0 },
    { "MISC::_SET_INACTIVE_CONTENT_LOCATION", 0x03CD7690 },
    { "MISC::_SET_STATE_FLAG_OF_CONTENT_LOCATION", 0x03CD8A00 },
    { "MISC::_SET_UNAVAILABLE_CONTENT_LOCATION", 0x03CD8AA0 },
    { "MISC::_UNMARK_CONTENT_LOCATION_GROUP_FLAG", 0x03CD9B90 },
    { "POPULATION::_SET_OUTCOME_COOLDOWN_FOR_AREA", 0x04506DE0 },
    { "POPULATION::_SET_OUTCOME_COOLDOWN_FOR_INSTANCE", 0x04506E30 },
    { "SCRIPT::_CLEAR_FORCED_EVENT_SITE_STATE", 0x0445C810 },
    { "SCRIPT::_SET_CURRENT_ACTIVITY_STATE", 0x03C12BC0 },
    { "SCRIPT::_SET_ROBBERY_CONFIG_OVERRIDES", 0x0446A310 },
    { "SCRIPT::_SET_ROBBERY_FLAGS", 0x0446A360 },
    { "SCRIPT::_SET_ROBBERY_SAFE_STATE", 0x0446A410 },
    { "SCRIPT::_TOGGLE_ROBBERY_EVENTS_FOR_SCRIPT", 0x0446A580 },
    { "SCRIPT::_TRIGGER_ROBBERY_SITE_PED_REACTION", 0x0446A870 },
    { "VEHICLE::SET_CAN_RESPRAY_VEHICLE", 0x04A8E980 },
    { "VEHICLE::_SET_VEHICLE_ACTIVITY_RESTRICTED_UNTIL", 0x04A91970 },
    { "STATS::_FACTION_COMPOUND_METRIC_COMPLETED", 0x0445D960 },
};
static const int kN = sizeof g_w / sizeof g_w[0];
static const vise_host_api_v1* g_host = nullptr;
static FILE* g_file = nullptr;
static CRITICAL_SECTION g_lock;

static void host_log(const char* s) { if (g_host) { vise_str_view_t v{ s, strlen(s) }; g_host->log(g_host->ctx, VISE_LOG_INFO, v); } }
static bool safe_read(uint64_t addr, void* out, size_t n) {
    SIZE_T got = 0;
    return addr > 0x10000 && addr < 0x00007FFFFFFFFFFFull && ReadProcessMemory(GetCurrentProcess(), (LPCVOID)addr, out, n, &got) && got == n;
}

static void record(int i, GameCtx* c) {
    if (!g_file) return;
    W& w = g_w[i];
    int na = c->arg_count < 10 ? c->arg_count : 10;
    uint64_t key = 1469598103934665603ull;
    for (int a = 0; a < na; ++a) key = (key ^ c->args[a]) * 1099511628211ull;
    DWORD now = GetTickCount();
    if (key == w.last_key && now - w.last_ms < 2000) return;
    if (now / 1000 != w.sec) { w.sec = now / 1000; w.in_sec = 0; }
    if (++w.in_sec > 15) return; // a busy function: at most 15 a second
    w.last_key = key; w.last_ms = now;
    SYSTEMTIME t; GetLocalTime(&t);
    char p[1024]; int pl = snprintf(p, sizeof p, "{\"n\":\"%s\",\"a\":[", w.name);
    EnterCriticalSection(&g_lock);
    fprintf(g_file, "%02u:%02u:%02u.%03u %s [", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, w.name);
    for (int a = 0; a < na; ++a) {
        fprintf(g_file, a ? ",0x%llX" : "0x%llX", (unsigned long long)c->args[a]);
        if (pl < 900) pl += snprintf(p + pl, sizeof p - pl, a ? ",\"0x%llX\"" : "\"0x%llX\"", (unsigned long long)c->args[a]);
    }
    fprintf(g_file, "]");
    if (c->result) fprintf(g_file, " = 0x%llX", (unsigned long long)c->result[0]);
    for (int a = 0; a < na; ++a) {
        uint64_t v = c->args[a];
        if (v < 0x100000000ull) continue; // small values are numbers or hashes, not pointers
        uint8_t b[0x40];
        if (!safe_read(v, b, sizeof b)) continue;
        fprintf(g_file, "\n    arg%d ->", a);
        for (int k = 0; k < 0x40; ++k) fprintf(g_file, (k % 32 == 0) ? "\n      %02X" : " %02X", b[k]);
    }
    fprintf(g_file, "\n");
    fflush(g_file);
    LeaveCriticalSection(&g_lock);
    snprintf(p + pl, sizeof p - pl, "]}");
    static const char ev[] = "worldwatch";
    vise_str_view_t name{ ev, sizeof ev - 1 }, payload{ p, strlen(p) };
    g_host->emit_event(g_host->ctx, name, payload, VISE_EVENT_EMIT_DEFERRED);
}

static void detour_0(GameCtx* c){ g_w[0].orig(c); record(0,c); }
static void detour_1(GameCtx* c){ g_w[1].orig(c); record(1,c); }
static void detour_2(GameCtx* c){ g_w[2].orig(c); record(2,c); }
static void detour_3(GameCtx* c){ g_w[3].orig(c); record(3,c); }
static void detour_4(GameCtx* c){ g_w[4].orig(c); record(4,c); }
static void detour_5(GameCtx* c){ g_w[5].orig(c); record(5,c); }
static void detour_6(GameCtx* c){ g_w[6].orig(c); record(6,c); }
static void detour_7(GameCtx* c){ g_w[7].orig(c); record(7,c); }
static void detour_8(GameCtx* c){ g_w[8].orig(c); record(8,c); }
static void detour_9(GameCtx* c){ g_w[9].orig(c); record(9,c); }
static void detour_10(GameCtx* c){ g_w[10].orig(c); record(10,c); }
static void detour_11(GameCtx* c){ g_w[11].orig(c); record(11,c); }
static void detour_12(GameCtx* c){ g_w[12].orig(c); record(12,c); }
static void detour_13(GameCtx* c){ g_w[13].orig(c); record(13,c); }
static void detour_14(GameCtx* c){ g_w[14].orig(c); record(14,c); }
static void detour_15(GameCtx* c){ g_w[15].orig(c); record(15,c); }
static void detour_16(GameCtx* c){ g_w[16].orig(c); record(16,c); }
static void detour_17(GameCtx* c){ g_w[17].orig(c); record(17,c); }
static void detour_18(GameCtx* c){ g_w[18].orig(c); record(18,c); }
static void detour_19(GameCtx* c){ g_w[19].orig(c); record(19,c); }
static void detour_20(GameCtx* c){ g_w[20].orig(c); record(20,c); }
static void detour_21(GameCtx* c){ g_w[21].orig(c); record(21,c); }
static void detour_22(GameCtx* c){ g_w[22].orig(c); record(22,c); }
static void detour_23(GameCtx* c){ g_w[23].orig(c); record(23,c); }
static void detour_24(GameCtx* c){ g_w[24].orig(c); record(24,c); }
static void detour_25(GameCtx* c){ g_w[25].orig(c); record(25,c); }
static void detour_26(GameCtx* c){ g_w[26].orig(c); record(26,c); }
static void detour_27(GameCtx* c){ g_w[27].orig(c); record(27,c); }
static void detour_28(GameCtx* c){ g_w[28].orig(c); record(28,c); }
static void detour_29(GameCtx* c){ g_w[29].orig(c); record(29,c); }
static void detour_30(GameCtx* c){ g_w[30].orig(c); record(30,c); }
static void detour_31(GameCtx* c){ g_w[31].orig(c); record(31,c); }
static void detour_32(GameCtx* c){ g_w[32].orig(c); record(32,c); }
static void detour_33(GameCtx* c){ g_w[33].orig(c); record(33,c); }
static void detour_34(GameCtx* c){ g_w[34].orig(c); record(34,c); }
static void detour_35(GameCtx* c){ g_w[35].orig(c); record(35,c); }
static void detour_36(GameCtx* c){ g_w[36].orig(c); record(36,c); }
static void detour_37(GameCtx* c){ g_w[37].orig(c); record(37,c); }
static void detour_38(GameCtx* c){ g_w[38].orig(c); record(38,c); }
static void detour_39(GameCtx* c){ g_w[39].orig(c); record(39,c); }
static void detour_40(GameCtx* c){ g_w[40].orig(c); record(40,c); }
static void detour_41(GameCtx* c){ g_w[41].orig(c); record(41,c); }
static void detour_42(GameCtx* c){ g_w[42].orig(c); record(42,c); }
static void detour_43(GameCtx* c){ g_w[43].orig(c); record(43,c); }
static void detour_44(GameCtx* c){ g_w[44].orig(c); record(44,c); }
static void detour_45(GameCtx* c){ g_w[45].orig(c); record(45,c); }
static void detour_46(GameCtx* c){ g_w[46].orig(c); record(46,c); }
static void detour_47(GameCtx* c){ g_w[47].orig(c); record(47,c); }
static void detour_48(GameCtx* c){ g_w[48].orig(c); record(48,c); }
static void detour_49(GameCtx* c){ g_w[49].orig(c); record(49,c); }
static void detour_50(GameCtx* c){ g_w[50].orig(c); record(50,c); }
static void detour_51(GameCtx* c){ g_w[51].orig(c); record(51,c); }
static void detour_52(GameCtx* c){ g_w[52].orig(c); record(52,c); }
static void detour_53(GameCtx* c){ g_w[53].orig(c); record(53,c); }
static void detour_54(GameCtx* c){ g_w[54].orig(c); record(54,c); }
static void detour_55(GameCtx* c){ g_w[55].orig(c); record(55,c); }
static void detour_56(GameCtx* c){ g_w[56].orig(c); record(56,c); }
static void detour_57(GameCtx* c){ g_w[57].orig(c); record(57,c); }
static void detour_58(GameCtx* c){ g_w[58].orig(c); record(58,c); }
static void detour_59(GameCtx* c){ g_w[59].orig(c); record(59,c); }
static void detour_60(GameCtx* c){ g_w[60].orig(c); record(60,c); }
static void detour_61(GameCtx* c){ g_w[61].orig(c); record(61,c); }
static void detour_62(GameCtx* c){ g_w[62].orig(c); record(62,c); }
static void detour_63(GameCtx* c){ g_w[63].orig(c); record(63,c); }
static void detour_64(GameCtx* c){ g_w[64].orig(c); record(64,c); }
static void detour_65(GameCtx* c){ g_w[65].orig(c); record(65,c); }
static void detour_66(GameCtx* c){ g_w[66].orig(c); record(66,c); }
static void detour_67(GameCtx* c){ g_w[67].orig(c); record(67,c); }
static void detour_68(GameCtx* c){ g_w[68].orig(c); record(68,c); }
static void detour_69(GameCtx* c){ g_w[69].orig(c); record(69,c); }
static void detour_70(GameCtx* c){ g_w[70].orig(c); record(70,c); }
static void detour_71(GameCtx* c){ g_w[71].orig(c); record(71,c); }
static void detour_72(GameCtx* c){ g_w[72].orig(c); record(72,c); }
static void detour_73(GameCtx* c){ g_w[73].orig(c); record(73,c); }
static void detour_74(GameCtx* c){ g_w[74].orig(c); record(74,c); }
static void detour_75(GameCtx* c){ g_w[75].orig(c); record(75,c); }
static void detour_76(GameCtx* c){ g_w[76].orig(c); record(76,c); }
static void detour_77(GameCtx* c){ g_w[77].orig(c); record(77,c); }
static void detour_78(GameCtx* c){ g_w[78].orig(c); record(78,c); }
static void detour_79(GameCtx* c){ g_w[79].orig(c); record(79,c); }
static void detour_80(GameCtx* c){ g_w[80].orig(c); record(80,c); }
static void detour_81(GameCtx* c){ g_w[81].orig(c); record(81,c); }
static Handler g_d[] = { detour_0, detour_1, detour_2, detour_3, detour_4, detour_5, detour_6, detour_7, detour_8, detour_9, detour_10, detour_11, detour_12, detour_13, detour_14, detour_15, detour_16, detour_17, detour_18, detour_19, detour_20, detour_21, detour_22, detour_23, detour_24, detour_25, detour_26, detour_27, detour_28, detour_29, detour_30, detour_31, detour_32, detour_33, detour_34, detour_35, detour_36, detour_37, detour_38, detour_39, detour_40, detour_41, detour_42, detour_43, detour_44, detour_45, detour_46, detour_47, detour_48, detour_49, detour_50, detour_51, detour_52, detour_53, detour_54, detour_55, detour_56, detour_57, detour_58, detour_59, detour_60, detour_61, detour_62, detour_63, detour_64, detour_65, detour_66, detour_67, detour_68, detour_69, detour_70, detour_71, detour_72, detour_73, detour_74, detour_75, detour_76, detour_77, detour_78, detour_79, detour_80, detour_81 };

extern "C" __declspec(dllexport) vise_status_t VISE_CALL vise_plugin_init(const vise_host_api_v1* host, vise_plugin_info_v1* info) {
    if (!host || host->abi_major != VISE_ABI_MAJOR || host->size < offsetof(vise_host_api_v1, unregister_hook)) return VISE_ERR_ABI_MISMATCH;
    g_host = host;
    static const char n[] = "worldwatch", v[] = "1.3.0", a[] = "The Cut";
    info->size = sizeof *info; info->abi_major = VISE_ABI_MAJOR;
    info->abi_minor = host->abi_minor < VISE_ABI_MINOR ? host->abi_minor : VISE_ABI_MINOR;
    info->name = { n, sizeof n - 1 }; info->version = { v, sizeof v - 1 }; info->author = { a, sizeof a - 1 };
    InitializeCriticalSection(&g_lock);
    char dir[MAX_PATH]; GetModuleFileNameA(nullptr, dir, MAX_PATH);
    char* slash = strrchr(dir, '\\'); if (slash) *(slash + 1) = 0;
    strncat(dir, "worldwatch", MAX_PATH - strlen(dir) - 1);
    SYSTEMTIME t; GetLocalTime(&t);
    char path[MAX_PATH];
    snprintf(path, sizeof path, "%s\\world-%04u%02u%02u-%02u%02u%02u.log", dir, t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
    // the call log is for research only: written when worldwatch\log_on.txt exists
    char flag[MAX_PATH]; snprintf(flag, sizeof flag, "%s\\log_on.txt", dir);
    if (GetFileAttributesA(flag) != INVALID_FILE_ATTRIBUTES) g_file = fopen(path, "w");
    int ok = 0;
    for (int i = 0; i < kN; ++i) {
        vise_hook_desc_v1 d{}; d.size = sizeof d; d.target_rva = g_w[i].rva; d.detour = (void*)g_d[i]; d.original = (void**)&g_w[i].orig;
        vise_handle_t h{};
        if (host->register_hook(host->ctx, &d, &h) == VISE_OK) ++ok;
        else { char b[160]; snprintf(b, sizeof b, "[worldwatch] hook FAILED: %s", g_w[i].name); host_log(b); }
    }
    char b[MAX_PATH + 64]; snprintf(b, sizeof b, "[worldwatch] watching %d of %d functions%s%s", ok, kN, g_file ? " into " : "", g_file ? path : "");
    host_log(b);
    return VISE_OK;
}
extern "C" __declspec(dllexport) void VISE_CALL vise_plugin_shutdown(const vise_host_api_v1*) { if (g_file) { fclose(g_file); g_file = nullptr; } }
