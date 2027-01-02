--!nonstrict
-- The Cut: the phone app of The Cut (scripts\the_cut_core.luau). Main screen: dirty money (opens the activities),
-- Méndez's payment card, his job (tap to start or end it as a mission), the robberies (by type, then by distance;
-- pick one to set the GPS), and a hidden Developer page (press it 10 times). It asks for the state with
-- "thecut.ask" and gets "thecut.state"; "thecut.pay" pays, "thecut.dev" runs a developer command.
-- The handset screen, tile and stock-screen queue are VIPhoneApp's by Grosskeks (CC BY 4.0,
-- github.com/grosskeks/VIPhoneApp): a clone of the Settings screen, covered by a render target on the phone in the
-- character's hand, drawn with script sprites (media/cut_art.png icons, phone_glyphs text).
-- Controls: up/down move, A/Enter select, B/Backspace back.

local Glyphs = require("phone_glyphs")
local ViseHelpers = require("vise_helpers")
local ClonePool = require("phone_clone_pool")

local W, H, RT_FORMAT = 690, 1206, 28
local APP_ID = "the_cut"
local APP_LABEL = "The Cut"
local ICON_PATH = "media/the_cut.png"

-- Phone UI event protocol.
local CHANNEL = 0xC44A10D7
local MSG_FOCUS, MSG_ACTION = 0x984750E7, 0xB841988C
local ACTION_OPEN, ACTION_CLOSE, ACTION_BACK = 0xE15DE0A1, 0xDE4D21CB, 0x728E4B44
local FOCUS_KEPT = 0.5

local phone_app_id = nil
local icon_key = nil
local saved_clone = nil -- runtime only: the pool returns the claimed stock id
local retry_left = 0.0
local said_offline = false

local in_ours = false
local opened_at = -10
local sel = 1
local scroll = 0
local focus_ours_at = nil
local grid_focus_tile = 0
local home_cleared_seen = nil

local function now() return vise.time.clock() end

local function phone_table()
    if type(vise.gameui) == "table" and type(vise.gameui.phone) == "table" then
        return vise.gameui.phone
    end
    return nil
end

local failures = {}
local function ncall(name, sig, ...)
    local res = table.pack(pcall(vise.native.call, name, sig, ...))
    if not res[1] then
        local key = name .. ": " .. tostring(res[2])
        if not failures[key] then
            failures[key] = true

        end
        return false
    end
    return true, table.unpack(res, 2, res.n)
end

-- The state, sent by the_cut_core.luau.
local state = nil
pcall(vise.events.on, "thecut.state", function(st) if type(st) == "table" then state = st end end)
local function ask_state() pcall(vise.events.emit, "thecut.ask", {}) end

local page = "main" -- "main", "activities", "robberies", "dev" or "dev_..."
local page_sel = {} -- page -> remembered selection
local function go_page(p)
    page_sel[page] = sel
    page = p
end

