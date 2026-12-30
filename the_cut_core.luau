--!nonstrict
-- The Cut: rob every place and do every activity, while Captain Aldo Méndez takes his cut.
--
-- The cycle: robbed places stay shut (plugins\cyclelock.asi blocks the game's reopening) until every place on the
-- list is robbed and every activity is done; then everything reopens and a new cycle starts.
-- Méndez: every 20 minutes he takes 50% of all your money (cash, then bank; at least $10,000). Paying early keeps
-- the minutes you had left. Can't pay: he takes what you have and his cops chase you for 10 minutes (5 stars,
-- tracked). Each activity adds 20 minutes, once per round (a round ends when all of them have). His clock stops
-- during missions, races, with the map open, and while you do an activity that can still add time.
--
-- Sources: places from scripts\lib\the_cut_places.luau (Completionist VI lists); activities from the game's stats
-- reports (plugins\worldwatch.asi) and workouts (plugins\fitness_events.asi). The phone app is scripts\the_cut.luau
-- (events "thecut.ask" -> "thecut.state", "thecut.pay", "thecut.dev"). Each story save keeps its own data
-- (save blobs "TheCut" and "TheCut Sites").
local TAG = "[the cut] "
local GameUI = require("game_ui")
local PLACES = require("the_cut_places")

local function N(name, sig, ...)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if ok then return a, b, c end
    return nil
end
local function tip(title, body) pcall(GameUI.notice, "tip", title, body or "", { seconds = 5 }) end
local function u32(v) return (tonumber(v) or 0) % 4294967296 end
local function hex_list(t)
    local out = {}
    for k in pairs(t) do table.insert(out, string.format("%08X", k)) end
    return table.concat(out, ",")
end
local function key_list(t)
    local out = {}
    for k in pairs(t) do table.insert(out, tostring(k)) end
    return table.concat(out, ",")
