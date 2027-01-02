--!nonstrict
-- The Cut: rob every place while Captain Aldo Méndez, a corrupt cop, takes his cut.
--
-- Rounds: every 20 minutes Méndez takes 50% of everything you have (dirty money, cash, bank; at least $10,000) and
-- wants his job done (rob one of the 10 nearest places). Short on money or job missed: his cops hunt you (5 stars,
-- always spotted, better aim every 2 minutes, up to heat 4) until you pay him off with 75%, which is taken at once
-- when you can. Busted or killed outside a mission: he takes everything and the cycle resets. Only missions and the
-- pause map stop his clock.
-- Loot: every piece in your stash bags (carried or in any trunk) becomes dirty money 30 s after you last add to them,
-- so nothing can be sold. Each activity launders all of it into your bank, once per activity per round.
-- Robbed places stay shut (plugins\cyclelock.asi) and count only with your loot near them; when every place is robbed
-- everything reopens and a new cycle starts.
--
-- Needs: plugins\cyclelock.asi (keeps places shut, reports robberies), plugins\worldwatch.asi (the game's stats
-- reports), plugins\fitness_events.asi (workouts), plugins\loottake.asi (takes loot out of bags). Places come from
-- the_cut_places.luau (Completionist VI lists); the phone app is the_cut.luau (events "thecut.ask" -> "thecut.state",
-- "thecut.pay", "thecut.dev"). Each story save keeps its own data (save blobs "TheCut" and "TheCut Sites").
local GameUI = require("game_ui")
local PLACES = require("the_cut_places")

local function N(name, sig, ...)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if ok then return a, b, c end
    return nil