local DEV_PRESSES = 10
local dev_taps, dev_tap_at, dev_unlocked = 0, -10, false
local function build_rows()
    local list = {}
    if state == nil then
        table.insert(list, { kind = "info", label = "Waiting for The Cut..." })
        return list
    end
    if page == "main" then
        -- dirty money first, then Méndez's payment, then his job
        table.insert(list, { kind = "dirty", amount = tostring(state.dirty or "$0"),
            hint = "Finish an activity to launder all of it into your bank.",
            on_select = function() go_page("activities") end })
        local left = tonumber(state.boss_left) or 0
        local t = math.abs(left)
        local paid = state.paid == true and not state.heat
        table.insert(list, { kind = "boss", detail = if paid then "" else tostring(state.boss_owed),
            title = if state.heat then "PAY OFF THE COPS" else "MENDEZ PAYMENT",
            clock = if state.heat then "" elseif t >= 3600 then string.format("%d:%02d:%02d", t // 3600, (t // 60) % 60, t % 60) else string.format("%d:%02d", t // 60, t % 60),
            chip = if state.boss_paused then "Paused" else "",
            hint = if paid then "Paid" else tostring(state.boss_cut or "50%") .. " - " .. (if state.boss_short then "You're short"
                elseif state.heat then "Call off cops" else "Pay now"),
            paid = paid, -- the payment card is green once paid, red until then
            on_select = if paid then nil else function() pcall(vise.events.emit, "thecut.pay", {}) ask_state() end })
        if state.heat then
            table.insert(list, { kind = "note", warn = true, text = "Pay 75% to call off his cops. Busted or dead: you lose everything." })
        end
        if state.job then
            table.insert(list, { kind = "check", wrap = true, label = "Job: " .. tostring(state.job), value = state.job_done == true,
                detail = if state.job_done then "Done" elseif state.job_mission then "End" else "Start",
                on_select = function() pcall(vise.events.emit, "thecut.dev", { c = "gps" }) end })
        end
        -- one warning for what he still wants when the timer ends (payment, job, or both)
        if not state.heat then
            local owe_pay = state.paid ~= true
            local owe_job = state.job ~= nil and state.job_done ~= true
            local what = if owe_pay and owe_job then "Not paid and job not done"
                elseif owe_pay then "Not paid" elseif owe_job then "Job not done" else nil
            if what then
                table.insert(list, { kind = "note", warn = true, text = what .. " when the timer ends? Mendez calls his cops." })
            end
        end
        table.insert(list, { kind = "menu", label = "Robberies", icon = 9, detail = tostring(state.robbed or 0) .. "/" .. tostring(state.places or 0),
            on_select = function() go_page("robberies") end })
        -- Developer: hidden behind 10 presses (then open for the rest of the session)
        local left_presses = DEV_PRESSES - dev_taps
        table.insert(list, { kind = "action", label = "Developer", faint = not dev_unlocked,
            detail = if dev_unlocked then nil elseif dev_taps > 0 then string.format("%d more", left_presses) else nil,
            on_select = function()
                if not dev_unlocked then
                    if now() - dev_tap_at > 3 then dev_taps = 0 end
                    dev_tap_at = now()
                    dev_taps += 1
                    if dev_taps >= DEV_PRESSES then dev_unlocked = true else return end
                end
                go_page("dev")
            end })
    elseif string.sub(page, 1, 3) == "dev" then
        local function cmd(c, arg) pcall(vise.events.emit, "thecut.dev", { c = c, a = arg }) ask_state() end
        local function act(label, c, arg) return { kind = "action", label = label, on_select = function() cmd(c, arg) end } end
        if page == "dev" then
            table.insert(list, { kind = "check", label = "Pause The Cut", value = state.paused == true,
                on_select = function() cmd("pause", not (state.paused == true)) end })
            table.insert(list, { kind = "menu", label = "Captain Mendez", icon = 10, detail = "", on_select = function() go_page("dev_mendez") end })
            table.insert(list, { kind = "menu", label = "Places", icon = 7, detail = "", on_select = function() go_page("dev_places") end })
            table.insert(list, { kind = "menu", label = "Activities", icon = 8, detail = "", on_select = function() go_page("dev_acts") end })
            table.insert(list, { kind = "menu", label = "Raids", icon = 10, detail = "", on_select = function() go_page("dev_raid") end })
            table.insert(list, act("Reset Everything", "reset"))
        elseif page == "dev_mendez" then
            table.insert(list, act("Reset Time", "timer", 1200))
            table.insert(list, act("Call Cops", "heat"))
            table.insert(list, act("Remove Heat", "clear_heat"))
            table.insert(list, act("Raise Heat", "heat_up"))
            table.insert(list, act("New Job", "job"))
            table.insert(list, act("Complete Payment", "pay_done"))
            table.insert(list, act("Complete Job", "job_done"))
            table.insert(list, act("Launder $10,000", "launder"))
            table.insert(list, act("Launder All Dirty Money", "launder_all"))
            table.insert(list, act("Get Busted", "bust"))
        elseif page == "dev_raid" then
            table.insert(list, act("Start Raid", "raid"))
            table.insert(list, act("Go To Safehouse", "raid_home"))
            table.insert(list, act("Win Raid", "raid_win"))
            table.insert(list, act("Lose Raid", "raid_lose"))
            table.insert(list, act("Raid In 1 Min", "raid_soon"))
            table.insert(list, act("Clear Stars", "clear_stars"))
        elseif page == "dev_places" then
            table.insert(list, act("Skip Nearest Place", "skip"))
            table.insert(list, act("Mark Nearest Place Robbed", "rob"))
            table.insert(list, act("Refresh Locks", "locks"))
            table.insert(list, act("Clear Robbery Timeouts", "timeouts"))
        elseif page == "dev_acts" then
            for _, a in ipairs(state.activities or {}) do
                local id = tostring(a.id)
                table.insert(list, { kind = "check", label = tostring(a.label), value = a.done == true,
                    on_select = function() cmd(if a.done == true then "act_off" else "act_on", id) end })
            end
        end
    elseif page == "activities" then
        table.insert(list, { kind = "note", text = "Loot in your bags becomes dirty money. Each activity launders all of it into your bank, once per round. Activities are reset upon completing all of them." })
        for pass = 1, 2 do
            local want = pass == 2
            local any = false
            for _, a in ipairs(state.activities or {}) do
                if (a.done == true) == want then
                    if not any then table.insert(list, { kind = "header", label = if want then "Done" else "To do" }) any = true end
                    table.insert(list, { kind = "check", label = tostring(a.label), value = want })
                end
            end
        end
    else
        table.insert(list, { kind = "header", label = "By type" })
        for _, r in ipairs(state.kinds or {}) do
            table.insert(list, { kind = "info", label = tostring(r.label), detail = tostring(r.detail) })
        end
        for pass = 1, 2 do
            local want = pass == 2
            local any = false
            for line in string.gmatch(if type(state.list) == "table" then table.concat(state.list, "\n") else "", "[^\n]+") do
                local r, km, sx, sy, nm = string.match(line, "^(%d)|([^|]*)|([^|]*)|([^|]*)|(.*)$")
                local n = { robbed = r == "1", km = km, x = sx, y = sy, name = nm }
                if r ~= nil and (n.robbed == true) == want then
                    if not any then table.insert(list, { kind = "header", label = if want then "Robbed" else "To rob" }) any = true end
                    local x, y, name = tonumber(n.x) or 0, tonumber(n.y) or 0, tostring(n.name)
                    table.insert(list, { kind = "check", label = name, detail = tostring(n.km), value = want,
                        on_select = function()
                            ViseHelpers.set_new_waypoint_at_coord(x, y, 0.0)
                        end })
                end
            end
        end
    end
    return list
end

local rows = build_rows()

local function selectable(row)
    return row.kind == "action" or row.kind == "menu" or row.kind == "check" or row.kind == "boss" or row.kind == "dirty"
end

local function move_selection(delta)
    local i = sel
    for _ = 1, #rows do
        i += delta
        if i < 1 then i = #rows elseif i > #rows then i = 1 end
        if selectable(rows[i]) then
            sel = i
            return
        end
    end
end

local function activate_row()
    local row = rows[sel]
    if row == nil then return end
    if row.on_select then
        local before = page
        row.on_select()
        if page ~= before then
            rows = build_rows()
            sel = page_sel[page] or 0
            if rows[sel] == nil or not selectable(rows[sel]) then
                sel = 1
                for i, r in ipairs(rows) do if selectable(r) then sel = i break end end
            end
            scroll = 0
        else
            rows = build_rows() -- show the press count at once
            if sel > #rows then sel = #rows end
        end
    end
end

-- ---------------- handset render target + raw sprite painting ----------------

local rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }
local relink_noted = false

