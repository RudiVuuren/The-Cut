--!nonstrict
-- The Cut: bank vault doors open by themselves. Near one of the 22 banks, every second a sweep of sight lines
-- (24 directions, 25 m) looks for vault doors; each one found is opened through the game's own door system (or,
-- if it won't swing, taken out of the way) and held open while you're near. Far away, it's left to the game.
-- Vault door models and the open-by-door-system method: The Ultimate Bank Heist Mod by FireMedicMason (names from
-- the Florinida Research Library by MK), as used in our old bank heist mod. The ray sweep is needed: the
-- closest-object search doesn't find vault doors.
local TAG = "[the cut vaults] "
local PLACES = require("the_cut_places")

local NEAR_BANK = 70 -- metres from a bank's door: sweep for vault doors
local FORGET = 90    -- metres: further than this, an opened door is left to the game again
local NO_MODEL = "0x0000000000000000"
local DOORS = {
    "0x2167A5E9E590C6EC", -- mint_door_vault_03a_l
    "0x593D0F01F431B29B", -- mint_door_vault_03a_r
    "0x2297531653899C58", -- mint_door_vault_03b_l
    "0xEBCC816B989EA5C7", -- mint_door_vault_03b_r
    "0x282240104F130B51", -- mint_door_vault_01a_1m1_l
    "0x6019027016986FC1", -- mint_door_vault_01a_1m1_r
    "0x88F8E77793317CE0", -- mint_door_vault_01b_1m1_l
    "0xEE9320A659DC5F42", -- mint_door_vault_01b_1m1_r
    "0xB905E4442E4CE47F", -- mint_door_vault_02a_2m5_r
    "0x35B017BFD2270403", -- mint_door_vault_02b_2m5_r
}
local IS_VAULT = {}
for _, m in ipairs(DOORS) do IS_VAULT[m:sub(-8):lower()] = true end

local BANKS = {}
for _, pl in ipairs(PLACES) do
    if pl[1] == "bank" then table.insert(BANKS, { pl[3], pl[4] }) end
end

local failed = {}
local function N(name, sig, ...)
    local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
    if ok then return a, b, c end
    if not failed[name] then failed[name] = true vise.log(TAG .. name .. " failed: " .. tostring(a)) end
    return nil
end
local function valid(h)
    if h == nil then return false end
    local ok, yes = pcall(vise.native.handle_valid, h)
    return ok and yes == true
end
local function coords(h)
    local x, y, z = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, false)
    if type(x) == "number" then return x, y, z end
    return nil
end

-- doors we opened: { ent, id (door system, or nil), x, y, z, check (ticks left to see it move), before, hidden }
local opened = {}
local function known(ent)
    for _, d in ipairs(opened) do if d.ent == ent then return d end end
    return nil
end

local function hide(d)
    N("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", d.ent, false, false, false)
    N("ENTITY::SET_ENTITY_VISIBLE", "h,b->", d.ent, false)
    d.id, d.hidden = nil, true
    vise.log(TAG .. "a vault door would not swing: moved out of the way")
end

local function open(ent)
    local x, y, z = coords(ent)
    if not x then return end
    local d = { ent = ent, x = x, y = y, z = z }
    local id = N("OBJECT::_GET_DOOR_FROM_ENTITY", "h->u64", ent)
    if id and id ~= NO_MODEL then
        d.id = id
        N("OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 0, 0)
        N("OBJECT::_SET_DOOR_LOCK_STATE", "u64,i32->", id, 0)
        d.before = N("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", id) or 0
        N("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", id, -1, false, 2)
        d.check = 90 -- about 3 s to see it move, else it is moved out of the way
    else
        hide(d)
    end
    table.insert(opened, d)
    vise.log(string.format("%svault door opened at %.0f %.0f %.0f", TAG, x, y, z))
end

local function close(d)
    if d.id then
        N("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", d.id, 0, false, 2)
    elseif d.hidden and valid(d.ent) then
        N("ENTITY::SET_ENTITY_COLLISION", "h,b,b,b->", d.ent, true, true, true)
        N("ENTITY::SET_ENTITY_VISIBLE", "h,b->", d.ent, true)
    end
end

-- What a straight line from the player hits (entity), if anything.
local function ray(p, x, y, z, dx, dy, len)
    local pr = N("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32",
        x, y, z, x + dx * len, y + dy * len, z, -1, p, 4)
    if not pr or pr == 0 then return nil end
    local hit, pos, nrm, ent = buffer.create(64), buffer.create(64), buffer.create(64), buffer.create(16)
    N("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->i32", pr, hit, pos, nrm, ent, false)
    local h = buffer.tostring(ent)
    if buffer.readi32(hit, 0) == 0 or not valid(h) then return nil end
    return h
end

local function is_vault(ent)
    local model = N("ENTITY::GET_ENTITY_MODEL", "h->u64", ent)
    return type(model) == "string" and IS_VAULT[model:sub(-8):lower()] == true
end

local function near_bank(x, y)
    for _, b in ipairs(BANKS) do
        if (b[1] - x) ^ 2 + (b[2] - y) ^ 2 < NEAR_BANK * NEAR_BANK then return true end
    end
    return false
end

local scan, hold = 0, 0
vise.on_tick(function(dt)
    dt = (type(dt) == "number" and dt > 0 and dt < 1) and dt or 0.033

    -- doors just asked to open: did the door system move them?
    for _, d in ipairs(opened) do
        if d.check then
            d.check -= 1
            local now = N("OBJECT::_GET_DOOR_OPEN_RATIO", "u64->f32", d.id)
            if type(now) == "number" and math.abs(now - (d.before or 0)) > 0.02 then
                d.check = nil
            elseif d.check <= 0 then
                d.check = nil
                hide(d)
            end
        end
    end

    scan += dt
    hold += dt
    if scan < 1.0 then return end
    scan = 0
    local p = N("PLAYER::PLAYER_PED_ID", "->h")
    if not valid(p) then return end
    local px, py, pz = coords(p)
    if not px then return end

    if near_bank(px, py) then
        for i = 0, 23 do
            local a = i * math.pi / 12
            local ent = ray(p, px, py, pz, math.cos(a), math.sin(a), 25)
            if ent and is_vault(ent) and not known(ent) then open(ent) end
        end
    end

    -- keep them open while you are near (the game swings doors back), let go of them far away
    local again = hold >= 2
    if again then hold = 0 end
    for i = #opened, 1, -1 do
        local d = opened[i]
        local far = math.sqrt((px - d.x) ^ 2 + (py - d.y) ^ 2 + (pz - d.z) ^ 2) > FORGET
        if far or not valid(d.ent) then
            if far then close(d) end
            table.remove(opened, i)
        elseif again and d.id and not d.check then
            N("OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", d.id, -1, false, 2)
        end
    end
end)

vise.on_unload(function()
    for _, d in ipairs(opened) do pcall(close, d) end
end)

vise.log(TAG .. "loaded: " .. #BANKS .. " banks")