end
-- Only a notice's second line shows in game, so the whole message goes there. Short; Title Case unless a sentence.
-- Tips stay longer the longer they are: 4 s plus a second per 10 letters (up to 12 s), or more if asked.
local function tip(text, secs)
    local t = math.clamp(4 + #tostring(text) / 10, 4, 12)
    pcall(GameUI.notice, "tip", "The Cut", text, { seconds = math.max(t, secs or 0) })
end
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
    { id = "fish", name = "Fishing: Catch a fish", calls = { "STATS::_STAT_FISH_CAUGHT" } },
    { id = "hunt", name = "Hunting: Sell a hunt", calls = { "STATS::_STAT_HUNTER_PED_SOLD", "STATS::_STAT_HUNTER_ITEM_SOLD" } },
    -- RESULT(race, ?, finished, position, prize): won = (.., 1, 1, 10000), quit = (.., 0, 6, 0)
    { id = "race", name = "Racing: Finish a race", calls = { "STATS::_STAT_RECORD_VEHICLE_RACE_RESULT" },
      ok = function(a) return tonumber(a[3]) == 1 end },
    { id = "gym", name = "Gym: Finish a workout", calls = {} },     -- cardio or strength, see the gym below
    -- GAME_ENDED(table, ?, ?, left_early, 1)
    { id = "pool", name = "Pool: Play a game", calls = { "STATS::_STAT_POOL_GAME_ENDED", "STATS::_STAT_POOL_SOLO_GAME_ENDED" },
      ok = function(a, name) return name ~= "STATS::_STAT_POOL_GAME_ENDED" or tonumber(a[4]) == 0 end },
    { id = "kayak", name = "Kayak: 2 minutes", calls = {} },  -- see the rides below
    { id = "jetski", name = "Jet Ski: 2 minutes", calls = {} },
    { id = "bicycle", name = "Bicycle: 2 minutes", calls = {} },
    { id = "hoops", name = "Basketball: Make a shot", calls = { "STATS::_STAT_BASKETBALL_SHOT_MADE" } },
    { id = "golf", name = "Golf: Complete a hole", calls = { "STATS::_STAT_GOLF_HOLE_COMPLETE" },
      ok = function() golf_holes += 1 return true end },
    { id = "minigolf", name = "Mini Golf: Finish a session", calls = { "STATS::_STAT_GOLF_ROUND_ENDED" },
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
local done = {}      -- activity id -> true (this cycle's checklist)
local robbed = {}    -- place index -> true
local skipped = {}   -- place index -> true (can't be robbed: no longer counts)
local sites = {}     -- robbery site / hideout hashes shut through cyclelock this cycle
local paused = false -- nothing counts, Méndez's clock stops, robbed places stay shut
local dirty = 0       -- dirty money: everything you earn lands here, out of your pocket, until an activity launders it
local BOSS_EVERY, BOSS_MIN, BOSS_CUT, BRIBE_CUT = 20 * 60, 10000, 0.5, 0.75
local boss_left = BOSS_EVERY -- seconds until Méndez collects

local clock = 0
local ended_at = -100        -- when a cycle ended / places were reopened (the shut watch waits a moment)
local refresh_blips = true
local state_wanted = true    -- the app wants a fresh state
local reopen = nil           -- a reopen job, run a moment after cyclelock lets go
local ride_time = {}         -- ride id -> seconds this round
local persist = nil          -- set under "Saves"

local function save() if persist then pcall(persist) end end

-- Dealers (Yasmani, Tyrone, Moses, Dunk) are never robbed or shut: Tropik Haze is Yasmani's store front.
local DEALER = {}
for i, pl in ipairs(PLACES) do if pl[2] == "Tropik Haze" then DEALER[i] = true end end
-- Only gangs, banks, jewelers and pawn shops are robbery targets (no convenience-store stick ups, no payday loans).
local TARGET_KIND = { gang = true, bank = true, shop = true }
for i, pl in ipairs(PLACES) do if not TARGET_KIND[pl[1]] then DEALER[i] = true end end
local function is_skipped(i) return skipped[i] == true or DEALER[i] == true end
local function places_total() local n = 0 for i = 1, #PLACES do if not is_skipped(i) then n += 1 end end return n end
local function places_robbed() local n = 0 for i in pairs(robbed) do if not is_skipped(i) then n += 1 end end return n end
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
        if not is_skipped(i) and (not only_left or not robbed[i]) then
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

end
-- Reopen every place on the list (and its game timeout); robberies start from 0.
local function clear_timeouts()
    ended_at = clock
    pcall(vise.events.emit, "cyclelock.unlock_all", {})
    local job = { sites = {}, places = {}, at = clock }
    for h in pairs(sites) do job.sites[h] = true end
    for _, pl in ipairs(PLACES) do
        if pl[7] ~= 0 then job.sites[pl[7]] = true end
        table.insert(job.places, pl[6])
    end
    reopen = job
    sites, robbed = {}, {}
    refresh_blips = true
    save()
end
-- Everything robbed and every activity done: it all reopens and starts again.
local function end_cycle(why)

    ended_at = clock
    pcall(vise.events.emit, "cyclelock.unlock_all", {})
    local job = { sites = sites, places = {}, at = clock }
    for i in pairs(robbed) do table.insert(job.places, PLACES[i][6]) end
    reopen = job
    sites, robbed, done, ride_time = {}, {}, {}, {}
    refresh_blips = true
    save()
    tip("You made The Cut")
end
-- Start over: everything reopens, robberies and activities start from 0.
local function reset_cycle()
    clear_timeouts()
    done, ride_time, skipped = {}, {}, {}
    save()
end
local function check_end()
    if places_robbed() >= places_total() and clock - ended_at > 30 then
        end_cycle("all robbed")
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
-- Dirty money: the loot in your stash bags, taken out of them (see "Méndez eats the loot") and kept here. An activity
-- launders all of it into your bank, once per activity per round. Cash and bank stay yours. Méndez is paid from dirty
-- money first, and a bust takes it too.
local LAUNDER = 10000 -- (the developer page's "Launder $10,000")
local seen_cash, seen_bank = nil, nil -- the balances as the mod last left them
local recent_gains
local function money_sync() seen_cash, seen_bank = balance(CASH), balance(BANK) end
local function wealth() return balance(CASH) + balance(BANK) + dirty end
local function boss_owed() return math.max(BOSS_MIN, math.floor(wealth() * BOSS_CUT)) end
-- what it costs to make his cops stand down (separate from the round's payment)
local function bribe_owed() return math.max(BOSS_MIN, math.floor(wealth() * BRIBE_CUT)) end
local function take_up_to(amount)
    local got = math.min(amount, dirty)
    dirty -= got
    for _, set in ipairs({ CASH, BANK }) do
        if got >= amount then break end
        local before = balance(set)
        local want = math.min(amount - got, before)
        if want > 0 then
            N("VISE::_ADD_CASH", "u32,i64->i64", set, -want)
            got += math.max(0, before - balance(set))
        end
    end
    money_sync()
    return got
end
-- Where you got loot (cash coming in, or pieces in your bags): a place only counts as robbed with loot near it.
recent_gains = {} -- { x, y, t }
local dirty_note, dirty_note_at = 0, 0
local function money_tick()
    if seen_cash == nil then
        money_sync()

        return
    end
    local c, b = balance(CASH), balance(BANK)
    local dc, db = c - seen_cash, b - seen_bank
    local gain = dc + db
    if gain > 0 then
        -- cash and bank stay yours (only stash bags become dirty money); income still tells a robbery from a fight
        local gx, gy = player_pos()
        if gx then table.insert(recent_gains, { x = gx, y = gy, t = clock }) end
    end
    money_sync()
    while #recent_gains > 0 and clock - recent_gains[1].t > 600 do table.remove(recent_gains, 1) end
    if dirty_note > 0 and clock - dirty_note_at > 1.5 then
        tip("+" .. money(dirty_note) .. " Dirty Money")
        dirty_note = 0
        save()
    end
end
local laundered_round = {} -- activity id -> true once it laundered this round (each activity cleans once a round)
local function launder(how, all)
    local amount = if all then dirty else math.min(LAUNDER, dirty)
    if amount <= 0 then return end
    dirty -= amount
    N("VISE::_ADD_CASH", "u32,i64->i64", BANK, amount)
    money_sync() -- the mod's own deposit: not income
    tip("Laundered " .. money(amount))
    state_wanted = true
    save()
end
-- Heat: when you can't pay (or missed his job), Méndez's cops hunt you until you pay him off (75%), are busted, or
-- die. A police report creates the incident (the law dispatch below, its argument set found once), then 5 stars.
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
-- Heat: the game's own 5-star police, who are told they've spotted you every second (so they never lose you), and
-- who aim better each level (level = 1 + one per 2 minutes + one per extra failure while hunted, no cap).
-- Against the player the game scales a cop's aim by an "accuracy against local player" modifier (enemies sit around
-- 0.05); each level multiplies that and the cop's own accuracy, from what the cop had.
local function aim_for(lv, base_acc, base_mod)
    local k = 1 + 0.5 * (lv - 1)
    return math.min(100, math.floor(base_acc * k + 0.5)), math.min(1.0, base_mod * k)
end
local cop_set = nil
local function cops_after(p) -- the law peds the game has sent after you (an item set, refilled)
    if cop_set == nil then
        local h = N("ITEMSETS::CREATE_ITEMSET", "b->u64", true)
        if h == nil or h == 0 or h == "0" then return {} end
        cop_set = h
    end
    N("ITEMSETS::_CLEAR_ITEMSET", "u64->", cop_set)
    N("LAW::_GET_DISPATCHED_LAW_PEDS_FOR_PED", "h,u64->", p, cop_set)
    local out = {}
    local n = math.min(tonumber(N("ITEMSETS::GET_ITEMSET_SIZE", "u64->i32", cop_set)) or 0, 110)
    for k = 0, n - 1 do
        local item = N("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,u64->u64", k, cop_set)
        if item ~= nil and item ~= 0 and item ~= "0" then
            local e = N("MISC::_GET_ENTITY_FROM_ITEM", "u64->h", item)
            local okv, valid = pcall(vise.native.handle_valid, e)
            if e ~= nil and (not okv or valid) then table.insert(out, e) end
        end
    end
    return out
end
local heat = { on = false, t = 0, level = 1, bonus = 0, wave = 0, spot = 0, stars_try = 0, chased = false }
local HEAT_MAX = 4 -- their aim is at its best by level 4
local function heat_level() return math.min(HEAT_MAX, 1 + heat.bonus + math.floor(heat.t / 120)) end
local function heat_start(why)
    if heat.on then
        heat.bonus += 1 -- already hunted: it just gets worse
        local lv = heat_level()
        if lv ~= heat.level then heat.level = lv tip(string.format("Heat Raised %d/%d", lv, HEAT_MAX)) end
        return
    end
    heat.on, heat.t, heat.bonus, heat.wave, heat.spot, heat.stars_try, heat.base = true, 0, 0, 5, 0, 0, {}
    heat.level = 1
    N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", -1)
    report_player()
    tip(why)

end
local stars_clear_later -- set below: keeps clearing until the stars are really gone
local function heat_stop(how)
    heat.on, heat.chased = false, false
    local p = player()
    if p then
        N("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", p)
        N("PLAYER::RESET_WANTED_LEVEL_DIFFICULTY", "h->", p)
        if stars_clear_later then stars_clear_later(p, true) end
    end

end
local function heat_tick(dt)
    if not heat.on then return end
    local p = player()
    local x, y, z = player_pos()
    if not p or not x then return end
    local before = heat.t
    heat.t += dt
    local lv = heat_level()
    -- every 2 minutes: the heat goes up (to 4) and he reminds you how to end it
    if math.floor(heat.t / 120) > math.floor(before / 120) then
        if lv ~= heat.level then
            heat.level = lv
            tip(string.format("Heat Raised %d/%d. Pay Méndez to call off the cops!", lv, HEAT_MAX))
        else
            tip("Pay Méndez to call off the cops!")
        end
    elseif lv ~= heat.level then
        heat.level = lv
    end
    -- 5 stars
    local w = N("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", p) or 0
    heat.chased = w > 0
    heat.stars_try -= dt
    if w < 5 and heat.stars_try <= 0 then
        heat.stars_try = 1
        N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", -1)
        if w == 0 then report_player() end
        N("PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32->", p, 5)
    end
    N("LAW::_SET_CAN_LAW_ARREST_PED", "h,b->", p, true)
    -- spotted every second
    heat.spot -= dt
    if heat.spot <= 0 then
        heat.spot = 1
        N("PLAYER::REPORT_POLICE_SPOTTED_PLAYER", "h,i32->", p, 0)
    end
    -- better aim each level
    heat.buff = (heat.buff or 0) - dt
    if heat.buff <= 0 then
        heat.buff = 2
        local cops = cops_after(p)
        heat.cops = #cops
        heat.base = heat.base or {}
        for _, c in ipairs(cops) do
            local key = tostring(c)
            local b = heat.base[key]
            if b == nil then
                b = { acc = tonumber(N("PED::GET_PED_ACCURACY", "h->i32", c)) or 50,
                    mod = tonumber(N("PED::_GET_ACCURACY_AGAINST_LOCAL_PLAYER_MODIFIER", "h->f32", c)) or 0.05 }
                if b.acc < 0 then b.acc = 50 end
                if b.mod <= 0 then b.mod = 0.05 end
                heat.base[key] = b
            end
            local acc, mod = aim_for(lv, b.acc, b.mod)
            N("PED::SET_PED_ACCURACY", "h,i32->", c, acc)
            N("PED::_SET_ACCURACY_AGAINST_LOCAL_PLAYER_MODIFIER", "h,f32->", c, mod)
        end
    end
end

-- One 20-minute round: by its end Méndez wants his cut (50% of everything, at least $10,000) and his job done (rob a
-- place that isn't on timeout; done when it goes on timeout). Missing either calls his cops. Busted or killed (outside
-- missions): he takes everything and the cycle resets.
local paid_round = false           -- already paid this round
local job = nil                    -- { i = place, done = finished }
local job_due = true               -- no job yet (a save just loaded): name one
local function job_text()
    if job == nil then return nil end
    return "Rob " .. PLACES[job.i][2]
end
local JM = { on = false } -- the job run as a mission (objective line, pink blip and route); see jm_tick
local last_veh, trunk_seen = nil, nil -- the last car you were in (its trunk is read if it isn't yours)
local function job_new()
    job = nil
    local x, y = player_pos()
    if not x then job_due = true return end
    job_due = false
    local near = nearest_places(x, y, 10, true)
    if #near == 0 then job_due = true return end -- (nothing to rob near: try again in a moment)
    local pick = near[math.random(1, #near)]
    job = { i = pick.i, done = false }

end
-- Tapping the app's Job row starts the job as a mission the game's way: its objective line, a pink objective
-- blip with the distance, and a pink route (GPS slot 1, the story missions' slot; your own waypoint stays).
-- Tapping again ends it; so does finishing the job or a story mission starting.
local STYLE_OBJECTIVE, COLOR_OBJECTIVE, KEEP_DISTANCE, JM_SLOT = 0x1857A152, 0x0490DEB3, 0x11FE3AE6, 1
local function jm_objective(text)
    local b = buffer.create(#text + 1)
    buffer.writestring(b, 0, text)
    local id = N("VISE::_SHOW_OBJECTIVE", "buf,i32->u32", b, 10000)
    JM.obj = id
    if not id or id == 0 then tip(text) end
end
local function jm_end()
    if JM.blip then
        N("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", JM_SLOT)
        local b = buffer.create(4)
        buffer.writei32(b, 0, JM.blip)
        N("MAP::REMOVE_BLIP", "buf->", b)
    end
    if JM.obj and JM.obj ~= 0 then N("VISE::_CLEAR_OBJECTIVE", "u32->b", JM.obj) end
    JM = { on = false }
end
local function jm_tick(story)
    if not JM.on or clock - ended_at < 20 then return end
    if story or job == nil or job.done then jm_end() return end -- (a story mission needs the slot)
    if JM.blip then return end
    local pl = PLACES[job.i]
    local z = N("PATH::GET_APPROX_HEIGHT_FOR_POINT", "f32,f32->f32", pl[3], pl[4])
    local id = N("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", STYLE_OBJECTIVE, pl[3], pl[4], if type(z) == "number" then z else 0.0)
    if type(id) == "number" and id ~= 0 then
        JM.blip = id
        N("MAP::BLIP_ADD_MODIFIER", "i32,u32->b", id, KEEP_DISTANCE)
        N("VISE::_START_GPS_ROUTE_TO_BLIP", "i32,u32,u32,i32->i32", JM_SLOT, COLOR_OBJECTIVE, 0, id)
    end
    jm_objective("Rob " .. pl[2])
end
local function jm_toggle(story)
    if JM.on then jm_end() tip("Job Mission Ended")
    elseif story then tip("Finish Your Mission First")
    elseif job == nil or job.done then tip("No Job Right Now")
    else JM = { on = true } end
end
local function veh_tick(p) -- remembers the last car you were in
    local v = N("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", p, false)
    if v ~= nil and v ~= 0 and v ~= "0" and tostring(v) ~= tostring(last_veh) then last_veh, trunk_seen = v, nil end
end
local function boss_pay(why)
    local owed = boss_owed()
    local got = take_up_to(owed)
    if got < owed then
        heat_start("Méndez raised his cut due to a late payment and called the cops. Pay now to call off the cops!")
    else
        paid_round = true
        tip("Paid Méndez " .. money(got) .. " (50%)")
    end

    save()
end
-- paying off his cops: its own price, not this round's payment
local new_round_after_bribe -- set below (a paid-off hunt starts a new round and job)
local function bribe_pay()
    local owed = bribe_owed()
    local got = take_up_to(owed)
    heat_stop("paid off")
    tip("Paid Méndez " .. money(got) .. " (75%) to call off his cops")

    new_round_after_bribe()
end
local function new_round()
    boss_left, paid_round = BOSS_EVERY, false
    table.clear(laundered_round)
    job_new()
    save()
end
new_round_after_bribe = new_round
local raid_end_busted -- set below (a raid ends when you're busted or killed)
local function busted(how)
    local lost = take_up_to(wealth())
    if heat.on then heat_stop(how) end
    if raid_end_busted then raid_end_busted(how) end
    reset_cycle()
    tip(if how == "busted" then "Busted. Méndez took everything!" else "Wasted. Méndez took everything!")

    new_round()
end

-- Only missions and the pause map / menu stop his clock.
local busy = {}                         -- activity id -> clock it started (golf, minigolf, pool, race)
local ride_at, ride_id = -100, nil      -- last second on a kayak / jet ski / bicycle
local in_mission, in_gym, rod_in_hand, menu_open = false, false, false, false

--------------------------------------------------------------------------------------------------------- raids
-- A raid: the police come for your safehouse. You have 5:00 to get there. Inside the circle (75 m) the wanted level
-- starts: the game's 5-star police, told where you are every second. Once a cop is near you, hold out for 1:30
-- without leaving the circle (10 s to get back in). Survive and they give up. Too late, out of the circle too long,
-- busted or killed: they take everything (cash, bank and dirty money). Raids come after 60 min of play, 10 min
-- sooner for every $1,000,000 you have (at least 10 min); the clock stops like Méndez's and while his cops hunt you.
local WorldHelpers = require("world_helpers")
local HOME = { x = -80.0, y = -969.0 } -- the safehouse
local RAID_TRAVEL, RAID_HOLD, RAID_ZONE, RAID_GRACE, RAID_SLOT = 300, 90, 75, 10, 2
local RAID_COP_RANGE, RAID_COP_WAIT = 80, 90 -- a cop this close starts the hold; it starts anyway after 90 s
local COP_GROUP = vise.joaat("COP")
local raid = nil       -- { phase = "travel" | "wait" | "defend", left, outside, spot, stars_try, blip, obj, zone }
local raid_next = nil  -- seconds of play to the next raid
local stars_back = nil -- { t, zero, cap, th }: a clear in progress (see stars_clear)
local function raid_interval() return math.max(600, 3600 - 600 * math.floor(wealth() / 1000000)) end
local function home_z()
    local x, y, z = player_pos()
    if x and (x - HOME.x) ^ 2 + (y - HOME.y) ^ 2 < 15 * 15 then HOME.z = z end
    if HOME.z then return HOME.z end
    local hz = tonumber(N("PATH::GET_APPROX_HEIGHT_FOR_POINT", "f32,f32->f32", HOME.x, HOME.y))
    return if hz and hz > -100 and hz < 2000 then hz else 0.0
end
local function remove_blip(id)
    local b = buffer.create(4)
    buffer.writei32(b, 0, id)
    N("MAP::REMOVE_BLIP", "buf->", b)
end
local function raid_marks_off()
    if not raid then return end
    if raid.blip then N("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", RAID_SLOT) remove_blip(raid.blip) raid.blip = nil end
    if raid.obj and raid.obj ~= 0 then N("VISE::_CLEAR_OBJECTIVE", "u32->b", raid.obj) raid.obj = nil end
    if raid.zone then remove_blip(raid.zone) raid.zone = nil end
end
local function raid_objective(text)
    if raid.obj and raid.obj ~= 0 then N("VISE::_CLEAR_OBJECTIVE", "u32->b", raid.obj) end
    local b = buffer.create(#text + 1)
    buffer.writestring(b, 0, text)
    raid.obj = N("VISE::_SHOW_OBJECTIVE", "buf,i32->u32", b, 10000)
end
local function raid_marks_on()
    local z = home_z()
    local id = N("MAP::BLIP_ADD_FOR_COORDS", "u32,v3->i32", STYLE_OBJECTIVE, HOME.x, HOME.y, z)
    if type(id) == "number" and id ~= 0 then
        raid.blip = id
        N("MAP::BLIP_ADD_MODIFIER", "i32,u32->b", id, KEEP_DISTANCE)
        N("VISE::_START_GPS_ROUTE_TO_BLIP", "i32,u32,u32,i32->i32", RAID_SLOT, COLOR_OBJECTIVE, 0, id)
    end
    local zid = N("MAP::BLIP_ADD_FOR_RADIUS", "u32,v3,f32,b->i32", STYLE_OBJECTIVE, HOME.x, HOME.y, z, RAID_ZONE + 0.0, false)
    if type(zid) == "number" and zid ~= 0 then raid.zone = zid end
    raid_objective("Get to your safehouse")
end
-- cops near you: peds in the "COP" relationship group (the dispatched-police list reads empty)
local function cops_near(range)
    local p = player()
    local x, y = player_pos()
    if not p or not x then return 0 end
    local n = 0
    for _, e in ipairs(WorldHelpers.get_all_peds(300)) do
        if e ~= p then
            local ex, ey = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, false)
            if type(ex) == "number" and (ex - x) ^ 2 + (ey - y) ^ 2 < range * range
                and N("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", e) == COP_GROUP
                and N("ENTITY::IS_ENTITY_DEAD", "h->b", e) ~= true then
                n += 1
            end
        end
    end
    return n
end
-- When a raid ends everyone around you goes (within 200 m): cops, SWAT, guards and anyone else who would keep the
-- fight or the report going. Not you, your partner, or anyone in your car.
local function handle_buf(e)
    local b = buffer.create(16)
    buffer.writestring(b, 0, e, 16)
    return b
end
local function delete_cops(range)
    local p = player()
    local x, y = player_pos()
    if not p or not x then return 0 end
    local keep = { [p] = true }
    local partner = N("PLAYER::_GET_PARTNER_PED", "->h")
    if partner then keep[partner] = true end
    local car = if N("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", p, false) == true then N("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", p, false) else nil
    local n = 0
    for _, e in ipairs(WorldHelpers.get_all_peds(300)) do
        if not keep[e] then
            local ex, ey = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, false)
            local in_my_car = car ~= nil and N("PED::IS_PED_IN_VEHICLE", "h,h,b->b", e, car, false) == true
            if type(ex) == "number" and (ex - x) ^ 2 + (ey - y) ^ 2 < range * range and not in_my_car then
                N("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", e, true, true)
                N("PED::DELETE_PED", "buf->", handle_buf(e))
                n += 1
            end
        end
    end
    return n
end
-- 5 stars the way his heat does it (a police report when not wanted, 5 stars until they stick), spotted every second
local function raid_wanted(p, dt)
    raid.stars_try -= dt
    local w = N("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", p) or 0
    if w < 5 and raid.stars_try <= 0 then
        raid.stars_try = 1
        N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", -1)
        if w == 0 then report_player() end
        N("PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32->", p, 5)
    end
    N("LAW::_SET_CAN_LAW_ARREST_PED", "h,b->", p, true)
    raid.spot -= dt
    if raid.spot <= 0 then
        raid.spot = 1
        N("PLAYER::REPORT_POLICE_SPOTTED_PLAYER", "h,i32->", p, 0)
    end
end
-- Clearing the stars: one CLEAR_PLAYER_WANTED_LEVEL only makes the police lose sight of you, and they want you
-- again at once. So keep clearing every tick, with both star limits shut to 0, until the stars read 0 for 3 s in a
-- row (at least 5 s, at most 120 s), deleting the cops around you every 2 s (that is what makes it stick); then
-- open the limits again.
local function stars_clear(p, sweep)
    if stars_back then stars_back.t = 0 stars_back.zero = 0 stars_back.sweep = stars_back.sweep or sweep return end
    local th = N("PLAYER::GET_WANTED_LEVEL_THRESHOLD", "i32->i32", 6)
    local cap = N("PLAYER::GET_MAX_WANTED_LEVEL", "->i32")
    stars_back = { t = 0, zero = 0, cap = math.clamp(tonumber(cap) or 5, 1, 5), th = th, sweep = sweep, sweep_t = 0 }

end
stars_clear_later = stars_clear
local function stars_back_tick(dt)
    if not stars_back then return end
    local p = player()
    if not p then return end
    N("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", 0)
    N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", 0)
    N("PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32->", p, 0)
    N("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", p)
    N("PLAYER::RESET_WANTED_LEVEL_DIFFICULTY", "h->", p)
    stars_back.t += dt
    if stars_back.sweep then
        stars_back.sweep_t -= dt
        if stars_back.sweep_t <= 0 then
            stars_back.sweep_t = 2
            delete_cops(200)
        end
    end
    local w = N("PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", p) or 0
    stars_back.zero = if w == 0 then stars_back.zero + dt else 0
    if (stars_back.t >= 5 and stars_back.zero >= 3) or stars_back.t >= 120 then
        local th = tonumber(stars_back.th)
        if th and th > 0 and th < 20000 then N("PLAYER::_SET_MAX_WANTED_SCORE", "i32->", th - 1) end
        N("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", stars_back.cap)

        tip(if w == 0 then "Stars Cleared" else "Stars Remain", 3)
        stars_back = nil
    end
end
local function raid_end(won, why, taken)
    raid_marks_off()
    local was = raid
    raid = nil
    raid_next = raid_interval()
    local p = player()
    if was and was.phase ~= "travel" and p then stars_clear(p, true) end
    if won then
        tip("Raid Over", 4)
    elseif not taken then
        local lost = take_up_to(wealth())
        tip("Raid Lost: -" .. money(lost), 6)

    end

    save()
end
local function raid_start()
    if raid then return end
    raid = { phase = "travel", left = RAID_TRAVEL, outside = 0, spot = 0, stars_try = 0 }
    raid_marks_on()
    tip("Raid! Get To Your Safehouse: 5:00", 8)

end
local function raid_tick(dt)
    if not raid then return end
    local p = player()
    local x, y = player_pos()
    if not p or not x then return end
    local inside = (x - HOME.x) ^ 2 + (y - HOME.y) ^ 2 < RAID_ZONE * RAID_ZONE
    if raid.phase == "travel" then
        raid.left -= dt
        if inside then
            raid.phase, raid.left, raid.cop_t = "wait", RAID_COP_WAIT, 0
            raid_objective("Hold the safehouse")
            tip("Cops Coming. Stay In The Circle", 5)
        elseif raid.left <= 0 then
            raid_end(false, "too late")
            return
        end
        return
    end
    raid_wanted(p, dt)
    -- out of the circle: 10 s to get back
    if inside then raid.outside = 0 else
        if raid.outside == 0 then tip("Back In The Circle!", 3) end
        raid.outside += dt
        if raid.outside > RAID_GRACE then raid_end(false, "left the circle") return end
    end
    raid.left -= dt
    if raid.phase == "wait" then
        raid.cop_t -= dt
        if raid.cop_t <= 0 then
            raid.cop_t = 1
            if cops_near(RAID_COP_RANGE) > 0 then raid.left = 0 end
        end
        if raid.left <= 0 then
            raid.phase, raid.left = "defend", RAID_HOLD
            tip("Hold Out: 1:30", 4)
        end
    elseif raid.left <= 0 then
        raid_end(true, "held out")
    end
end
raid_end_busted = function(how) if raid then raid_end(false, how, true) end end
local function raid_text()
    if not raid then return if stars_back then "CLEARING STARS" else nil end
    if raid.outside > 0 then return "GET BACK IN " .. clock_text(RAID_GRACE - raid.outside + 0.99) end
    if raid.phase == "travel" then return "RAID  GET HOME " .. clock_text(raid.left) end
    if raid.phase == "wait" then return "RAID  COPS COMING" end
    return "RAID  HOLD OUT " .. clock_text(raid.left)
end

------------------------------------------------------------------------------------------------- counting things
local function complete(a, how)
    if paused or a == nil then return end
    if not laundered_round[a.id] and dirty > 0 then -- an activity not yet done this round cleans all your dirty money
        laundered_round[a.id] = true
        launder(a.id, true)
    end
    if done[a.id] then return end
    done[a.id] = true

    if activities_done() >= #ACTIVITIES then -- all done: the list starts over
        table.clear(done)
        tip("All Activities Done. Activities Reset")
    else
        tip(string.format("Activity Done %d/%d", activities_done(), #ACTIVITIES))
    end
    save()
    check_end()
end
local function mark_robbed(i, why)
    if robbed[i] or DEALER[i] then return end
    robbed[i] = true
    refresh_blips = true
    local pl = PLACES[i]
    tip(string.format("%s Robbed %d/%d", pl[2], places_robbed(), places_total()))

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
-- Robbed places are shut again if the game reopens them mid-cycle.
local CLOSED_BIT = 0x2000
local function keep_shut(loc)
    N("MISC::_SET_STATE_FLAG_OF_CONTENT_LOCATION", "u32,i32->", loc, 13)
    N("MISC::_REQUEST_UPDATE_CONTENT_LOCATION", "u32->", loc)
end
local closed_was = {}
local closed_at = {} -- place -> when it last closed
-- A robbery needs loot: the game's own robbery signal at a place (items taken, alarm, open -> closed) counts only
-- when you also got loot within 150 m within 3 minutes: cash (any income) or items put in your carry bag. Drive-bys,
-- fights and NPC robberies bring you nothing, so they don't count.
local bag_loot = false
local LOOT_SLOT = 0xC53CD33B -- the player's carry-bag slot: each item grabbed is a collection applied to it
local pend = {} -- place -> { why, at }: the game says robbed, waiting for your loot
local function loot_near(i)
    local pl = PLACES[i]
    for _, g in ipairs(recent_gains) do
        if clock - g.t < 180 and (pl[3] - g.x) ^ 2 + (pl[4] - g.y) ^ 2 < 150 * 150 then return true end
    end
    return false
end
local function claim(i, why)
    if robbed[i] then return end
    if loot_near(i) then mark_robbed(i, why) pend[i] = nil
    elseif not pend[i] then
        pend[i] = { why = why, at = clock }

    end
end
local bag_tick, trunks_tick, bags_reset
local bag_value, bag_units, bag_t
do
local eating = {} -- loot being eaten: guid hex -> { g, item, q, at, carried }
-- What your carried stash bags are worth: the bag records under your carry holder, each loot stack times the dollars
-- the game shows for one piece (table measured by NaveeleaL for Merge Da Bags / Hitch Your Stash, MIT). Unknown loot
-- (gems, gold, cash stacks) counts its pieces only.
local SLOT_HOLDER, SLOT_LOOT = 0x5E21B84F, 0xE2F17C38
local WORTH = {
    [0x8F07F1C7] = 50, [0x961EDE90] = 90, [0xF0C21B48] = 210, [0xC7E59BAC] = 1050,
    [0x0E75D177] = 900, [0x20B875FC] = 3600, [0x38AA25DF] = 1800, [0x4D394EFD] = 360, [0xFAEF2A6A] = 180,
    [0x8F9D8CFA] = 790, [0xBEFB879F] = 450, [0xE60D02F5] = 1200, [0xC4068DE5] = 600,
    [0x446B2FFD] = 830, [0xED5FEE9F] = 980, [0x2344AD8C] = 150,
    [0xD298FD10] = 900, [0xF7E34C21] = 60, [0x849EFA14] = 450, [0x1447376B] = 560, [0xB86E6A13] = 680,
}
local function inv_child(inv, g, i)
    local out = buffer.create(256)
    if N("INVENTORY::_INVENTORY_GET_INVENTORY_ITEM_CHILD", "i32,buf,i32,buf->b", inv, g, i, out) == true
        and (buffer.readu32(out, 0) ~= 0 or buffer.readu32(out, 8) ~= 0) then return out end
    return nil
end
local function guid_of(b) local g = buffer.create(32) buffer.copy(g, 0, b, 0, 16) return g end
-- dollars and pieces in the bags under a holder (your carry holder, or a car's trunk)
local function bags_under(inv, holder)
    local rec = buffer.create(256)
    if N("INVENTORY::INVENTORY_GET_INVENTORY_ITEM", "i32,buf,buf,b->b", inv, holder, rec, false) ~= true then return nil end
    local worth, units, bags = 0, 0, 0
    for i = 0, math.min(buffer.readu32(rec, 0x38), 40) - 1 do
        local bag = inv_child(inv, holder, i)
        if bag then
            local bg = guid_of(bag)
            local any = false
            for k = 0, math.min(buffer.readu32(bag, 0x38), 64) - 1 do
                local loot = inv_child(inv, bg, k)
                if loot and buffer.readu32(loot, 0x24) == SLOT_LOOT then
                    local q = buffer.readu32(loot, 0x30)
                    any = true
                    units += q
                    worth += (WORTH[buffer.readu32(loot, 0x10)] or 0) * q
                end
            end
            if any or buffer.readu32(bag, 0x38) == 0 then bags += 1 end
        end
    end
    return worth, units, bags
end
local SLOT_TRUNK = 0x23C538BE
local function trunk_worth(veh)
    local inv = N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_VEHICLE", "h->i32", veh)
    if type(inv) ~= "number" or inv == -1 or inv == 0 then return nil end
    for at = 0, 3 do
        local top = buffer.create(32)
        if N("INVENTORY::_INVENTORY_FIND_GUID_AT_SLOT", "i32,i32,buf->b", inv, at, top) == true then
            local stack = { { top, 0 } } -- search down to the trunk record (a few levels)
            local reads = 0
            while #stack > 0 and reads < 300 do
                local e = table.remove(stack)
                local rec = buffer.create(256)
                reads += 1
                if N("INVENTORY::INVENTORY_GET_INVENTORY_ITEM", "i32,buf,buf,b->b", inv, e[1], rec, false) == true then
                    if buffer.readu32(rec, 0x24) == SLOT_TRUNK then return bags_under(inv, e[1]) end
                    if e[2] < 4 then
                        for i = 0, math.min(buffer.readu32(rec, 0x38), 40) - 1 do
                            local kid = inv_child(inv, e[1], i)
                            if kid then table.insert(stack, { guid_of(kid), e[2] + 1 }) end
                        end
                    end
                end
            end
        end
    end
    return nil
end
-- The other protagonist, when they are with you: the bags they carry count as yours (and get eaten too).
local function partner_inv()
    local me = player()
    local pp = N("PLAYER::_GET_PARTNER_PED", "->h")
    if not me or pp == nil or pp == 0 or pp == "0" or tostring(pp) == tostring(me) then return nil end
    local okv, valid = pcall(vise.native.handle_valid, pp)
    if okv and not valid then return nil end
    local ax, ay, az = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", pp, false)
    local bx, by, bz = player_pos()
    if type(ax) ~= "number" or not bx or (ax - bx) ^ 2 + (ay - by) ^ 2 > 60 * 60 then return nil end
    local inv = N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", pp)
    local mine = N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", me)
    if type(inv) ~= "number" or inv == -1 or inv == 0 or inv == mine then return nil end
    return inv
end
local function carried_worth(inv)
    for at = 0, 3 do
        local top = buffer.create(32)
        if N("INVENTORY::_INVENTORY_FIND_GUID_AT_SLOT", "i32,i32,buf->b", inv, at, top) == true then
            local n = N("INVENTORY::INVENTORY_GET_CHILDREN_IN_SLOT_COUNT", "i32,buf,u32->i32", inv, top, SLOT_HOLDER)
            local out = buffer.create(256)
            if type(n) == "number" and n > 0 and N("INVENTORY::_INVENTORY_GET_CHILDREN_IN_SLOT_ITEM", "i32,buf,u32,i32,buf->b", inv, top, SLOT_HOLDER, 0, out) == true then
                return bags_under(inv, guid_of(out))
            end
        end
    end
    return 0, 0, 0
end
local function bag_worth()
    local p = player()
    local inv = p and N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", p)
    if type(inv) ~= "number" or inv == -1 or inv == 0 then return nil end
    local w, u, b = carried_worth(inv)
    local pinv = partner_inv()
    if pinv and w then
        local w2, u2, b2 = carried_worth(pinv)
        if w2 then w, u, b = w + w2, u + u2, b + b2 end
    end
    return w, u, b
end
bag_value, bag_units, bag_t = nil, nil, 0
-- Your cars' trunks live in your own inventory (under each owned car, garages too): every trunk record there is read.
local ITEM_WARDROBE = 0x350BCC77 -- thousands of clothes, never searched
-- Finding the trunks walks ~400 records: done a little per tick (a coroutine, 60 reads a tick), again every 2 minutes.
-- Reading the trunks found is cheap and done every scan.
local trunks_ready = false
local trunks = {} -- guids of the trunk records in your inventory
local trunk_find, trunk_found_at = nil, -1e9
local function find_start(inv)
    local f = { inv = inv, found = {}, stack = {}, seen = {}, reads = 0 }
    for at = 0, 12 do
        local g = buffer.create(32)
        if N("INVENTORY::_INVENTORY_FIND_GUID_AT_SLOT", "i32,i32,buf->b", inv, at, g) == true then table.insert(f.stack, { g, 0 }) end
    end
    return f
end
-- up to 60 reads; true when the search is over
local function find_step(f)
    local inv, budget = f.inv, 60
    while #f.stack > 0 and budget > 0 and f.reads < 4000 do
        local e = table.remove(f.stack)
        local rec = buffer.create(256)
        budget -= 1 f.reads += 1
        if N("INVENTORY::INVENTORY_GET_INVENTORY_ITEM", "i32,buf,buf,b->b", inv, e[1], rec, false) == true then
            local key = buffer.readstring(rec, 0, 16)
            if not f.seen[key] then
                f.seen[key] = true
                if buffer.readu32(rec, 0x24) == SLOT_TRUNK then table.insert(f.found, e[1])
                elseif e[2] < 8 and buffer.readu32(rec, 0x10) ~= ITEM_WARDROBE then
                    for i = 0, math.min(buffer.readu32(rec, 0x38), 400) - 1 do
                        local kid = inv_child(inv, e[1], i)
                        budget -= 1 f.reads += 1
                        if kid and (buffer.readu32(kid, 0x38) > 0 or buffer.readu32(kid, 0x24) == SLOT_TRUNK) then
                            table.insert(f.stack, { guid_of(kid), e[2] + 1 })
                        end
                    end
                end
            end
        end
    end
    return #f.stack == 0 or f.reads >= 4000
end
function bags_reset() -- a save loading / loading screen: forget every record (they belong to the old inventory)
    table.clear(eating)
    trunks, trunks_ready, trunk_find, trunk_found_at = {}, false, nil, clock - 100
    bag_value, bag_units = nil, nil
end
function trunks_tick() -- every look (0.5 s)
    if trunk_find then
        if find_step(trunk_find) then
            local res = trunk_find.found
            trunk_find = nil
            if #res ~= #trunks then  bag_value = nil end
            trunks, trunks_ready = res, true
        end
    elseif clock - trunk_found_at > 120 then
        local p = player()
        local inv = p and N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", p)
        if type(inv) == "number" and inv ~= -1 and inv ~= 0 then
            trunk_found_at = clock
            trunk_find = find_start(inv)
        end
    end
end
local function stored_worth(inv)
    local worth, units, bags, cars = 0, 0, 0, 0
    for _, g in ipairs(trunks) do
        local w, u, b = bags_under(inv, g)
        if w and b > 0 then worth += w units += u bags += b cars += 1 end
    end
    return worth, units, bags, cars
end
local stash_seen = nil
-- Méndez eats the loot: every piece in your bags (carried and in every trunk) is taken out the fence's way
-- (loottake.asi) and becomes dirty money at its worth, so loot can't be sold. Unknown loot (no price) is left alone.
local function ghex(b) local t = {} for i = 0, 15 do t[#t + 1] = string.format("%02X", buffer.readu8(b, i)) end return table.concat(t) end
local function holder_of(inv)
    for at = 0, 3 do
        local top = buffer.create(32)
        if N("INVENTORY::_INVENTORY_FIND_GUID_AT_SLOT", "i32,i32,buf->b", inv, at, top) == true then
            local n = N("INVENTORY::INVENTORY_GET_CHILDREN_IN_SLOT_COUNT", "i32,buf,u32->i32", inv, top, SLOT_HOLDER)
            local out = buffer.create(256)
            if type(n) == "number" and n > 0 and N("INVENTORY::_INVENTORY_GET_CHILDREN_IN_SLOT_ITEM", "i32,buf,u32,i32,buf->b", inv, top, SLOT_HOLDER, 0, out) == true then
                return guid_of(out)
            end
        end
    end
    return nil
end
local function eat_under(inv, holder, carried)
    local rec = buffer.create(256)
    if N("INVENTORY::INVENTORY_GET_INVENTORY_ITEM", "i32,buf,buf,b->b", inv, holder, rec, false) ~= true then return end
    for i = 0, math.min(buffer.readu32(rec, 0x38), 40) - 1 do
        local bag = inv_child(inv, holder, i)
        if bag then
            local bg = guid_of(bag)
            for k = 0, math.min(buffer.readu32(bag, 0x38), 64) - 1 do
                local loot = inv_child(inv, bg, k)
                local item = loot and buffer.readu32(loot, 0x10)
                if loot and buffer.readu32(loot, 0x24) == SLOT_LOOT and WORTH[item] then
                    local g = guid_of(loot)
                    local key = ghex(g)
                    local q = buffer.readu32(loot, 0x30)
                    if q > 0 and (eating[key] == nil or clock - eating[key].at > 8) then
                        eating[key] = { g = g, item = item, q = q, at = clock, carried = carried, inv = inv }
                        pcall(vise.events.emit, "loottake.remove", { inv = inv, item = item, g = key, n = q, kind = 0x2580F5BB })
                    end
                end
            end
        end
    end
end
local function eat(inv, start_new)
    -- what the last requests took
    for key, e in pairs(eating) do
        if clock - e.at > 1.5 then
            local rec = buffer.create(256)
            local now = 0
            if N("INVENTORY::INVENTORY_GET_INVENTORY_ITEM", "i32,buf,buf,b->b", e.inv or inv, e.g, rec, false) == true and buffer.readu32(rec, 0x10) == e.item then
                now = buffer.readu32(rec, 0x30)
            end
            local gone = math.max(0, e.q - now)
            if gone > 0 then
                local worth = gone * WORTH[e.item]
                dirty += worth
                dirty_note += worth
                dirty_note_at = clock
                state_wanted = true
                if e.carried then
                    local x, y = player_pos()
                    if x then table.insert(recent_gains, { x = x, y = y, t = clock, bag = true }) end
                end

                save()
            end
            if gone > 0 or clock - e.at > 8 then eating[key] = nil end
        end
    end
    if not start_new then return end
    local h = holder_of(inv)
    if h then eat_under(inv, h, true) end
    local pinv = partner_inv()
    local ph = pinv and holder_of(pinv)
    if ph then eat_under(pinv, ph, true) end
    for _, g in ipairs(trunks) do eat_under(inv, g, false) end
end
local EAT_AFTER = 30 -- loot is eaten 30 s after anything was last added (room to fill a bag first)
local loot_added_at = -1e9
function bag_tick()
    if not trunks_ready then return end
    local w, u, b = bag_worth()
    if w == nil then return end
    local p = player()
    local inv = p and N("INVENTORY::_INVENTORY_GET_INVENTORY_ID_FROM_PED", "h->i32", p)
    local sw, su, sb, sc = 0, 0, 0, 0
    if type(inv) == "number" then sw, su, sb, sc = stored_worth(inv) end
    if last_veh and N("ENTITY::DOES_ENTITY_EXIST", "h->b", last_veh) == true then -- a car that isn't yours keeps its trunk itself
        local tw, tu, tb = trunk_worth(last_veh)
        if tw and tb > 0 then sw += tw su += tu sb += tb sc += 1 end
    end
    local total, pieces = w + sw, u + su
    -- loot = what you have in all (carried + trunks) going up; moving bags between you and a trunk changes nothing
    if bag_value ~= nil and (total > bag_value or pieces > bag_units) then
        local x, y = player_pos()
        if x then table.insert(recent_gains, { x = x, y = y, t = clock, bag = true }) end

    end
    local key = string.format("%d/%d/%d/%d/%d", w, b, sw, sb, sc)
    if key ~= stash_seen then
        stash_seen = key

    end
    if bag_value == nil or total > bag_value or pieces > bag_units then loot_added_at = clock end
    bag_value, bag_units = total, pieces
    if type(inv) == "number" then
        pcall(eat, inv, pieces > 0 and clock - loot_added_at >= EAT_AFTER)
    end
end
end
local function foot_tick() -- (now: settles the places waiting for loot)
    if clock - ended_at < 30 or N("DLC::GET_IS_LOADING_SCREEN_ACTIVE", "->b") == true or N("CAMERA::IS_SCREEN_FADED_OUT", "->b") == true
        or N("STREAMING::IS_PLAYER_SWITCH_IN_PROGRESS", "->b") == true then
        bags_reset()
        return
    end
    pcall(trunks_tick)
    bag_t += 0.5
    if bag_t >= 2 then
        bag_t = 0
        pcall(bag_tick)
    end
    if bag_loot then
        bag_loot = false
        local x, y = player_pos()
        if x then table.insert(recent_gains, { x = x, y = y, t = clock, bag = true })  end
    end
    for i, w in pairs(pend) do
        if robbed[i] then pend[i] = nil
        elseif loot_near(i) then pend[i] = nil mark_robbed(i, w.why)
        elseif clock - w.at > 180 then
            pend[i] = nil

        end
    end
end
local function watch_closed()
    if paused or clock - ended_at < 20 then return end
    for i, pl in ipairs(PLACES) do
        if pl[6] ~= 0 then
            local flags = N("MISC::_GET_STATE_FLAGS_OF_CONTENT_LOCATION", "u32->i32", pl[6])
            if type(flags) == "number" then
                -- a place going from open to closed counts once your loot is near it (claim); closed places that were
                -- robbed are kept shut.
                local closed = bit32.band(flags, CLOSED_BIT) ~= 0
                if closed_was[i] ~= nil and closed_was[i] ~= closed and closed then closed_at[i] = clock end -- (a change, not a place already closed)
                closed_was[i] = closed
                if not closed then closed_at[i] = nil end
                if closed and closed_at[i] == clock and not robbed[i] and not is_skipped(i) then
                    claim(i, "closed")
                end
                if not closed and robbed[i] and not is_skipped(i) then keep_shut(pl[6]) end
            end
        end
    end
end

-- The game's reports (worldwatch.asi), one event per call.
local good_sets, last_exercise, last_exercise_at = 0, nil, -100
local workout = nil -- { at, kind }: the game's "workout complete", settled on the tick
pcall(vise.events.on, "worldwatch", function(e)
    if type(e) ~= "table" or type(e.n) ~= "string" then return end
    local n, a = e.n, (if type(e.a) == "table" then e.a else {})
    if n == "STATS::_STAT_PLAYER_ARRESTED" then heat.arrested = true end
    if n == "INVENTORY::_INVENTORY_CREATE_ITEM_COLLECTION_BY_SLOT" and (tonumber(a[2]) or 0) % 4294967296 == LOOT_SLOT then
        bag_loot = true -- placed on the next look (natives run on the tick)
    end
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
    -- the gym
    if n == "STATS::_STAT_GYM_EXERCISE_RESULT" then
        last_exercise, last_exercise_at = u32(a[2]), clock
        if u32(a[4]) == 1 and last_exercise ~= CARDIO_EXERCISE then
            good_sets += 1
            if good_sets >= STRENGTH_SETS then good_sets = 0 complete(ACT_BY_ID.gym, "3 good strength sets") end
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
    complete(ACT_BY_ID.gym, kind .. " workout complete") -- any finished workout counts (3 good strength sets too)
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
local lock_reports
pcall(vise.events.on, "cyclelock", function(e)
    if type(e) ~= "table" or e.e ~= "locked" then return end
    local h = tonumber(tostring(e.h))
    if h then sites[h] = true end
    if e.why == "by hand" then save() return end -- the mod's own lock (after a robbery, or a save loading)
    lock_reports[#lock_reports + 1] = { h = h, why = tostring(e.why) } -- checked on the tick (natives work there)
end)
-- What counts as a robbery: the game's robbery events at a place's OWN robbery site (its items taken, its alarm),
-- matched by site, not by distance. Gang hideouts have no site: one counts when the game marks a hideout looted or
-- its gang disbanded while you're at it.
lock_reports = {}
local place_of_site = nil -- robbery site hash -> place index
local function build_sites()
    place_of_site = {}
    for i, pl in ipairs(PLACES) do
        if pl[1] ~= "gang" then
            if pl[7] ~= 0 and place_of_site[pl[7]] == nil then place_of_site[pl[7]] = i end
            local near = N("SCRIPT::_GET_NEAREST_ROBBERY_SITE", "v3,f32,b,b->u32", pl[3], pl[4], pl[5], 60.0, false, false)
            if type(near) == "number" and near ~= 0 and place_of_site[near] == nil then place_of_site[near] = i end
        end
    end
end
local function lock_tick()
    if #lock_reports == 0 then return end
    if place_of_site == nil then build_sites() end
    local list = lock_reports
    lock_reports = {}
    for _, rep in ipairs(list) do
        local i = rep.h and place_of_site[rep.h]
        if (rep.why == "items taken" or rep.why == "alarm") and i then
            claim(i, string.format("%s at its site 0x%08X", rep.why, rep.h))
        elseif rep.why == "hideout looted" or rep.why == "hideout disbanded" then
            local x, y = player_pos()
            local best, bd = nil, 250
            if x then
                for k, pl in ipairs(PLACES) do
                    local d = math.sqrt((pl[3] - x) ^ 2 + (pl[4] - y) ^ 2)
                    if pl[1] == "gang" and d < bd then best, bd = k, d end
                end
            end
            if best then mark_robbed(best, rep.why) end
        end
    end
    save()
end

------------------------------------------------------------------------------------------------------- the map
-- Places still to rob, with the app icon, under their own "The Cut" filter row on the pause map, split into groups
-- (Banks, Jewelers, Pawn Shops, Gangs) like Minimap Blips does. Styled after the game's convenience-store blip (the
-- radar shows it only close by); the safehouse style if the game won't take that parent.
local STORE_STYLE, SAFEHOUSE_STYLE = 0xE796A576, 0xFA79D23F -- blip_style_store_convenience, blip_style_safehouse
-- Groups by area (a group with more than 14 places won't open, VISE only nests one level): districts from the map
-- data, merged into areas of 14 or fewer.
local AREAS = { "Ocean Beach", "Downtown & Little Cuba", "Rockridge & La Perle", "Bayside & Balsero", "Peacock Bay & Airport",
    "Watson Bay & Hamlet", "Ambrosia & Kalaga", "Port Gellhorn", "Leonida Keys" }
local AREA_OF = {
    ["Peacock"] = "Downtown & Little Cuba",
    ["All That Glitters"] = "Downtown & Little Cuba",
    ["Blanc & Giroux"] = "Bayside & Balsero",
    ["Brilliant Cuts"] = "Ambrosia & Kalaga",
    ["Roval Jewelry"] = "Bayside & Balsero",
    ["Covgari"] = "Bayside & Balsero",
    ["Donovan Banks & Co."] = "Peacock Bay & Airport",
    ["ICEGEM Diamonds & Watches"] = "Downtown & Little Cuba",
    ["Kowalski"] = "Ambrosia & Kalaga",
    ["Skala"] = "Ambrosia & Kalaga",
    ["Legendary Custom Jewelry"] = "Ocean Beach",
    ["Marshal's"] = "Ocean Beach",
    ["Plush"] = "Peacock Bay & Airport",
    ["Richardson Jewelry & Diamonds"] = "Downtown & Little Cuba",
    ["Rococo Rich"] = "Ocean Beach",
    ["The Siren's Chest"] = "Leonida Keys",
    ["Victoria Lee Jeweler"] = "Port Gellhorn",
    ["Avery Pawn"] = "Port Gellhorn",
    ["Buck's Jewelry & Pawn"] = "Port Gellhorn",
    ["Casa de Empeño"] = "Ocean Beach",
    ["Dorado Pawn Shop"] = "Rockridge & La Perle",
    ["Down Town Pawn"] = "Rockridge & La Perle",
    ["Ernesto's Pawn"] = "Peacock Bay & Airport",
    ["Hamlet Pawn"] = "Watson Bay & Hamlet",
    ["Joyeria Empeños"] = "Peacock Bay & Airport",
    ["Pawn City"] = "Peacock Bay & Airport",
    ["Pawn Stash"] = "Rockridge & La Perle",
    ["Timeless Peculiars"] = "Watson Bay & Hamlet",
    ["Vice City Pawn"] = "Ambrosia & Kalaga",
    ["White Sand Jewelry Pawn"] = "Rockridge & La Perle",
    ["Ayoka Jewelers"] = "Ocean Beach",
    ["Crown Jewels"] = "Bayside & Balsero",
    ["The Jewelry Place"] = "Bayside & Balsero",
    ["Fast Cash"] = "Downtown & Little Cuba",
    ["Florence & Co."] = "Ambrosia & Kalaga",
    ["Fleeca - Downtown"] = "Downtown & Little Cuba",
    ["Fleeca - Ocean Beach"] = "Ocean Beach",
    ["Fleeca - Ocean Beach"] = "Ocean Beach",
    ["Fleeca - Peacock Bay"] = "Peacock Bay & Airport",
    ["Fleeca - Tequesta"] = "Peacock Bay & Airport",
    ["Fleeca - VCIA"] = "Peacock Bay & Airport",
    ["Fleeca - Washington Beach"] = "Ocean Beach",
    ["Lombank - Downtown"] = "Downtown & Little Cuba",
    ["ShoreFront - Ocean Beach"] = "Ocean Beach",
    ["Lombank - Ocean Beach"] = "Ocean Beach",
    ["Lombank - Ocean Beach"] = "Ocean Beach",
    ["Lombank - Peacock Bay"] = "Peacock Bay & Airport",
    ["ShoreFront - Ambrosia"] = "Ambrosia & Kalaga",
    ["ShoreFront - Downtown"] = "Downtown & Little Cuba",
    ["ShoreFront - Ocean Beach"] = "Ocean Beach",
    ["ShoreFront - Rockridge"] = "Rockridge & La Perle",
    ["ShoreFront - Watson Bay"] = "Watson Bay & Hamlet",
    ["Fleeca - Key Lento"] = "Leonida Keys",
    ["Lombank - Bayside"] = "Bayside & Balsero",
    ["Lombank - Ocean Beach"] = "Ocean Beach",
    ["Druthers State Bank"] = "Ambrosia & Kalaga",
    ["Gibson Brothers Bank"] = "Port Gellhorn",
    ["Fishing Shacks"] = "Watson Bay & Hamlet",
    ["Sunrise RV Park"] = "Watson Bay & Hamlet",
    ["Manatee Motel"] = "Watson Bay & Hamlet",
    ["Kingpin Bowling"] = "Port Gellhorn",
    ["June Warehouse"] = "Port Gellhorn",
    ["Brooks Boatworks"] = "Port Gellhorn",
    ["Stash House"] = "Port Gellhorn",
    ["M7 Compound"] = "Watson Bay & Hamlet",
    ["Weed Grow"] = "Ambrosia & Kalaga",
    ["Palmer Fishing Warehouse"] = "Watson Bay & Hamlet",
    ["Watson Bay Safehouse"] = "Watson Bay & Hamlet",
    ["Biker Hideout"] = "Ambrosia & Kalaga",
    ["Hog Stars Garage"] = "Ambrosia & Kalaga",
    ["Irons Building Supply"] = "Ambrosia & Kalaga",
    ["Sound4Sound Studio"] = "Bayside & Balsero",
    ["La Perle Trap House"] = "Rockridge & La Perle",
    ["Illegal Sneaker Trade"] = "Rockridge & La Perle",
    ["JanJak's Garage"] = "Rockridge & La Perle",
    ["Parlor Apartments"] = "Rockridge & La Perle",
    ["Southside Trap House"] = "Peacock Bay & Airport",
    ["Kamar Devon Community Center"] = "Peacock Bay & Airport",
    ["Saber Shipping Yard"] = "Downtown & Little Cuba",
    ["Casa Guardia"] = "Downtown & Little Cuba",
    ["Exotic Animals Front"] = "Leonida Keys",
    ["Industrial Weed Grow"] = "Watson Bay & Hamlet",
    ["Slator Towing Inc"] = "Peacock Bay & Airport",
    ["Leonida Carrier Warehouse"] = "Downtown & Little Cuba",
    ["Chatfield Storage & Logistics"] = "Downtown & Little Cuba",
    ["Walker Farm"] = "Bayside & Balsero",
    ["Carter Mining Boathouse"] = "Ambrosia & Kalaga",
    ["Cigar Import"] = "Rockridge & La Perle",
    ["Gas Station Meth Front"] = "Watson Bay & Hamlet",
    ["Mill Station Radar Base"] = "Watson Bay & Hamlet",
    ["Ocean Beach Lab"] = "Ocean Beach",
    ["Vespucci Mansion"] = "Downtown & Little Cuba",
    ["Farm Fix Meth Lab"] = "Ambrosia & Kalaga",
    ["La Cascara Motel"] = "Port Gellhorn",
    ["Illegal Goods Store"] = "Peacock Bay & Airport",
    ["Saber Shipping Facility"] = "Rockridge & La Perle",
}
local group_of, group_list = {}, {}
for k, a in ipairs(AREAS) do table.insert(group_list, { key = "a" .. k, label = a }) end
do
    local key_of = {}
    for k, a in ipairs(AREAS) do key_of[a] = "a" .. k end
    for i, pl in ipairs(PLACES) do group_of[i] = key_of[AREA_OF[pl[2]] or ""] or "a1" end
end
local blips, styles, done_styles = {}, nil, {}
local function draw_blips()
    refresh_blips = false
    for _, id in pairs(blips) do pcall(GameUI.map.remove_blip, id) end
    blips = {}
    if styles == nil then
        styles = {}
        for _, k in ipairs({ "bank", "jewelry", "pawn", "gang", "bank1", "bank2", "jewelry1", "jewelry2", "gang1", "gang2", "gang3" }) do
            pcall(GameUI.map.remove_row, "the_cut_" .. k) pcall(GameUI.map.remove_row, "the_cut_g_" .. k)
        end
        local okr, row = pcall(GameUI.map.row, "the_cut", { label = "The Cut", image = "media/the_cut.png" })
        local oks, spr = pcall(GameUI.map.sprite, "the_cut_pin", { image = "media/the_cut.png", shape = "circle", fit = "cover", rim = 0 })
        -- robbed places stay on the map with the icon in green (the same picture, hue turned to the game's green)
        local okd, dspr = pcall(GameUI.map.sprite, "the_cut_robbed", { image = "media/the_cut_robbed.png", shape = "circle", fit = "cover", rim = 0 })
        for _, g in ipairs(group_list) do
            local cat = if okr and type(row) == "number" then row else nil
            if cat then
                local okg, grp = pcall(GameUI.map.row, "the_cut_g_" .. g.key, { label = g.label, parent = row })
                if okg and type(grp) == "number" then cat = grp end
            end
            local o = { scale = 0.8, parent = STORE_STYLE, category = cat }
            if oks and type(spr) == "number" then o.sprite = spr end
            local ok, st = pcall(GameUI.map.style, "the_cut_rob_" .. g.key, o)
            if not (ok and type(st) == "number") then
                o.parent = SAFEHOUSE_STYLE
                ok, st = pcall(GameUI.map.style, "the_cut_rob_" .. g.key .. "_safe", o)
            end
            styles[g.key] = if ok and type(st) == "number" then st else false
            if okd and type(dspr) == "number" then
                local d = { scale = 0.8, parent = o.parent, category = cat, sprite = dspr }
                local okx, dst = pcall(GameUI.map.style, "the_cut_robbed_" .. g.key, d)
                done_styles[g.key] = if okx and type(dst) == "number" then dst else false
            end
        end
    end
    local n = 0
    for i, pl in ipairs(PLACES) do
        if not is_skipped(i) and (not robbed[i] or done_styles[group_of[i]]) then
            local opts = { text = if robbed[i] then pl[2] .. " (robbed)" else pl[2] }
            local st = if robbed[i] then done_styles[group_of[i]] else styles[group_of[i]]
            if st then opts.style = st end
            local ok, id = pcall(GameUI.map.blip, { x = pl[3], y = pl[4], z = pl[5] }, opts)
            if ok and type(id) == "number" then blips[i] = id n += 1 end
        end
    end

end

------------------------------------------------------------------------------------------------- Méndez's clock
local hud = nil -- { text, warn, heat }
local wants_pay = false
pcall(vise.events.on, "thecut.pay", function() wants_pay = true end)
local look_t = 0
local was_dead, was_arrested = false, false
local function boss_tick(dt)
    if paused then
        hud = { text = "THE CUT PAUSED" }
        return
    end
    look_t += dt
    if look_t > 0.5 then
        look_t = 0
        local okm, on = pcall(vise.story.is_mission_active)
        in_mission = okm and on == true
        local p = player()
        rod_in_hand = p ~= nil and N("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", p) == ROD_WEAPON
        if p then pcall(veh_tick, p) end
        pcall(foot_tick)
        pcall(jm_tick, in_mission)
        local x, y = player_pos()
        in_gym = false
        if x then for _, g in ipairs(GYMS) do if (g[1] - x) ^ 2 + (g[2] - y) ^ 2 < 35 * 35 then in_gym = true break end end end
        -- busted or killed (missions excepted): everything goes, the cycle resets
        if p then
            local dead = (N("ENTITY::GET_ENTITY_HEALTH", "h->i32", p) or 1) <= 0
            local arrested = heat.arrested or N("PLAYER::IS_PLAYER_BEING_ARRESTED", "h,b->b", p, true) == true
            heat.arrested = false
            if not in_mission and clock - ended_at > 20 then -- (not just after a save loads)
                if dead and not was_dead then busted("killed")
                elseif arrested and not was_arrested then busted("busted") end
            end
            was_dead, was_arrested = dead, arrested
        end
    end
    if job_due then job_new() end
    if wants_pay then
        wants_pay = false
        if heat.on then
            if wealth() < bribe_owed() then tip("Insufficient Funds") else bribe_pay() end
        elseif not paid_round then
            if wealth() < boss_owed() then tip("Insufficient Funds") else boss_pay("paid from the app") end
        end
    end
    menu_open = N("MISC::_GET_PAUSE_STATE_FLAGS", "->b") == true
    if not menu_open then
        heat_tick(dt)
        pcall(raid_tick, dt)
    end
    pcall(stars_back_tick, dt)
    local stopped = in_mission or menu_open or heat.on or raid ~= nil -- his hunt (or a raid) replaces the round
    -- the next raid: play time only (not in missions, menus or while his cops hunt you)
    if not stopped and raid_next then
        raid_next -= dt
        if raid_next <= 0 then raid_start() end
    end
    if not stopped then
        local before = boss_left
        boss_left -= dt
        local owe_job = job ~= nil and not job.done
        if job and not job.done and robbed[job.i] then
            job.done = true
            tip("Méndez's Job Done")
            save()
        end
        if boss_left <= 0 then
            -- pay first (a payment ends a hunt), then a missed job starts one
            if not paid_round then boss_pay("time up") end
            if job and not job.done then heat_start("Méndez raised his cut due to a missed job and called the cops. Pay now to call off the cops!") end
            new_round()
        end
    end
    local owe_job = job ~= nil and not job.done
    hud = {
        pay = raid_text() or (if heat.on then "PAY " .. money(bribe_owed()) .. " (75%)" else nil),
        time = clock_text(boss_left) .. (if stopped then " II" else ""),
        what = if not paid_round and owe_job then "PAY & JOB" elseif not paid_round then "PAY" elseif owe_job then "JOB" else "ALL SET",
        level = if heat.on then heat.level else 0,
        owe = (if paid_round then 0 else 1) + (if owe_job then 1 else 0), -- 2 red, 1 orange, 0 green
        heat = heat.on or raid ~= nil,
    }
end
-- Always on screen, top centre: [stopwatch] time + what he still wants   [flame] his heat level (only while hunted).
-- Red: payment and job both owed; orange: one of them; green: both done; dark red: his cops hunt you.
local ICON_TIME, ICON_HEAT
-- The icons are drawn as rows of rectangles (images don't draw on every overlay): 32x32, "row,x,width;..."
ICON_TIME = "2,14,5;3,13,6;4,13,6;5,13,6;6,15,2;6,24,1;7,12,8;7,23,3;8,10,12;8,23,4;9,9,14;9,24,2;10,8,4;10,20,4;11,7,4;11,15,2;11,21,4;12,6,4;12,15,2;12,22,4;13,6,3;13,15,2;13,23,3;14,5,3;14,15,2;14,24,3;15,5,3;15,15,2;15,24,3;16,5,3;16,15,2;16,24,3;17,5,3;17,14,4;17,24,3;18,5,3;18,14,6;18,25,2;19,5,3;19,15,7;19,24,3;20,5,3;20,18,4;20,24,3;21,5,3;21,20,1;21,24,3;22,6,3;22,23,4;23,6,3;23,23,3;24,7,3;24,22,3;25,7,5;25,20,5;26,8,7;26,17,7;27,10,12;28,11,10"
ICON_HEAT = "2,16,1;3,15,2;4,15,3;5,14,4;6,14,5;6,23,1;7,13,6;7,23,2;8,13,7;8,22,3;9,8,2;9,13,8;9,22,3;10,8,2;10,12,14;11,7,3;11,12,14;12,7,3;12,12,14;13,6,5;13,12,15;14,6,21;15,5,11;15,17,10;16,5,10;16,17,11;17,5,10;17,17,11;18,5,9;18,18,10;19,5,9;19,19,9;20,4,9;20,20,8;21,5,7;21,20,8;22,5,7;22,20,7;23,5,7;23,20,7;24,6,6;24,20,6;25,6,7;25,19,7;26,7,6;26,19,6;27,8,7;27,17,7;28,9,14;29,11,10;30,15,2"
local function parse_icon(str)
    local t = {}
    for y, x, w in string.gmatch(str, "(%d+),(%d+),(%d+)") do table.insert(t, { tonumber(y), tonumber(x), tonumber(w) }) end
    return t
end
ICON_TIME, ICON_HEAT = parse_icon(ICON_TIME), parse_icon(ICON_HEAT)
local function draw_icon(icon, x, y, size)
    local k = size / 32
    for _, r in ipairs(icon) do
        vise.ui.draw_rect(x + r[2] * k, y + r[1] * k, r[3] * k, k + 0.5, 1, 1, 1, 1, 0)
    end
end
pcall(vise.ui.on_hud, function()
    local h = hud
    if h == nil then return end
    local SIZE, PAD, GAP, ICON = 32, 20, 10, 32
    local vw = 1920
    local okv, w0 = pcall(vise.ui.viewport_size)
    if okv and type(w0) == "number" and w0 > 0 then vw = w0 end
    local function width(t)
        local ok, w = pcall(vise.ui.measure_text_px, t, SIZE, 2)
        return if ok and type(w) == "number" and w > 0 then w else #t * SIZE * 0.55
    end
    local function text(x, y, t, a)
        local ok, drew = pcall(vise.ui.draw_text_px, x, y, t, SIZE, 1, 1, 1, a, 2, 0)
        if not (ok and drew) then pcall(vise.ui.draw_text, x, y, t, 1, 1, 1, a) end
    end
    if h.text then -- paused
        local tw = width(h.text)
        local x = (vw - tw - PAD * 2) / 2
        vise.ui.draw_rect(x, 6, tw + PAD * 2, SIZE + 16, 0.04, 0.04, 0.05, 0.70, 12.0)
        text(x + PAD, 14, h.text, 1)
        return
    end
    local left = h.pay or (h.time .. "   " .. h.what)
    local clock_icon = h.pay == nil
    local right = if h.level >= HEAT_MAX then "MAX" else tostring(h.level)
    local hot = h.level > 0
    local w = (if clock_icon then ICON + GAP else 0) + width(left) + (if hot then PAD * 2 + ICON + GAP + width(right) else 0)
    local x, y = (vw - w - PAD * 2) / 2, 6
    local r, g, b, a = 0.04, 0.04, 0.05, 0.70
    if h.heat then r, g, b, a = 0.55, 0.02, 0.08, 0.92
    elseif h.owe == 2 then r, g, b, a = 0.80, 0.12, 0.10, 0.90
    elseif h.owe == 1 then r, g, b, a = 0.90, 0.42, 0.08, 0.90
    else r, g, b, a = 0.10, 0.55, 0.25, 0.90 end
    vise.ui.draw_rect(x, y, w + PAD * 2, SIZE + 16, r, g, b, a, 12.0)
    local cx, iy = x + PAD, y + (SIZE + 16 - ICON) / 2
    if clock_icon then
        draw_icon(ICON_TIME, cx, iy, ICON)
        cx += ICON + GAP
    end
    text(cx, y + 8, left, 1)
    if hot then
        cx += width(left) + PAD * 2
        draw_icon(ICON_HEAT, cx, iy, ICON)
        text(cx + ICON + GAP, y + 8, right, 1)
    end
end)

------------------------------------------------------------------------------------------------------- the app
pcall(vise.events.on, "thecut.ask", function() state_wanted = true end)
local KIND_ORDER = { { "bank", "Banks" }, { "shop", "Jewelers & pawn shops" }, { "gang", "Gang hideouts" } }
local function send_state()
    state_wanted = false
    local owed, have = boss_owed(), wealth()
    local st = { robbed = places_robbed(), places = places_total(), done = activities_done(),
        total = #ACTIVITIES, kinds = {}, activities = {}, paused = paused,
        boss_owed = money(if heat.on then bribe_owed() else owed), boss_short = have < (if heat.on then bribe_owed() else owed), boss_cut = if heat.on then (if bribe_owed() > math.floor(have * BRIBE_CUT) then "Min" else "75%") elseif owed > math.floor(have * BOSS_CUT) then "Min" else "50%", boss_left = math.floor(boss_left), boss_paused = (in_mission or menu_open) and not heat.on,
        heat = heat.on, heat_level = heat.level, paid = paid_round, dirty = money(dirty), job_mission = JM.on,
        job = job_text(), job_done = job ~= nil and job.done,
        raid = if raid then raid.phase else nil, raid_next = if raid_next then math.floor(raid_next) else nil }
    for _, k in ipairs(KIND_ORDER) do
        local got, all = 0, 0
        for i, pl in ipairs(PLACES) do
            if pl[1] == k[1] and not is_skipped(i) then all += 1 if robbed[i] then got += 1 end end
        end
        if all > 0 then table.insert(st.kinds, { label = k[2], detail = string.format("%d/%d", got, all) }) end
    end
    for _, a in ipairs(ACTIVITIES) do
        table.insert(st.activities, { id = a.id, label = a.name, done = done[a.id] == true })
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
        if paused and heat.on then heat_stop("paused") end
        tip(if paused then "The Cut Paused" else "The Cut Resumed")
    end,
    timer = function(a) boss_left = tonumber(a) or boss_left end,
    heat = function() heat_start("Méndez called the cops on you. Pay him now to lose them!") end,
    job = function() job_new() end,
    launder = function() launder("test") end,
    launder_all = function() launder("test, all", true) end,
    job_done = function() if job then mark_robbed(job.i, "test") end end,
    heat_up = function() if heat.on then heat_start("") else heat_start("Méndez called the cops on you. Pay him now to lose them!") end end,
    bust = function() busted("busted") end,
    unpay = function() paid_round = false end,
    pay_done = function()
        paid_round = true
        if heat.on then heat_stop("marked paid") end
        tip("Payment Marked Complete")
        save()
    end,
    gps = function() jm_toggle(in_mission) end,
    clear_heat = function() if heat.on then heat_stop("cleared") tip("Heat Removed") end end,
    skip = function()
        local n = nearest_left()
        if n then skipped[n.i] = true refresh_blips = true tip(PLACES[n.i][2] .. " Skipped") end
    end,
    rob = function() local n = nearest_left() if n then mark_robbed(n.i, "test") end end,
    locks = function() pcall(vise.events.emit, "cyclelock.ask", {}) end,
    act_on = function(a) complete(ACT_BY_ID[tostring(a)], "test") end,
    act_off = function(a) done[tostring(a)] = nil end,
    reset = function() -- everything back to a fresh start: places, activities, dirty money, round, job, cops
        if heat.on then heat_stop("reset") end
        if raid then raid_end(true, "reset") end
        raid_next = raid_interval()
        if JM.on then pcall(jm_end) end
        dirty, dirty_note = 0, 0
        table.clear(recent_gains)
        reset_cycle()
        new_round()
        tip("The Cut Reset")
    end,
    timeouts = function() clear_timeouts() tip("Robbery Timeouts Cleared") end,
    raid = function() raid_start() end,
    raid_soon = function() raid_next = 60 tip("Raid In 1:00", 3) end,
    raid_win = function() if raid then raid_end(true, "test") end end,
    raid_lose = function() if raid then raid_end(false, "test") end end,
    raid_home = function()
        local p = player()
        if p then N("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", p, HOME.x, HOME.y, home_z() + 0.5, false, false, false, 0.0) end
    end,
    clear_stars = function() local p = player() if p then stars_clear(p, true) end end,
}
local function dev_tick()
    while #dev_queue > 0 do
        local e = table.remove(dev_queue, 1)
        local f = DEV[tostring(e.c)]
        if f then
            f(e.a)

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
    local core = string.format("v1;c=1;d=%s;r=%s;k=%s;b=%d;p=%d;pd=%d;j=%d;jd=%d;dm=%d;rn=%d", key_list(done), key_list(robbed),
        key_list(skipped), math.floor(boss_left), if paused then 1 else 0, if paid_round then 1 else 0,
        if job then job.i else 0, if job and job.done then 1 else 0, math.floor(dirty), math.floor(raid_next or raid_interval()))
    pcall(vise.gameui.save_set, SAVE_CORE, save_gen, core)
    pcall(vise.gameui.save_set, SAVE_SITES, save_gen, hex_list(sites))
end
local function field(str, key) return string.match(str, ";" .. key .. "=([^;]*)") end
local function apply_save(core, site_list)
    done, robbed, skipped, sites, ride_time = {}, {}, {}, {}, {}
    boss_left, paused, paid_round, job, job_due = BOSS_EVERY, false, false, nil, true
    dirty, seen_cash = 0, nil
    table.clear(closed_was) table.clear(closed_at) table.clear(recent_gains)

    if core then
        for id in string.gmatch(field(core, "d") or "", "[%w_]+") do
            if id == "cardio" or id == "strength" then id = "gym" end -- (merged into Gym)
            done[id] = true
        end
        for n in string.gmatch(field(core, "r") or "", "%d+") do robbed[tonumber(n)] = true end
        for n in string.gmatch(field(core, "k") or "", "%d+") do skipped[tonumber(n)] = true end
        boss_left = math.clamp(tonumber(field(core, "b")) or BOSS_EVERY, 0, BOSS_EVERY) -- (older versions ran longer rounds)
        paused = field(core, "p") == "1"
        paid_round = field(core, "pd") == "1"
        dirty = tonumber(field(core, "dm")) or 0
        local ji, jl = tonumber(field(core, "j")), tonumber(field(core, "jd"))
        if ji and ji > 0 and PLACES[ji] then job = { i = ji, done = jl == 1 or robbed[ji] == true } end
        job_due = job == nil and not field(core, "j")
    end
    for h in string.gmatch(site_list or "", "%x+") do sites[tonumber(h, 16)] = true end
    heat.on, heat.chased, heat.bonus = false, false, 0
    -- a raid in progress belonged to the save you left: forget its blips without touching them
    raid, stars_back = nil, nil
    raid_next = if core then tonumber(field(core, "rn")) else nil
    if raid_next == nil then raid_next = raid_interval() end
    ended_at = clock
    -- the job mission's blip and route went with the save you left: forget them without touching them
    JM = { on = false }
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

    else
        apply_save(nil, nil)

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
    pcall(lock_tick)
    if not paused then
        pcall(money_tick)
    else seen_cash = nil end
    if state_wanted then pcall(send_state) end
    if refresh_blips and clock - ended_at > 3 then -- (a moment after a save loads)
        local okb, errb = pcall(draw_blips)
        if not okb then refresh_blips = false  end
    end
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