end
local function clock_text(t)
    t = math.abs(math.floor(t))
    if t >= 3600 then return string.format("%d:%02d:%02d", t // 3600, (t // 60) % 60, t % 60) end
    return string.format("%d:%02d", t // 60, t % 60)
end

---------------------------------------------------------------------------------------------------------- activities
-- Golf and mini golf share the golf reports (golf course 0xFA872B31; mini golf courses have their own hashes). Only
-- golf sends HOLE_COMPLETE. Mini golf: ROUND_ENDED(1, 0) = round finished, ROUND_ENDED(0, 1) = left early.
local golf_holes = 0
local ACTIVITIES = {
    { id = "fish", name = "Catch a fish", calls = { "STATS::_STAT_FISH_CAUGHT" } },
    { id = "hunt", name = "Sell a hunt", calls = { "STATS::_STAT_HUNTER_PED_SOLD", "STATS::_STAT_HUNTER_ITEM_SOLD" } },
    -- RESULT(race, ?, finished, position, prize): won = (.., 1, 1, 10000), quit = (.., 0, 6, 0)
    { id = "race", name = "Finish a race", calls = { "STATS::_STAT_RECORD_VEHICLE_RACE_RESULT" },
      ok = function(a) return tonumber(a[3]) == 1 end },
    { id = "car", name = "Sell a vehicle", calls = { "STATS::_FENCE_STOLEN_VEHICLES_METRIC" } },
    { id = "cardio", name = "Cardio workout", calls = {} },     -- see the gym below
    { id = "strength", name = "Strength workout", calls = {} },
    -- GAME_ENDED(table, ?, ?, left_early, 1)
    { id = "pool", name = "Play pool", calls = { "STATS::_STAT_POOL_GAME_ENDED", "STATS::_STAT_POOL_SOLO_GAME_ENDED" },
      ok = function(a, name) return name ~= "STATS::_STAT_POOL_GAME_ENDED" or tonumber(a[4]) == 0 end },
    { id = "kayak", name = "Kayak for 2 minutes", calls = {} },  -- see the rides below
    { id = "jetski", name = "Jet ski for 2 minutes", calls = {} },
    { id = "bicycle", name = "Ride a bicycle for 2 minutes", calls = {} },
    { id = "hoops", name = "Basketball: make a shot", calls = { "STATS::_STAT_BASKETBALL_SHOT_MADE" } },
    { id = "golf", name = "Golf: finish a hole", calls = { "STATS::_STAT_GOLF_HOLE_COMPLETE" },
      ok = function() golf_holes += 1 return true end },
    { id = "minigolf", name = "Mini golf: finish a round", calls = { "STATS::_STAT_GOLF_ROUND_ENDED" },
      ok = function(a) return golf_holes == 0 and tonumber(a[1]) == 1 end },
}
local ACT_BY_ID, BY_CALL = {}, {}
for _, a in ipairs(ACTIVITIES) do
    ACT_BY_ID[a.id] = a
    for _, c in ipairs(a.calls) do BY_CALL[c] = BY_CALL[c] or {} table.insert(BY_CALL[c], a) end
end
-- Rides: 2 minutes in one of these models (64-bit model keys, names from shyncf data/vehicles.tsv).
local RIDE_MODELS = {
    ["590417B30B283C70"] = "kayak", -- Crest Kayak
    ["56A1339AB42CC155"] = "jetski", ["22E9AE3CD4DC5EFF"] = "jetski", ["5C11A6E01395A464"] = "jetski", -- Seashark
    -- BMX, Cruiser, Crusher, Erode, Lombike, Scorcher, Aerobike
    ["70D54E4D43616BCB"] = "bicycle", ["C90B5928E300DA7F"] = "bicycle", ["475005FA83394E3E"] = "bicycle",
    ["80E3E11FE143AFD4"] = "bicycle", ["51FE21298AB08763"] = "bicycle", ["B8A9409BD69C586C"] = "bicycle",
    ["C6886898E7AAE4AF"] = "bicycle",
}
-- Gym: STATS::_STAT_GYM_EXERCISE_RESULT(gym, exercise, reps, ok) comes after each set (ok: 1 good, 0 failed).
-- Cardio is one exercise (0xC98031BF) and counts on the game's "workout complete" (fitness.workout {kind}); that
-- also comes after every strength set, so strength counts after 3 good sets in one gym visit.
local CARDIO_EXERCISE, STRENGTH_SETS = 0xC98031BF, 3
local GYMS = { -- shyncf data/locations/gyms.tsv
    { 1413.7, 1766.2 }, { -1016.4, -996.7 }, { 1468.0, 2638.2 }, { -1038.6, -1258.6 }, { -3.7, -959.1 },
    { 1890.6, 1601.2 }, { -367.4, 1510.0 }, { 2016.1, 403.8 }, { 1600.3, 367.7 }, { -821.0, -564.0 }, { 1899.5, 1597.5 },
}
local ROD_WEAPON = 0xCCCA787D -- fishing rod in hand
local RACE_ACTIVITY = 0x7A5E4819 -- the race's ANNOUNCE_ACTIVITY_START / _END

------------------------------------------------------------------------------------------------------------ state
-- Everything here is per story save (see "Saves" below).
local cycle_no = 1
local done = {}      -- activity id -> true (this cycle's checklist)
local robbed = {}    -- place index -> true
local skipped = {}   -- place index -> true (can't be robbed: no longer counts)
local sites = {}     -- robbery site / hideout hashes shut through cyclelock this cycle
local sprays = {}    -- Paint & Spray content locations shut after a sale this cycle
local credited = {}  -- activity id -> true: already added its 20 minutes this round
local paused = false -- nothing counts, Méndez's clock stops, robbed places stay shut
local BOSS_EVERY, BOSS_MIN, BOSS_CUT = 20 * 60, 10000, 0.5
local boss_left = BOSS_EVERY -- seconds until Méndez collects

local clock = 0
local ended_at = -100        -- when a cycle ended / places were reopened (the shut watch waits a moment)
local refresh_blips = true
local state_wanted = true    -- the app wants a fresh state
local reopen = nil           -- a reopen job, run a moment after cyclelock lets go
local ride_time = {}         -- ride id -> seconds this round
local persist = nil          -- set under "Saves"

local function save() if persist then pcall(persist) end end

local function places_total() local n = 0 for i = 1, #PLACES do if not skipped[i] then n += 1 end end return n end
local function places_robbed() local n = 0 for i in pairs(robbed) do if not skipped[i] then n += 1 end end return n end
local function activities_done() local n = 0 for _, a in ipairs(ACTIVITIES) do if done[a.id] then n += 1 end end return n end
local function player()
    return N("PLAYER::PLAYER_PED_ID", "->h")
end
local function player_pos()
    local p = player()
    if not p then return nil end
    local x, y, z = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", p, false)
    if type(x) ~= "number" then return nil end
    return x, y, z
end
local function nearest_places(x, y, count, only_left)
    local list = {}
    for i, pl in ipairs(PLACES) do
        if not skipped[i] and (not only_left or not robbed[i]) then
            local dx, dy = pl[3] - x, pl[4] - y
            table.insert(list, { i = i, d = math.sqrt(dx * dx + dy * dy) })
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    local out = {}
    for k = 1, math.min(count, #list) do out[k] = list[k] end
    return out
end
local function nearest_left()
    local x, y = player_pos()
    return x and nearest_places(x, y, 1, true)[1] or nil
end

------------------------------------------------------------------------------------------------- opening, cycles
-- Reopening (as the Cooldown Manager mod does): each shut site / hideout is reset, and each place's map location
-- loses its lock flags.
local LOCK_BITS = { 1, 7, 9, 10, 11, 13, 17, 19 } -- 13 = "Currently closed"
local function do_reopen(job)
    local now = N("MISC::GET_GAME_TIMER", "->i32") or 0
    local n = 0
    for h in pairs(job.sites) do
        N("MISC::_SET_COOLDOWN_EXPIRY_TIME", "u32,i32->", h, now)
        N("MISC::_SET_RECOVERY_TIME_OF_COMPOUND", "u32,i32->", h, 0)
        N("MISC::_SET_SCHEDULED_RESET_TIME_OF_COMPOUND", "u32,i32->", h, 0)
        N("MISC::_SET_LOOTED_FLAGS_OF_COMPOUND", "u32,u32->", h, 0)
        N("MISC::_SET_STATE_FLAG_OF_COMPOUND", "u32,i32,b,u32->", h, 10, false, 0x77E1632D)
        N("MISC::_CLEAR_FORCED_EVENT", "u32->", h)
        N("SCRIPT::_SET_ROBBERY_SITE_STATE", "u32,i32->", h, 0)
        N("SCRIPT::_FORCE_RESET_ROBBERY_SITE", "u32,b,b,b->", h, true, false, true)
        n += 1
    end
    for _, loc in ipairs(job.places) do
        if loc ~= 0 then
            for _, bit in ipairs(LOCK_BITS) do N("MISC::_CLEAR_STATE_FLAG_OF_CONTENT_LOCATION", "u32,i32->", loc, bit) end
            N("MISC::_SET_UNAVAILABLE_CONTENT_LOCATION", "u32,b->", loc, false)
            N("MISC::_CLEAR_FORCED_EVENT", "u32->", loc)
            N("MISC::_REQUEST_UPDATE_CONTENT_LOCATION", "u32->", loc)
        end
    end
    vise.log(string.format("%sreopened %d sites and %d places", TAG, n, #job.places))
end
-- Reopen every place on the list (and its game timeout); robberies start from 0.
local function clear_timeouts()
    ended_at = clock
    pcall(vise.events.emit, "cyclelock.unlock_all", {})
    local job = { sites = {}, places = {}, at = clock }
    for h in pairs(sites) do job.sites[h] = true end
    for h in pairs(sprays) do table.insert(job.places, h) end
    for _, pl in ipairs(PLACES) do
        if pl[7] ~= 0 then job.sites[pl[7]] = true end
        table.insert(job.places, pl[6])
    end
    reopen = job
    sites, sprays, robbed = {}, {}, {}
    refresh_blips = true
    save()
end
local function end_cycle(why)
    vise.log(string.format("%scycle %d over (%s)", TAG, cycle_no, why))
    ended_at = clock
    pcall(vise.events.emit, "cyclelock.unlock_all", {})
    local job = { sites = sites, places = {}, at = clock }
    for i in pairs(robbed) do table.insert(job.places, PLACES[i][6]) end
    for h in pairs(sprays) do table.insert(job.places, h) end
    reopen = job
    sites, sprays, robbed, done, ride_time = {}, {}, {}, {}, {}
    cycle_no += 1
    refresh_blips = true
    save()
    tip("Cycle " .. (cycle_no - 1) .. " complete", "Everything reopens")
end
-- Start this cycle over: everything reopens; robberies, activities and Méndez's round start from 0.
local function reset_cycle()
    clear_timeouts()
    done, ride_time, credited = {}, {}, {}
    save()
end
local function check_end()
    if places_robbed() >= places_total() and activities_done() == #ACTIVITIES and clock - ended_at > 30 then
        end_cycle("all robbed, all activities done")
    end
end

----------------------------------------------------------------------------------------------------------- Méndez
local CASH, BANK = 0x96F2DE61, 0x545AA73A
local function money(n)
    local s = tostring(math.floor(n)):reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return "$" .. s:gsub("^,", "")
end
local function balance(set)
    local v = tonumber(N("VISE::_ADD_CASH", "u32,i64->i64", set, 0))
    return (v ~= nil and v > 0) and v or 0
end
local function wealth() return balance(CASH) + balance(BANK) end
local function boss_owed() return math.max(BOSS_MIN, math.floor(wealth() * BOSS_CUT)) end
local function take_up_to(amount)
    local got = 0
    for _, set in ipairs({ CASH, BANK }) do
        local before = balance(set)
        local want = math.min(amount - got, before)
        if want > 0 then
            N("VISE::_ADD_CASH", "u32,i64->i64", set, -want)
            got += math.max(0, before - balance(set))
        end
        if got >= amount then break end
    end
    return got
end

-- Heat: 5 stars now and after 5 minutes, and your position goes to the police every 5 s while they chase you.
-- (As the old crime mod did: lift any cap on the wanted score, report you, push the stars until they stick.)
local SEARCH_TYPE = 1533223899
local report_set = nil
local function report_player()
    local p = player()
    local x, y, z = player_pos()
    if not p or not x then return false end
    local function send(set)
        local r = N("LAW::_CREATE_LAW_DISPATCH_RESPONSE_FOR_COORDS", "h,v3,i32,i32,u32,i32,b->i32",
            p, x, y, z, set[1], set[2], SEARCH_TYPE, set[3], set[4])
        return type(r) == "number" and r ~= -1
    end
    if report_set ~= nil and send(report_set) then return true end
    for _, a in ipairs({ 0, 1, 2, 3, 4 }) do for _, u in ipairs({ 0, 1, 2, 4 }) do
        for _, ex in ipairs({ 0, 1, -1 }) do for _, f in ipairs({ false, true }) do
            if send({ a, u, ex, f }) then report_set = { a, u, ex, f } return true end
        end end
    end end
    return false
end
local heat = { left = 0, call = 0, track = 0, stars_until = -100, chased = false }
local function heat_start() heat.left, heat.call, heat.track = 600, 0, 0 end
local function heat_clear()
    if heat.left <= 0 and not heat.chased then return end
    heat.left, heat.chased, heat.stars_until = 0, false, -100
    local p = player()
    if p then N("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", p) end
    tip("Méndez called off the cops", "")
end
local function heat_tick(dt)
    if heat.left <= 0 then return end
    heat.left -= dt
    heat.call -= dt
    heat.track -= dt
    local p = player()
    if not p then return end
    if heat.call <= 0 then
        heat.call = 300
        N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", -1)
        report_player()
        heat.stars_until = clock + 10
        tip("Captain Méndez called the cops", "")
    end
    local w = N("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", p) or 0
    if clock < heat.stars_until and w < 5 then N("PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32->", p, 5) end
    heat.chased = w > 0
    if w > 0 and heat.track <= 0 then heat.track = 5 report_player() end
    if heat.left <= 0 then heat.chased = false tip("Méndez called off the cops", "") end
end

local function boss_pay(why)
    local owed = boss_owed()
    local got = take_up_to(owed)
    boss_left = math.max(0, boss_left) + BOSS_EVERY -- paying early keeps the minutes you had left
    if got < owed then
        heat_start()
        tip("Couldn't pay Méndez", "Short " .. money(owed - got))
    else
        tip("Paid Méndez " .. money(got), "")
    end
    vise.log(string.format("%sMéndez (%s): took %d of %d", TAG, why, got, owed))
    save()
end

-- Each activity adds 20 minutes once per round; the round starts over when all of them have.
local function credit(a)
    if credited[a.id] then return end
    credited[a.id] = true
    boss_left += BOSS_EVERY
    local n = 0
    for _ in pairs(credited) do n += 1 end
    if n >= #ACTIVITIES then credited = {} end
    tip("Méndez timer +20 min", "")
    save()
end

-- What stops his clock.
local busy = {}                         -- activity id -> clock it started (golf, minigolf, pool, race)
local ride_at, ride_id = -100, nil      -- last second on a kayak / jet ski / bicycle
local in_mission, in_gym, rod_in_hand, menu_open = false, false, false, false
local function is_busy()
    if menu_open or in_mission or heat.left > 0 then return true end
    if rod_in_hand and not credited.fish then return true end
    if in_gym and not (credited.cardio and credited.strength) then return true end
    if clock - ride_at < 2.5 and ride_id and not credited[ride_id] then return true end
    for id, at in pairs(busy) do
        if clock - at > 1800 then busy[id] = nil
        elseif id == "race" or not credited[id] then return true end -- a race always stops it, like a mission
    end
    return false
end

------------------------------------------------------------------------------------------------- counting things
local function complete(a, how)
    if paused or a == nil then return end
    credit(a)
    if done[a.id] then return end
    done[a.id] = true
    vise.log(string.format("%sactivity done: %s (%s)", TAG, a.name, how))
    tip(a.name .. " done", string.format("%d/%d Activities", activities_done(), #ACTIVITIES))
    save()
    check_end()
end
local function mark_robbed(i, why)
    if robbed[i] then return end
    robbed[i] = true
    refresh_blips = true
    local pl = PLACES[i]
    tip(pl[2] .. " robbed", string.format("%d/%d Robberies", places_robbed(), places_total()))
    vise.log(string.format("%srobbed %s (%s)", TAG, pl[2], why))
    local site = if pl[7] ~= 0 then pl[7] else nil
    local near = N("SCRIPT::_GET_NEAREST_ROBBERY_SITE", "v3,f32,b,b->u32", pl[3], pl[4], pl[5], 60.0, false, false)
    for _, h in ipairs({ site or 0, near or 0 }) do
        if type(h) == "number" and h ~= 0 and not sites[h] then
            sites[h] = true
            pcall(vise.events.emit, "cyclelock.lock", { h = string.format("0x%08X", h) })
        end
    end
    save()
    check_end()
end

-- A place is robbed when its map location shows "Currently closed" (bit 13): stores never close for the night.
-- Robbed places, and sprays after a sale, are shut again if the game reopens them mid-cycle.
local CLOSED_BIT = 0x2000
local function keep_shut(loc)
    N("MISC::_SET_STATE_FLAG_OF_CONTENT_LOCATION", "u32,i32->", loc, 13)
    N("MISC::_REQUEST_UPDATE_CONTENT_LOCATION", "u32->", loc)
end
local function watch_closed()
    if paused or clock - ended_at < 20 then return end
    for h in pairs(sprays) do
        local flags = N("MISC::_GET_STATE_FLAGS_OF_CONTENT_LOCATION", "u32->i32", h)
        if type(flags) == "number" and bit32.band(flags, CLOSED_BIT) == 0 then keep_shut(h) end
    end
    for i, pl in ipairs(PLACES) do
        if pl[6] ~= 0 then
            local flags = N("MISC::_GET_STATE_FLAGS_OF_CONTENT_LOCATION", "u32->i32", pl[6])
            if type(flags) == "number" then
                if bit32.band(flags, CLOSED_BIT) ~= 0 then
                    if not robbed[i] and not skipped[i] then mark_robbed(i, "closed") end
                elseif robbed[i] then
                    keep_shut(pl[6])
                end
            end
        end
    end
end

-- The game's reports (worldwatch.asi), one event per call.
local last_sale = -100
local good_sets, last_exercise, last_exercise_at = 0, nil, -100
local workout = nil -- { at, kind }: the game's "workout complete", settled on the tick
pcall(vise.events.on, "worldwatch", function(e)
    if type(e) ~= "table" or type(e.n) ~= "string" then return end
    local n, a = e.n, (if type(e.a) == "table" then e.a else {})
    -- what stops Méndez's clock
    if n == "STATS::_STAT_GOLF_ROUND_STARTED" then
        golf_holes = 0
        busy[if u32(a[1]) == 0xFA872B31 then "golf" else "minigolf"] = clock
    elseif n == "STATS::_STAT_GOLF_ROUND_ENDED" then busy.golf, busy.minigolf = nil, nil
    elseif n == "STATS::_STAT_POOL_GAME_EXIT" then busy.pool = clock -- (sitting down at the table)
    elseif n == "STATS::_STAT_POOL_GAME_ENDED" or n == "STATS::_STAT_POOL_SOLO_GAME_ENDED" then busy.pool = nil
    elseif n == "STATS::_STAT_RECORD_VEHICLE_RACE_RESULT" then busy.race = nil
    elseif (n == "MISC::_ANNOUNCE_ACTIVITY_START" or n == "MISC::_ANNOUNCE_ACTIVITY_END") and u32(a[2]) == RACE_ACTIVITY then
        busy.race = if n == "MISC::_ANNOUNCE_ACTIVITY_START" then clock else nil
    end
    -- Paint & Spray: after a sale the game shuts the spray (bit 13 on its content location); it stays shut all cycle
    if n == "STATS::_FENCE_STOLEN_VEHICLES_METRIC" then last_sale = clock end
    if n == "MISC::_SET_STATE_FLAG_OF_CONTENT_LOCATION" and tonumber(a[2]) == 13 and clock - last_sale < 20 then
        local h = u32(a[1])
        local is_place = false
        for _, pl in ipairs(PLACES) do if pl[6] == h then is_place = true break end end
        if h ~= 0 and not is_place and not sprays[h] then
            sprays[h] = true
            save()
            tip("Paint & Spray closed", "Until the cycle ends")
        end
    end
    -- the gym
    if n == "STATS::_STAT_GYM_EXERCISE_RESULT" then
        last_exercise, last_exercise_at = u32(a[2]), clock
        if u32(a[4]) == 1 and last_exercise ~= CARDIO_EXERCISE then
            good_sets += 1
            if good_sets >= STRENGTH_SETS then good_sets = 0 complete(ACT_BY_ID.strength, "3 good sets") end
        end
    elseif n == "STATS::_STAT_GYM_EXITED" then
        good_sets = 0
    end
    -- activities
    for _, act in ipairs(BY_CALL[n] or {}) do
        if act.ok == nil or act.ok(a, n) then complete(act, n) end
    end
end)
pcall(vise.events.on, "fitness.workout", function(e)
    workout = { at = clock, kind = if type(e) == "table" then e.kind else nil }
end)
local function workout_tick()
    if workout == nil then return end
    local fresh = last_exercise_at >= workout.at - 180
    if not fresh and clock - workout.at < 5 then return end -- the exercise report can come just after
    local kind = workout.kind or (if fresh and last_exercise == CARDIO_EXERCISE then "cardio" else "strength")
    workout = nil
    if kind == "cardio" then complete(ACT_BY_ID.cardio, "workout complete") end -- (strength counts by its sets)
end

-- Rides: 2 minutes in one counts (and starts over).
local function model_key(v)
    local m = N("ENTITY::GET_ENTITY_MODEL", "h->u64", v)
    if type(m) ~= "string" then return nil end
    return (m:gsub("^0x", "")):upper()
end
local function watch_ride(dt)
    if paused then return end
    local p = player()
    if not p or N("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", p, false) ~= true then return end
    local v = N("PED::GET_VEHICLE_PED_IS_USING", "h->h", p)
    local id = v and RIDE_MODELS[model_key(v) or ""]
    if not id then return end
    ride_at, ride_id = clock, id
    ride_time[id] = (ride_time[id] or 0) + dt
    if ride_time[id] >= 120 then ride_time[id] = 0 complete(ACT_BY_ID[id], "2 minutes") end
end

-- Robbed sites and hideouts from cyclelock: the place is the listed one nearby (hideouts are big compounds).
pcall(vise.events.on, "cyclelock", function(e)
    if type(e) ~= "table" or e.e ~= "locked" then return end
    local h = tonumber(tostring(e.h))
    if h then sites[h] = true end
    local x, y = player_pos()
    local near = x and nearest_places(x, y, 1, false)[1]
    if near and near.d < (if PLACES[near.i][1] == "gang" then 160 else 80) then
        mark_robbed(near.i, "site " .. tostring(e.h))
    else
        save()
    end
end)

------------------------------------------------------------------------------------------------------- the map
-- Places still to rob, with the app icon, under their own "The Cut" filter row on the pause map.
local blips, style = {}, nil
local function draw_blips()
    refresh_blips = false
    for _, id in pairs(blips) do pcall(GameUI.map.remove_blip, id) end
    blips = {}
    if style == nil then
        local okr, row = pcall(GameUI.map.row, "the_cut", { label = "The Cut", image = "media/the_cut.png" })
        local oks, spr = pcall(GameUI.map.sprite, "the_cut_pin", { image = "media/the_cut.png", shape = "circle", fit = "cover", rim = 0 })
        local o = { scale = 0.8 }
        if oks and type(spr) == "number" then o.sprite = spr end
        if okr and type(row) == "number" then o.category = row end
        local ok, st = pcall(GameUI.map.style, "the_cut_to_rob", o)
        style = if ok and type(st) == "number" then st else false
    end
    for i, pl in ipairs(PLACES) do
        if not robbed[i] and not skipped[i] then
            local opts = { text = pl[2] .. " (to rob)" }
            if style then opts.style = style end
            local ok, id = pcall(GameUI.map.blip, { x = pl[3], y = pl[4], z = pl[5] }, opts)
            if ok and type(id) == "number" then blips[i] = id end
        end
    end
end

------------------------------------------------------------------------------------------------- Méndez's clock
local hud = nil -- { text, warn, heat }
local wants_pay = false
pcall(vise.events.on, "thecut.pay", function() wants_pay = true end)
local look_t = 0
local function boss_tick(dt)
    if paused then
        hud = { text = "THE CUT PAUSED" }
        return
    end
    if wants_pay then
        wants_pay = false
        if wealth() < boss_owed() then tip("Insufficient Funds", "") else boss_pay("paid early") end
    end
    heat_tick(dt)
    look_t += dt
    if look_t > 0.5 then
        look_t = 0
        local okm, on = pcall(vise.story.is_mission_active)
        in_mission = okm and on == true
        local p = player()
        rod_in_hand = p ~= nil and N("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", p) == ROD_WEAPON
        local x, y = player_pos()
        in_gym = false
        if x then for _, g in ipairs(GYMS) do if (g[1] - x) ^ 2 + (g[2] - y) ^ 2 < 35 * 35 then in_gym = true break end end end
    end
    menu_open = N("MISC::_GET_PAUSE_STATE_FLAGS", "->b") == true
    local before = boss_left
    local stopped = is_busy()
    if not stopped then boss_left -= dt end
    for _, w in ipairs({ 300, 60 }) do
        if before > w and boss_left <= w then tip(string.format("Pay Méndez in %d min", w // 60), money(boss_owed())) end
    end
    if boss_left <= 0 then boss_left = 0 boss_pay("time up") end
    local hot = heat.left > 0
    hud = {
        text = string.format("%s   %s%s", if hot then "MÉNDEZ HEAT" else "MÉNDEZ PAYMENT",
            clock_text(if hot then heat.left else boss_left), if stopped and not hot then "  II" else ""),
        warn = not hot and boss_left < 300,
        heat = hot,
    }
end
-- Always on screen, top centre: dark; orange in the last 5 minutes; red while his cops chase you.
pcall(vise.ui.on_hud, function()
    local h = hud
    if h == nil then return end
    local SIZE, PAD = 32, 20
    local vw = 1920
    local okv, w0 = pcall(vise.ui.viewport_size)
    if okv and type(w0) == "number" and w0 > 0 then vw = w0 end
    local tw, th = 320, SIZE
    local okm, mw, mh = pcall(vise.ui.measure_text_px, h.text, SIZE, 2)
    if okm and type(mw) == "number" and mw > 0 then tw, th = mw, (tonumber(mh) or SIZE) end
    local x, y = (vw - tw - PAD * 2) / 2, 6
    local r, g, b, a = 0.04, 0.04, 0.05, 0.70
    if h.heat then r, g, b, a = 0.80, 0.10, 0.10, 0.90 elseif h.warn then r, g, b, a = 0.90, 0.40, 0.10, 0.90 end
    vise.ui.draw_rect(x, y, tw + PAD * 2, th + 16, r, g, b, a, 12.0)
    local ok, drew = pcall(vise.ui.draw_text_px, x + PAD, y + 8, h.text, SIZE, 1, 1, 1, 1, 2, 0)
    if not (ok and drew) then vise.ui.draw_text(x + PAD, y + 8, h.text, 1, 1, 1, 1) end
end)

------------------------------------------------------------------------------------------------------- the app
pcall(vise.events.on, "thecut.ask", function() state_wanted = true end)
local KIND_ORDER = { { "store", "Stick ups" }, { "shop", "Pawn shops & jewelers" }, { "bank", "Banks" },
    { "loan", "Payday loans" }, { "gang", "Gang hideouts" } }
local function send_state()
    state_wanted = false
    local owed, have = boss_owed(), wealth()
    local st = { cycle = cycle_no, robbed = places_robbed(), places = places_total(), done = activities_done(),
        total = #ACTIVITIES, kinds = {}, activities = {}, paused = paused,
        boss_owed = money(owed), boss_short = have < owed, boss_left = math.floor(boss_left), boss_paused = is_busy() }
    for _, k in ipairs(KIND_ORDER) do
        local got, all = 0, 0
        for i, pl in ipairs(PLACES) do
            if pl[1] == k[1] and not skipped[i] then all += 1 if robbed[i] then got += 1 end end
        end
        table.insert(st.kinds, { label = k[2], detail = string.format("%d/%d", got, all) })
    end
    for _, a in ipairs(ACTIVITIES) do
        table.insert(st.activities, { id = a.id, label = a.name, done = done[a.id] == true, time = not credited[a.id] })
    end
    -- every place by distance, one line each (robbed|km|x|y|name), in pieces of up to ~900 bytes: an event carries
    -- at most 1,024 values and its strings are size-limited
    local x, y = player_pos()
    if x then
        st.list = {}
        local piece, size = {}, 0
        for _, n in ipairs(nearest_places(x, y, #PLACES, false)) do
            local pl = PLACES[n.i]
            local l = string.format("%d|%.1f km|%.1f|%.1f|%s", if robbed[n.i] then 1 else 0, n.d / 1000, pl[3], pl[4], pl[2])
            if size + #l > 900 and #piece > 0 then table.insert(st.list, table.concat(piece, "\n")) piece, size = {}, 0 end
            table.insert(piece, l)
            size += #l + 1
        end
        if #piece > 0 then table.insert(st.list, table.concat(piece, "\n")) end
    end
    pcall(vise.events.emit, "thecut.state", st)
end

-- Developer tests from the app ("thecut.dev" {c, a}), run on the tick where natives work.
local dev_queue = {}
pcall(vise.events.on, "thecut.dev", function(e) if type(e) == "table" then table.insert(dev_queue, e) end end)
local DEV = {
    pause = function(a)
        paused = a == true
        if paused then heat_clear() end
        tip(if paused then "The Cut paused" else "The Cut resumed", "")
    end,
    timer = function(a) boss_left = tonumber(a) or boss_left end,
    heat = function() heat_start() end,
    clear_heat = function() heat_clear() end,
    skip = function()
        local n = nearest_left()
        if n then skipped[n.i] = true refresh_blips = true tip(PLACES[n.i][2] .. " skipped", "") end
    end,
    rob = function() local n = nearest_left() if n then mark_robbed(n.i, "test") end end,
    locks = function() pcall(vise.events.emit, "cyclelock.ask", {}) end,
    act_on = function(a) complete(ACT_BY_ID[tostring(a)], "test") end,
    act_off = function(a) done[tostring(a)] = nil end,
    reset = function() reset_cycle() tip("Cycle " .. cycle_no .. " reset", "") end,
    reset_all = function() reset_cycle() cycle_no = 1 tip("Back to cycle 1", "") end,
    timeouts = function() clear_timeouts() tip("Robbery timeouts cleared", "") end,
    ["end"] = function() end_cycle("test") end,
}
local function dev_tick()
    while #dev_queue > 0 do
        local e = table.remove(dev_queue, 1)
        local f = DEV[tostring(e.c)]
        if f then
            f(e.a)
            vise.log(TAG .. "developer: " .. tostring(e.c) .. (if e.a ~= nil then " " .. tostring(e.a) else ""))
            save()
        end
        state_wanted = true
    end
end

--------------------------------------------------------------------------------------------------------- saves
-- Everything in "state" lives in the story save the player has loaded; a save without our data starts fresh.
local SAVE_CORE, SAVE_SITES = "TheCut", "TheCut Sites"
local save_gen = nil
persist = function()
    if save_gen == nil then return end
    local core = string.format("v1;c=%d;d=%s;r=%s;k=%s;b=%d;cr=%s;p=%d;s=%s", cycle_no, key_list(done), key_list(robbed),
        key_list(skipped), math.floor(boss_left), key_list(credited), if paused then 1 else 0, hex_list(sprays))
    pcall(vise.gameui.save_set, SAVE_CORE, save_gen, core)
    pcall(vise.gameui.save_set, SAVE_SITES, save_gen, hex_list(sites))
end
local function field(str, key) return string.match(str, ";" .. key .. "=([^;]*)") end
local function apply_save(core, site_list)
    done, robbed, skipped, credited, sprays, sites, ride_time = {}, {}, {}, {}, {}, {}, {}
    cycle_no, boss_left, paused = 1, BOSS_EVERY, false
    if core then
        cycle_no = tonumber(field(core, "c")) or 1
        for id in string.gmatch(field(core, "d") or "", "[%w_]+") do done[id] = true end
        for n in string.gmatch(field(core, "r") or "", "%d+") do robbed[tonumber(n)] = true end
        for n in string.gmatch(field(core, "k") or "", "%d+") do skipped[tonumber(n)] = true end
        boss_left = tonumber(field(core, "b")) or BOSS_EVERY
        for id in string.gmatch(field(core, "cr") or "", "[%w_]+") do credited[id] = true end
        paused = field(core, "p") == "1"
        for h in string.gmatch(field(core, "s") or "", "%x+") do sprays[tonumber(h, 16)] = true end
    end
    for h in string.gmatch(site_list or "", "%x+") do sites[tonumber(h, 16)] = true end
    heat.left, heat.chased = 0, false
    ended_at = clock
    -- cyclelock keeps one list for every save: make it this save's
    pcall(vise.events.emit, "cyclelock.unlock_all", {})
    for h in pairs(sites) do pcall(vise.events.emit, "cyclelock.lock", { h = string.format("0x%08X", h) }) end
    refresh_blips, state_wanted = true, true
end
local function save_tick()
    local okg, gen, core, why = pcall(vise.gameui.save_get, SAVE_CORE)
    if not okg or type(gen) ~= "number" or gen == save_gen or why == "not_read" then return end
    local _, _, site_list = pcall(vise.gameui.save_get, SAVE_SITES)
    save_gen = gen
    if core ~= nil then
        apply_save(core, if type(site_list) == "string" then site_list else nil)
        vise.log(string.format("%sstory save %d: loaded", TAG, gen))
    else
        apply_save(nil, nil)
        vise.log(string.format("%sstory save %d: a fresh start", TAG, gen))
    end
    persist()
end

---------------------------------------------------------------------------------------------------------- ticks
local lock_ask_t, closed_t, ride_t, save_t = 0, 0, 0, 0
vise.on_tick(function(dt)
    dt = (type(dt) == "number" and dt > 0 and dt < 1) and dt or 0.033
    clock += dt
    pcall(save_tick)
    pcall(dev_tick)
    pcall(workout_tick)
    pcall(boss_tick, dt)
    if state_wanted then pcall(send_state) end
    if refresh_blips then pcall(draw_blips) end
    ride_t += dt
    if ride_t > 1 then pcall(watch_ride, ride_t) ride_t = 0 end
    closed_t += dt
    if closed_t > 2 then closed_t = 0 pcall(watch_closed) end
    lock_ask_t += dt
    if lock_ask_t > 20 then lock_ask_t = 0 pcall(vise.events.emit, "cyclelock.ask", {}) end
    save_t += dt
    if save_t > 10 then save_t = 0 save() end -- (Méndez's clock)
    if reopen and clock - reopen.at > 1 then local job = reopen reopen = nil pcall(do_reopen, job) end
    pcall(GameUI.update)
end)
vise.log(TAG .. "loaded: " .. #PLACES .. " places, " .. #ACTIVITIES .. " activities")