local function locate_handset()
    local okp, ped = ncall("PLAYER::PLAYER_PED_ID", "->h")
    if not okp or type(ped) ~= "string" then return nil end
    local okm, model = ncall("MOBILE::_GET_MOBILE_PHONE_MODEL_FOR_PED", "h->u32", ped)
    if not okm or type(model) ~= "number" then return nil end
    for _, name in { "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_RIGHT_HAND", "ENTITY::_GET_ENTITY_ATTACHED_TO_PED_LEFT_HAND" } do
        local ok, entity = ncall(name, "h->h", ped)
        if ok and type(entity) == "string" and vise.native.handle_valid(entity) then
            local ok2, m = ncall("ENTITY::GET_ENTITY_MODEL", "h->u32", entity)
            if ok2 and m == model then return entity end
        end
    end
    return nil
end

local function rt_detach()
    if rt.id >= 0 then
        if rt.linked and rt.entity ~= nil and vise.native.handle_valid(rt.entity) and rt.was >= 0 then
            ncall("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.was) -- vise-validate: ignore
        end
        ncall("GRAPHICS::_DEALLOCATE_RENDER_TARGET", "i32->", rt.id)
    end
    rt = { id = -1, was = -1, entity = nil, linked = false, drawn = 0 }
end

local function rt_attach()
    local entity = locate_handset()
    if entity == nil then return false end
    if rt.entity ~= nil and rt.entity ~= entity then
        rt_detach()
    end
    if rt.id < 0 then
        local ok, id = ncall("GRAPHICS::_ALLOCATE_RENDER_TARGET", "i32,i32,i32,b->i32", W, H, RT_FORMAT, false)
        if not ok or type(id) ~= "number" or id < 0 then return false end
        rt.id, rt.entity, rt.linked, rt.drawn = id, entity, false, 0
        local okw, was = ncall("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", entity, 0)
        rt.was = if okw and type(was) == "number" then was else -1

    end
    rt.entity = entity
    return true
end

local pics = {}
local pics_loaded = false

local function load_pic(path, name)
    local g = vise.gameui
    if type(g) ~= "table" or g.picture_load == nil then return end
    local ok, key, err = pcall(g.picture_load, path, name)
    if ok and key then
        pics[name] = { key = tostring(key), hash = vise.joaat(name) }
    end
end

local function ensure_pics()
    if pics_loaded then return end
    pics_loaded = true
    load_pic("media/phone_px.png", "toolkit_px")
    load_pic("media/phone_glyphs.png", "toolkit_glyphs")
    load_pic("media/cut_art.png", "cut_art")
end

local SPRITE_SIG = "u64,u32,f32,f32,f32,f32,f32,i32,i32,i32,i32,f32,f32,f32,f32->"

local function sprite(pic, x, y, w, h, c, u1, v1, u2, v2)
    if pic == nil then return end
    ncall("GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV", SPRITE_SIG,
        pic.key, pic.hash, (x + w / 2) / W, (y + h / 2) / H, w / W, h / H, 0.0,
        c[1], c[2], c[3], c[4] or 255, u1, v1, u2, v2)
end

local function rect(x, y, w, h, c)
    sprite(pics.toolkit_px, x, y, w, h, c, 0.25, 0.25, 0.75, 0.75)
end

local function text_width(s, face, size)
    local f = Glyphs.faces[face]
    if f == nil then return 0 end
    local total, last = 0, 0
    for i = 1, #s do
        local code = string.byte(s, i)
        local g = f.glyphs[code]
        if g ~= nil then
            total += g[7] + (f.kern[last * 65536 + code] or 0)
            last = code
        end
    end
    return total * size / f.px
end

local function text(x, y, s, face, size, c, align)
    local f = Glyphs.faces[face]
    local pic = pics.toolkit_glyphs
    if f == nil or pic == nil then return end
    local scale = size / f.px
    local tw = text_width(s, face, size)
    local pen = if align == "right" then x - tw elseif align == "center" then x - tw / 2 else x
    local last = 0
    for i = 1, #s do
        local code = string.byte(s, i)
        local g = f.glyphs[code]
        if g ~= nil then
            pen += (f.kern[last * 65536 + code] or 0) * scale
            last = code
            if g[3] > 0 then
                sprite(pic, pen + g[5] * scale, y + g[6] * scale, g[3] * scale, g[4] * scale, c,
                    g[1] / Glyphs.width, g[2] / Glyphs.height, (g[1] + g[3]) / Glyphs.width, (g[2] + g[4]) / Glyphs.height)
            end
            pen += g[7] * scale
        end
    end
end

-- Look: dark warm background with a soft red glow, rounded cards with shadows, icons from media/cut_art.png
-- (white masks, tinted). Colours are written in normal 0-255 values and converted to the linear light the
-- handset shows (otherwise everything comes out washed out).
local function lin(r, g, b, a)
    local function c(v) return math.floor(((math.clamp(v, 0, 255) / 255) ^ 2.2) * 255 + 0.5) end
    return { c(r), c(g), c(b), a or 255 }
end
local C = {
    bg_top = { 44, 14, 18 }, bg_bottom = { 12, 6, 8 },
    tile = lin(46, 24, 28), tile_hi = lin(84, 36, 38),
    accent = lin(238, 84, 52), accent_soft = lin(120, 44, 36), track = lin(26, 12, 14),
    boss = lin(200, 44, 40), boss_short = lin(132, 16, 26), boss_paid = lin(32, 128, 64), boss_half = lin(196, 96, 20),
    white = lin(255, 255, 255), soft = lin(236, 206, 200), faint = lin(156, 116, 112), done = lin(128, 108, 108),
    head = lin(255, 150, 110), sel_line = lin(255, 196, 160), shadow = { 0, 0, 0, 150 },
    glow = lin(236, 70, 40, 70), gloss = lin(255, 255, 255, 34),
}
local ART = { card = 0, ring = 1, shadow = 2, dot = 3, circle = 4, check = 5, chevron = 6, pin = 7,
    bolt = 8, mask = 9, dollar = 10, clock = 11, back = 12, glow = 13, fade = 14 }

local function cell_uv(i, f1x, f1y, f2x, f2y)
    local cx, cy = (i % 8) * 128, (i // 8) * 128
    return (cx + f1x * 128) / 1024, (cy + f1y * 128) / 256, (cx + f2x * 128) / 1024, (cy + f2y * 128) / 256
end
local function art(i, x, y, w, h, c)
    local p = pics.cut_art
    if p == nil then return end
    local u1, v1, u2, v2 = cell_uv(i, 0, 0, 1, 1)
    sprite(p, x, y, w, h, c, u1, v1, u2, v2)
end
-- A rounded shape of any size from one atlas cell: corners kept, edges stretched.
local K = 36 / 128
local function slice9(i, x, y, w, h, r, c)
    local p = pics.cut_art
    if p == nil then rect(x, y, w, h, c) return end
    r = math.min(r, w / 2, h / 2)
    local xs = { x, x + r, x + w - r, x + w }
    local ys = { y, y + r, y + h - r, y + h }
    local fs = { 0, K, 1 - K, 1 }
    for row = 1, 3 do
        for col = 1, 3 do
            local w2, h2 = xs[col + 1] - xs[col], ys[row + 1] - ys[row]
            if w2 > 0 and h2 > 0 then
                local u1, v1, u2, v2 = cell_uv(i, fs[col], fs[row], fs[col + 1], fs[row + 1])
                sprite(p, xs[col], ys[row], w2, h2, c, u1, v1, u2, v2)
            end
        end
    end
end
local function card(x, y, w, h, fill, selected, r)
    r = r or 28
    art(ART.shadow, x - 22, y - 14, w + 44, h + 46, C.shadow)
    slice9(ART.card, x, y, w, h, r, fill)
    if selected then slice9(ART.ring, x - 3, y - 3, w + 6, h + 6, r + 3, C.sel_line) end
end
local function bar(x, y, w, h, frac, fill)
    slice9(ART.card, x, y, w, h, h / 2, C.track)
    frac = math.clamp(frac or 0, 0, 1)
    if frac > 0 then slice9(ART.card, x, y, math.max(h, w * frac), h, h / 2, fill) end
end
local function fraction(s)
    local a, b = string.match(tostring(s or ""), "(%d+)%s*/%s*(%d+)")
    a, b = tonumber(a), tonumber(b)
    if a and b and b > 0 then return a / b end
    return 0
end
local function fit(label, face, size, room)
    while #label > 4 and text_width(label, face, size) > room do label = string.sub(label, 1, #label - 4) .. "..." end
    return label
end

local function wrap(str, face, size, width)
    local lines, line = {}, ""
    for word in string.gmatch(str, "%S+") do
        local try = if line == "" then word else line .. " " .. word
        if text_width(try, face, size) > width and line ~= "" then
            table.insert(lines, line)
            line = word
        else
            line = try
        end
    end
    if line ~= "" then table.insert(lines, line) end
    return lines
end
local NOTE_SIZE, NOTE_LINE = 25, 34

local function background()
    local steps = 12
    for i = 0, steps - 1 do
        local t = i / (steps - 1)
        local y0, y1 = math.floor(H * i / steps), math.floor(H * (i + 1) / steps)
        rect(0, y0, W, y1 - y0 + 1, lin(C.bg_top[1] + (C.bg_bottom[1] - C.bg_top[1]) * t,
            C.bg_top[2] + (C.bg_bottom[2] - C.bg_top[2]) * t, C.bg_top[3] + (C.bg_bottom[3] - C.bg_top[3]) * t))
    end
    art(ART.glow, -260, -420, W + 520, 900, C.glow)
end

local function header()
    -- the tile icon is already loaded (under its file name); draw that same picture
    if pics.cut_icon == nil and icon_key ~= nil then pics.cut_icon = { key = tostring(icon_key), hash = vise.joaat("the_cut") } end
    if page == "main" then
        if pics.cut_icon then sprite(pics.cut_icon, 36, 50, 88, 88, C.white, 0, 0, 1, 1) end
        text(142, 66, "THE CUT", "bold", 54, C.white)
    else
        art(ART.back, 26, 70, 48, 48, C.soft)
        local DEV_TITLES = { dev = "Developer", dev_mendez = "Mendez", dev_places = "Places", dev_acts = "Activities", dev_raid = "Raids" }
        local title = if page == "activities" then "Activities" elseif DEV_TITLES[page] then DEV_TITLES[page] else "Robberies"
        text(84, 54, title, "bold", 50, C.white)
        local sub = ""
        if state then
            sub = if page == "dev" then "Tests" elseif DEV_TITLES[page] then "Developer" elseif page == "activities" then string.format("%s/%s done", tostring(state.done or 0), tostring(state.total or 0))
                else string.format("%s/%s robbed", tostring(state.robbed or 0), tostring(state.places or 0))
        end
        text(86, 112, sub, "regular", 26, C.soft)
    end
end

local function height(row)
    if row.kind == "boss" then return 236 end
    if row.kind == "dirty" then return 196 end
    if row.wrap then -- long labels go onto a second line instead of being cut
        row.lines = row.lines or wrap(row.label or "", "regular", 31, W - 64 - 110 - 150)
        if #row.lines > 2 then row.lines = { row.lines[1], fit(table.concat(row.lines, " ", 2), "regular", 31, W - 64 - 110 - 150) } end
        return if #row.lines > 1 then 134 else 96
    end
    if row.kind == "menu" then return if string.find(tostring(row.detail or ""), "/") then 150 else 116 end
    if row.kind == "header" then return 58 end
    if row.kind == "info" then return 60 end
    if row.kind == "note" then
        row.lines = row.lines or wrap(row.text or "", "regular", NOTE_SIZE, W - 64 - 48)
        return #row.lines * NOTE_LINE + 30
    end
    return 96
end

local function draw_row(row, x, y, w, h, selected)
    if row.kind == "header" then
        text(x + 8, y + 18, string.upper(row.label), "semibold", 24, C.head)
    elseif row.kind == "note" then
        slice9(ART.card, x, y, w, h, 22, if row.warn then lin(90, 18, 22) else lin(30, 15, 18))
        local yy = y + 15
        for _, l in ipairs(row.lines or {}) do
            text(x + 24, yy, l, "regular", NOTE_SIZE, C.soft)
            yy += NOTE_LINE
        end
    elseif row.kind == "info" then
        text(x + 8, y + 6, row.label, "regular", 27, C.soft)
        text(x + w - 8, y + 6, row.detail or "", "semibold", 27, C.soft, "right")
        if not row.plain then bar(x + 8, y + 46, w - 16, 8, fraction(row.detail), C.accent_soft) end
    elseif row.kind == "dirty" then
        card(x, y, w, h, lin(52, 40, 18), selected, 34)
        art(ART.chevron, x + w - 54, y + 30, 32, 32, C.soft)
        art(ART.dot, x + 30, y + 30, 34, 34, lin(214, 168, 60))
        text(x + 78, y + 30, "DIRTY MONEY", "semibold", 26, C.white)
        text(x + 30, y + 72, row.amount or "$0", "bold", 72, lin(240, 200, 90))
        text(x + 30, y + 152, fit(row.hint or "", "regular", 22, w - 60), "regular", 22, C.soft)
    elseif row.kind == "boss" then
        card(x, y, w, h, if row.paid then C.boss_paid else C.boss_short, selected, 34)
        art(ART.clock, x + 32, y + 30, 34, 34, C.white)
        text(x + 78, y + 32, row.title or "MENDEZ PAYMENT", "semibold", 26, C.white)
        text(x + w - 32, y + 32, row.chip or "", "regular", 24, C.soft, "right")
        text(x + 30, y + 82, row.clock or "", "bold", 96, C.white)
        text(x + w - 32, y + 108, row.detail or "", "bold", 50, C.white, "right")
        text(x + w - 32, y + 168, row.hint or "", "regular", 24, C.soft, "right")
    elseif row.kind == "menu" then
        card(x, y, w, h, if selected then C.tile_hi else C.tile, selected)
        art(ART.dot, x + 26, y + 30, 76, 76, C.accent)
        art(row.icon or ART.bolt, x + 42, y + 46, 44, 44, C.white)
        text(x + 124, y + 36, row.label, "semibold", 36, C.white)
        text(x + w - 70, y + 36, row.detail or "", "bold", 38, C.white, "right")
        art(ART.chevron, x + w - 54, y + 40, 32, 32, C.faint)
        if string.find(tostring(row.detail or ""), "/") then bar(x + 124, y + 98, w - 124 - 36, 12, fraction(row.detail), C.accent) end
    elseif row.kind == "action" then
        card(x, y, w, h, if row.warn then C.boss_short elseif selected then C.tile_hi else C.tile, selected, 24)
        text(x + 28, y + 30, fit(row.label, "regular", 31, w - 200), "regular", 31, if row.faint and not selected then C.faint else C.white)
        if row.detail then text(x + w - 24, y + 34, row.detail, "regular", 25, C.faint, "right") end
    else -- check (activities, places)
        card(x, y, w, h, if selected then C.tile_hi else C.tile, selected, 24)
        local dy = (h - 96) // 2 -- the tick and the right text sit in the middle of taller (two-line) rows
        if row.value then
            art(ART.dot, x + 24, y + dy + 26, 44, 44, C.accent)
            art(ART.check, x + 30, y + dy + 32, 32, 32, C.white)
        else
            art(ART.circle, x + 24, y + dy + 26, 44, 44, C.faint)
        end
        local ink = if row.value and not selected then C.done else C.white
        local room = w - 110 - (if row.detail then 150 elseif row.tag then 130 else 20)
        if row.lines and #row.lines > 1 then
            text(x + 88, y + 26, row.lines[1], "regular", 31, ink)
            text(x + 88, y + 68, row.lines[2], "regular", 31, ink)
        else
            text(x + 88, y + 30, fit(row.label, "regular", 31, room), "regular", 31, ink)
        end
        if row.tag then
            text(x + w - 24, y + dy + 34, row.tag, "semibold", 25, C.head, "right")
        end
        if row.detail then
            if not row.wrap then art(ART.pin, x + w - 150, y + dy + 32, 28, 28, C.faint) end -- (no map pin on the job)
            text(x + w - 24, y + dy + 34, row.detail, "regular", 25, if selected then C.white else C.faint, "right")
        end
    end
end

local function paint()
    background()
    header()
    local list_y, list_bottom, gap = 184, H - 40, 16
    local function fits(from, to)
        local hgt = 0
        for i = from, to do hgt += height(rows[i]) + gap end
        return hgt <= list_bottom - list_y + gap
    end
    -- The first selectable row shows everything above it (notes, headers); the last one shows everything
    -- below it (the robbery types); otherwise the list follows the selection.
    local first_sel, last_sel = nil, nil
    for i, r in ipairs(rows) do if selectable(r) then first_sel = first_sel or i last_sel = i end end
    if sel == first_sel then
        scroll = 0
    elseif sel <= scroll then
        scroll = math.max(0, sel - 2)
    end
    while sel > scroll and not fits(scroll + 1, sel) do scroll += 1 end
    if sel == last_sel then
        while scroll < sel - 1 and not fits(scroll + 1, #rows) do scroll += 1 end
    end
    local y, last = list_y, scroll
    for i = scroll + 1, #rows do
        local row = rows[i]
        local hh = height(row)
        if y + hh > list_bottom then break end
        last = i
        draw_row(row, 32, y, W - 64, hh, i == sel)
        y += hh + gap
    end
    if last < #rows then art(ART.chevron, W / 2 - 16, H - 40, 32, 32, C.faint) end
end

local function paint_frame()
    ensure_pics()
    if pics.toolkit_px == nil or pics.toolkit_glyphs == nil then return end
    if not rt_attach() then return end
    ncall("HUD::SET_TEXT_RENDER_ID", "i32->", rt.id)
    local ok, err = pcall(paint)
    ncall("HUD::SET_TEXT_RENDER_ID", "i32->", 0)
    if not ok then

        return
    end
    rt.drawn += 1
    -- Link (and re-link only when the stock screen has displaced us):
    -- the stock screen asserts its own target when it opens, possibly
    -- after our first link, so check every frame and put ours back.
    local okc, cur = ncall("HUD::_GET_ENTITY_RENDER_TARGET_ID", "h,i32->i32", rt.entity, 0)
    if okc and type(cur) == "number" and cur ~= rt.id then
        ncall("GRAPHICS::_UPDATE_RENDER_TARGET_ON_ENTITY", "h,i32,i32->i32", rt.entity, 0, rt.id) -- vise-validate: ignore
        if not rt.linked then

        elseif not relink_noted then
            relink_noted = true

        end
        rt.linked = true
    elseif okc then
        rt.linked = true
    end
end

-- ---------------- phone event detection (UIEVENTS peek) ----------------

local NAV_CONTROLS = {}
for _, name in ipairs({
    "INPUT_FRONTEND_NAV_UP", "INPUT_FRONTEND_NAV_DOWN", "INPUT_FRONTEND_NAV_LEFT", "INPUT_FRONTEND_NAV_RIGHT",
    "INPUT_FRONTEND_UP", "INPUT_FRONTEND_DOWN", "INPUT_FRONTEND_LEFT", "INPUT_FRONTEND_RIGHT",
    "INPUT_GAME_MENU_UP", "INPUT_GAME_MENU_DOWN", "INPUT_GAME_MENU_LEFT", "INPUT_GAME_MENU_RIGHT",
    "INPUT_CELLPHONE_UP", "INPUT_CELLPHONE_DOWN", "INPUT_CELLPHONE_LEFT", "INPUT_CELLPHONE_RIGHT",
    "INPUT_CELLPHONE_SCROLL_FORWARD", "INPUT_CELLPHONE_SCROLL_BACKWARD",
}) do
    table.insert(NAV_CONTROLS, vise.joaat(name))
end

local function hold_navigation()
    for _, control in ipairs(NAV_CONTROLS) do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, control, true)
    end
end

-- Tell VISE (and mods that ask it, such as the keyboard and mouse controls' phone touchscreen) that our screen is
-- up over the phone, so their input goes to us and not to the Settings screen underneath.
local function claim_phone(on)
    local ph = phone_table()
    if ph == nil or type(ph.overlay_set) ~= "function" or phone_app_id == nil then return end
    pcall(ph.overlay_set, phone_app_id, on, if on then APP_LABEL else nil)
end

local function leave_ours(why)
    if not in_ours then return end
    in_ours = false
    home_cleared_seen = nil
    rt_detach()
    claim_phone(false)

end

local function enter_ours(how)
    in_ours = true
    relink_noted = false
    scroll = 0
    page = "main"
    ask_state()
    rows = build_rows()
    sel = 1
    for i, r in ipairs(rows) do if r.kind == "menu" then sel = i break end end
    if not selectable(rows[sel] or {}) then
        for i, r in ipairs(rows) do if selectable(r) then sel = i break end end
    end
    opened_at = now()
    claim_phone(true)

end

-- All launches reported for our handle right now (drained).
local function launches()
    local ph = phone_table()
    if ph == nil or phone_app_id == nil or type(ph.app_poll) ~= "function" then return 0 end
    local n = 0
    for _ = 1, 8 do
        local ok, got = pcall(ph.app_poll, phone_app_id)
        local hit = ok and got == phone_app_id
        if not hit then break end
        n += 1
    end
    return n
end

local function focus_tick()
    local ph = phone_table()
    if ph == nil or phone_app_id == nil or type(ph.screen_state) ~= "function" then return end
    local ok, s = pcall(ph.screen_state)
    if not ok or type(s) ~= "table" then return end
    local cleared = if type(s.home_clear_generation) == "number" then s.home_clear_generation else nil
    if in_ours then
        if home_cleared_seen == nil then
            home_cleared_seen = cleared
        elseif cleared ~= nil and cleared ~= home_cleared_seen then
            leave_ours("home returned without a message")
            return
        end
    end
    if s.focused_app_kind == "vise_app" and s.focused_app_id == phone_app_id then
        focus_ours_at = now()
    elseif s.focused_app_kind ~= "none" then
        focus_ours_at = nil
    end
end

local go_back -- set below
local function phone_tick()
    local okp, pending = ncall("UIEVENTS::EVENTS_UI_IS_PENDING", "u32->b", CHANNEL)
    if not okp or not pending then return end
    -- Launches counted at earlier peeks are stale for this open.
    launches()
    local msg = buffer.create(128)
    local ok, got = ncall("UIEVENTS::EVENTS_UI_PEEK_MESSAGE", "u32,buf->b", CHANNEL, msg)
    if not ok or not got then return end
    local kind = buffer.readu32(msg, 0)
    local arg = buffer.readu32(msg, 8)

    if kind == MSG_FOCUS then
        if arg ~= 0 then
            -- The stock screen under ours (e.g. Contacts) focuses its own list items: only a home-grid tile means we left.
            local grid_tile = false
            local ph = phone_table()
            if ph ~= nil and type(ph.home_apps) == "function" then
                local okh, apps = pcall(ph.home_apps)
                if okh and type(apps) == "table" then
                    for _, e in ipairs(apps) do
                        if type(e) == "table" and (e.id == arg or e.tile_id == arg) then grid_tile = true break end
                    end
                end
            end
            if not in_ours then grid_focus_tile = arg
            elseif grid_tile and arg ~= phone_app_id and arg ~= saved_clone then
                grid_focus_tile = arg
                leave_ours("tile focus")
            end
        end
    elseif kind == MSG_ACTION and arg == ACTION_OPEN and not in_ours then
        local ours_recently = focus_ours_at ~= nil and (now() - focus_ours_at) <= math.max(FOCUS_KEPT, 2.0)
        local grid_ours = grid_focus_tile == phone_app_id
        if launches() > 0 or ours_recently or grid_ours then
            enter_ours("event open")
            home_cleared_seen = nil
        end
    elseif kind == MSG_ACTION and arg == ACTION_CLOSE then
        leave_ours("closed")
    elseif in_ours and kind == MSG_ACTION and arg == ACTION_BACK then
        go_back("back")
    elseif in_ours and kind == MSG_ACTION then
        -- A press meant for the stock screen underneath: take it off the
        -- queue so it never acts. Our own input is read separately.
        ncall("UIEVENTS::EVENTS_UI_POP_MESSAGE", "u32->", CHANNEL)
    end
end

-- ---------------- input ----------------

local function pressed(name)
    local ok, down = pcall(vise.input.just_pressed, name)
    return ok and down == true
end

local function pad_pressed(name)
    local ok, down = pcall(vise.input.pad_just_pressed, name)
    return ok and down == true
end

local last_back = -10
go_back = function(why)
    if now() - last_back < 0.35 then return end
    last_back = now()
    if page ~= "main" then
        page = if string.sub(page, 1, 4) == "dev_" then "dev" else "main"
        rows = build_rows()
        sel = page_sel[page] or 1
        if rows[sel] == nil or not selectable(rows[sel]) then sel = 1 end
        scroll = 0
    else
        leave_ours(why)
    end
end

local function handle_input()
    if now() - opened_at < 0.4 then return end -- the click that opened the app is not a click in it
    if pressed("UP") or pad_pressed("DPAD_UP") then
        move_selection(-1)
    elseif pressed("DOWN") or pad_pressed("DPAD_DOWN") then
        move_selection(1)
    elseif pressed("ENTER") or pressed("RETURN") or pad_pressed("A") or pad_pressed("CROSS") then
        activate_row()
    elseif pressed("BACKSPACE") or pad_pressed("B") or pad_pressed("CIRCLE") then
        go_back("back key")
    end
end

local function unregister_tile()
    local ph = phone_table()
    if phone_app_id ~= nil and ph ~= nil then
        ph.app_remove(phone_app_id)
    end
    phone_app_id = nil
end

local refresh_t = 0.0
vise.on_tick(function(dt)
    ClonePool.pump(dt)

    if phone_app_id == nil then
        retry_left -= dt
        if retry_left <= 0 then
            retry_left = 2.0
            if type(vise.gameui) == "table" and vise.gameui.available() then
                if icon_key == nil then
                    local key = vise.gameui.picture_load(ICON_PATH)
                    if type(key) == "string" then icon_key = key end
                end
                if icon_key ~= nil then
                    ensure_pics()
                    ClonePool.request({
                        key = APP_ID, name = APP_ID, label = APP_LABEL,
                        icon_key = icon_key,
                        want_stock = 0xA4FEB6F7, -- the Settings screen (as Buck Palace and Ober use)
                        on_done = function(ok, id, stock, err)
                            if ok then
                                phone_app_id = id
                                if type(stock) == "number" then
                                    saved_clone = stock
                                end

                            else
                                retry_left = 2.0

                            end
                        end,
                    })
                end
            elseif not said_offline then
                said_offline = true

            end
        end
    end

    focus_tick()
    phone_tick()

    if in_ours then
        hold_navigation()
        handle_input()
        if in_ours then
            refresh_t += dt
            if refresh_t >= 1.0 then
                refresh_t = 0.0
                ask_state()
                rows = build_rows()
                if sel > #rows then sel = #rows end
            end
            paint_frame()
        end
    end
end)

vise.on_unload(function()
    rt_detach()
    unregister_tile()
end)
