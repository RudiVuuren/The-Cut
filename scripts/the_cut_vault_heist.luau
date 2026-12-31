-- The Cut: bank vaults you cut open yourself. This is Vault Heist 1.2.0 by Hiro1137 (MIT License,
-- github.com/Hiro1137/vault-heist; see media/VaultHeist-LICENSE.txt), built in so The Cut's banks have vaults to rob:
-- [F] at a vault door starts the game's blowtorch cut, the alarm goes off 10-30 s later, and the trolleys inside hold
-- marked cash (which The Cut turns into dirty money once it is in your bag). It replaces The Cut's old vault opener.
-- Vault Heist (VISE Luau single-folder package)
-- Flow:
--   1. HAS_DRILL     -> Go to any of the 18 verified vault sites (17 banks + 1 jewelry store)
--   2. DRILLING      -> Cut vault door via invisible scaled container blowtorch minigame (or native_tug / thermal_bar)
--   3. ALARM_LOOTING -> Delayed native alarm + wanted stars; native silver trolley [F] marked cash inside
--   4. ESCAPE        -> Leave vault & lose wanted level to finish heist and start cooldown

local CONFIG = require("the_cut_vault_config")
local VAULT_SITES = require("the_cut_vault_catalog")
local Prompt = require("the_cut_prompt_helpers")

local STATE_HAS_DRILL = "HAS_DRILL"
local STATE_DRILLING = "DRILLING"
local STATE_LOOTING = "ALARM_LOOTING"
local STATE_ESCAPE = "ESCAPE"

local state = {
	ready = false,
	phase = STATE_HAS_DRILL,
	status = "Initializing...",

	active_site = nil, -- VaultSite currently being drilled / looted
	nearest_site = nil,
	nearest_site_dist = 99999.0,

	-- Drill mini-game state
	drill_progress = 0.0,
	drill_heat = 0.0,
	overheat_timer = 0.0,

	-- Spawned props / loot state
	vault_prompt = nil,
	vault_prompt_site_id = nil,
	vault_prompt_exists_poll = 0.0,
	vault_prompt_retry_at = 0.0,
	vault_prompt_door_open = false,
	vault_prompt_door_open_site_id = nil,
	vault_prompt_door_open_poll = 0.0,
	held_open_doors = {}, -- { door_id_str } kept open during ALARM_LOOTING
	held_open_locked = {}, -- { [door_id_str] = true } once locked wide open
	held_open_origin = nil :: any,
	cached_door_ids = {}, -- { [site_id] = door_id_u64_str } avoids repeated full-pool _DOOR_FIND_NEAREST scans
	door_find_retry_at = {}, -- { [site_id] = elapsed_sec } negative-cache backoff when door not yet streamed
	last_door_hold_poll = 0.0,
	drill_entity = nil,
	cut_ptfx_handle = nil,
	cut_ptfx_started = false,
	cut_ptfx_elapsed = 0.0,
	cut_ptfx_last_log = 0.0,
	cut_fx_asset_requested = false,
	cut_anim_started = false,
	cut_soundbank_id = nil,
	cut_sound_id = nil,
	cut_sound_started = false,
	pending_spawns = {}, -- { { req_id, kind ("drill" | "loot" | "loot_deco"), model, loot_index, elapsed } }
	loot_items = {}, -- { { x, y, z, entity, prompt, collected, value, label } }
	spawned_trolleys = {}, -- { [site_id] = entity_handle }
	spawned_extra_trolleys = {}, -- { [site_id] = entity_handle } (2nd trolley for jackpot tier)
	last_trolley_state_by_site = {}, -- { [site_id] = last_prop_state_hash } avoids repeating identical stack layout back-to-back
	total_collected = 0,
	lifetime_earnings = 0,
	cooldowns = {}, -- site_id -> remaining seconds
	vault_recovery = {}, -- site_id -> remaining seconds until 100% cash recovery
	recovery_dirty = false,
	last_recovery_save = 0.0,
	last_clock_poll = 0.0,
	last_clock_hour = nil :: number?,

	elapsed_sec = 0.0,
	last_wanted_poll = 0.0,
	current_wanted = 0,
	alarm_pending = false,
	alarm_fire_at = 0.0,
	alarm_site = nil :: any,
	resolved_lang = "en",
	lang_resolved = false,
	last_lang_ped = nil :: any,
	lang_retry_at = 0.0,
	last_idle_pos_poll = -1.0,
}

local function get_prompt_text(key: string): string
	local prompts = CONFIG.prompts
	if type(prompts) == "table" then
		local tbl = prompts[state.resolved_lang] or prompts.en
		if type(tbl) == "table" and type(tbl[key]) == "string" then
			return tbl[key]
		end
	end
	if key == "drill_vault" then
		return "CUT VAULT"
	elseif key == "grab_jewelry" then
		return "GRAB JEWELRY"
	end
	return "GRAB MARKED CASH"
end

local function dist3(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx = ax - bx
	local dy = ay - by
	local dz = az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function is_nonzero_id(id: any): boolean
	if type(id) ~= "string" then
		return false
	end
	return id ~= "" and id ~= "0x0000000000000000" and id ~= "0x0"
end

local function load_persisted()
	local saved_earn = vise.storage.get("lifetime_earnings")
	if type(saved_earn) == "number" then
		state.lifetime_earnings = saved_earn
	end
	local saved_cd = vise.storage.get("cooldowns")
	if type(saved_cd) == "table" then
		state.cooldowns = saved_cd
	end
	local saved_rec = vise.storage.get("vault_recovery")
	if type(saved_rec) == "table" then
		state.vault_recovery = saved_rec
	end
end

local function save_cooldowns()
	vise.storage.set("cooldowns", state.cooldowns)
end

local function save_vault_recovery()
	vise.storage.set("vault_recovery", state.vault_recovery)
	state.recovery_dirty = false
	state.last_recovery_save = state.elapsed_sec
end

local function get_recovery_cfg()
	local lv = CONFIG.models and CONFIG.models.loot_variation
	return (type(lv) == "table" and type(lv.recovery) == "table") and lv.recovery or nil
end

local function mark_vault_robbed(site_id: string)
	local rec = get_recovery_cfg()
	if not rec or rec.enabled ~= true then
		return
	end
	local full_sec = tonumber(rec.full_recovery_seconds) or 1800
	if full_sec <= 0 then
		return
	end
	state.vault_recovery[site_id] = full_sec
	save_vault_recovery()

end

local function get_vault_recovery_pct(site_id: string?): number
	if not site_id then
		return 1.0
	end
	local rec = get_recovery_cfg()
	if not rec or rec.enabled ~= true then
		return 1.0
	end
	local full_sec = tonumber(rec.full_recovery_seconds) or 1800
	if full_sec <= 0 then
		return 1.0
	end
	local rem = state.vault_recovery[site_id]
	if type(rem) ~= "number" or rem <= 0 then
		state.vault_recovery[site_id] = nil
		return 1.0
	end
	return math.clamp(1.0 - (rem / full_sec), 0.0, 1.0)
end

local function advance_all_vault_recovery(delta_sec: number)
	if delta_sec <= 0 then
		return
	end
	local any_finished = false
	local any_active = false
	for id, rem in pairs(state.vault_recovery) do
		if type(rem) == "number" then
			local next_rem = rem - delta_sec
			if next_rem <= 0 then
				state.vault_recovery[id] = nil
				any_finished = true

			else
				state.vault_recovery[id] = next_rem
				any_active = true
			end
		end
	end
	if any_finished then
		save_vault_recovery()
	elseif any_active then
		state.recovery_dirty = true
		-- Avoid frequent main-thread disk I/O hitches; flush on state transitions, unload/shutdown, or every 5 min
		if (state.elapsed_sec - state.last_recovery_save) >= 300.0 then
			save_vault_recovery()
		end
	end
end

local function save_earnings()
	vise.storage.set("lifetime_earnings", state.lifetime_earnings)
end

local function is_on_cooldown(site_id: string): (boolean, number)
	local rem = state.cooldowns[site_id]
	if type(rem) ~= "number" or rem <= 0 then
		state.cooldowns[site_id] = nil
		return false, 0
	end
	return true, math.ceil(rem)
end

local function tick_cooldowns(dt: number)
	local changed = false
	for id, rem in pairs(state.cooldowns) do
		if type(rem) == "number" then
			local next_rem = rem - dt
			if next_rem <= 0 then
				state.cooldowns[id] = nil
				changed = true
			else
				state.cooldowns[id] = next_rem
			end
		end
	end
	if changed then
		save_cooldowns()
	end
	advance_all_vault_recovery(dt)
end

local function get_player()
	local ok_ped, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
	if not ok_ped or not ped then
		return nil, false, 0, 0, 0
	end
	local ok_pos, x, y, z = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok_pos or type(x) ~= "number" then
		return ped, false, 0, 0, 0
	end
	return ped, true, x, y, z
end

local function get_player_heading(ped: any): number
	if not ped then
		return 0.0
	end
	local ok_h, hdg = pcall(vise.native.call, "ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
	return (ok_h and type(hdg) == "number") and hdg or 0.0
end

local SPAWN_STATE_PENDING = 1
local SPAWN_STATE_READY = 2
local SPAWN_STATE_FAILED = 3

local function delete_prop(handle: any, was_attached: boolean?)
	if not handle or not vise.native.handle_valid(handle) then
		return
	end
	if was_attached then
		pcall(vise.native.call, "PED::DETACH_CARRIABLE_ENTITY", "h,b,b->", handle, true, true)
		pcall(vise.native.call, "ENTITY::DETACH_ENTITY", "h,b,b->", handle, true, true)
	end
	pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", handle, false, false)
	pcall(vise.native.call, "ENTITY::SET_ENTITY_COLLISION", "h,b,b->", handle, false, false)
end

local function release_spawn_req(req_id: number)
	if req_id and req_id > 0 and vise.native.resolve("VISE::_CREATE_RELEASE") ~= nil then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->", req_id)
	end
end

local function queue_object_spawn(kind: string, model_name_or_hash: string, x: number, y: number, z: number, loot_index: number?)
	if vise.native.resolve("VISE::_CREATE_OBJECT_TRACKED") == nil or vise.native.resolve("VISE::_CREATE_RESULT") == nil then

		return nil
	end
	-- Support direct 64-bit hex hash (e.g. "0xCC8B2EC5037E818D") or name via vise.mm3_64
	local model_hash = model_name_or_hash
	if string.sub(model_name_or_hash, 1, 2) ~= "0x" and string.sub(model_name_or_hash, 1, 2) ~= "0X" then
		model_hash = vise.mm3_64(model_name_or_hash)
	end
	local ok, req_id = pcall(
		vise.native.call,
		"VISE::_CREATE_OBJECT_TRACKED",
		"u64,v3,b->u32",
		model_hash,
		x,
		y,
		z,
		false
	)
	if ok and type(req_id) == "number" and req_id ~= 0 then
		table.insert(state.pending_spawns, {
			req_id = req_id,
			kind = kind,
			model = model_name_or_hash,
			loot_index = loot_index,
			elapsed = 0.0,
		})

		return req_id
	end

	return nil
end

local function poll_pending_spawns(dt: number, ped: any)
	if #state.pending_spawns == 0 then
		return
	end
	local i = 1
	while i <= #state.pending_spawns do
		local entry = state.pending_spawns[i]
		entry.elapsed += dt
		local ok, res_state, handle = pcall(vise.native.call, "VISE::_CREATE_RESULT", "u32->i32,h", entry.req_id)
		if not ok then
			release_spawn_req(entry.req_id)
			table.remove(state.pending_spawns, i)
		elseif res_state == SPAWN_STATE_PENDING then
			if entry.elapsed > 15.0 then

				release_spawn_req(entry.req_id)
				table.remove(state.pending_spawns, i)
			else
				i += 1
			end
		elseif res_state == SPAWN_STATE_READY then
			release_spawn_req(entry.req_id)
			table.remove(state.pending_spawns, i)
			local valid = vise.native.handle_valid(handle)

			if valid then
				if entry.kind == "drill" then
					if ped and vise.native.handle_valid(ped) then
						local a = CONFIG.drill_attach
						pcall(
							vise.native.call,
							"ENTITY::ATTACH_ENTITY_TO_ENTITY",
							"h,h,i32,v3,v3,b,b,b,b,i32,b->",
							handle,
							ped,
							a.bone_id,
							a.ox,
							a.oy,
							a.oz,
							a.rx,
							a.ry,
							a.rz,
							true,
							true,
							false,
							true,
							1,
							true
						)
					end
					state.drill_entity = handle

				elseif entry.kind == "loot_deco" and entry.loot_index and state.loot_items[entry.loot_index] then
					local item = state.loot_items[entry.loot_index]
					if item.collected then
						delete_prop(handle, false)
					else
						item.extra_entities = item.extra_entities or {}
						table.insert(item.extra_entities, handle)
						pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", handle, true, false)
					end
				elseif entry.kind == "loot" and entry.loot_index and state.loot_items[entry.loot_index] then
					local item = state.loot_items[entry.loot_index]
					item.entity = handle
					if not item.on_trolley then
						pcall(vise.native.call, "OBJECT::PLACE_OBJECT_ON_GROUND_PROPERLY", "h->", handle)
					end
					pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", handle, true, false)
					if item.is_bank and item.on_trolley then
						if CONFIG.models.bank_loot_cash_a then
							queue_object_spawn("loot_deco", CONFIG.models.bank_loot_cash_a, item.x - 0.16, item.y, item.z, entry.loot_index)
						end
						if CONFIG.models.bank_loot_cash_b then
							queue_object_spawn("loot_deco", CONFIG.models.bank_loot_cash_b, item.x + 0.16, item.y, item.z, entry.loot_index)
						end
					elseif item.is_bank and CONFIG.models.bank_loot_cash_a then
						queue_object_spawn("loot_deco", CONFIG.models.bank_loot_cash_a, item.x, item.y, item.z, entry.loot_index)
					end
					if item.prompt then
						Prompt.remove(item.prompt)
						item.prompt = nil
					end
					local pkey = (state.active_site and state.active_site.kind == "jewelry") and "grab_jewelry" or "grab_cash"
					local ptext = get_prompt_text(pkey)
					local pz_off = item.on_trolley and 0.15 or 0.85
					local lpid = Prompt.on(handle, ptext, 0.0, 0.0, pz_off)
					if lpid then
						item.prompt = lpid
					end
				end
			end
		else

			release_spawn_req(entry.req_id)
			table.remove(state.pending_spawns, i)
		end
	end
end

local function stop_cut_audio()
	if state.cut_sound_id and state.cut_sound_id > 0 then
		pcall(vise.native.call, "AUDIO::_AUDIO_SOUNDBANK_SOUND_STOP", "i32->", state.cut_sound_id)
		pcall(vise.native.call, "AUDIO::_AUDIO_SOUNDBANK_SOUND_CLEANUP", "i32->", state.cut_sound_id)
		state.cut_sound_id = nil
	end
	if state.cut_soundbank_id and state.cut_soundbank_id > 0 then
		pcall(vise.native.call, "AUDIO::_AUDIO_SOUNDBANK_CLEANUP", "i32->", state.cut_soundbank_id)
		state.cut_soundbank_id = nil
	end
	state.cut_sound_started = false
end

local function update_cut_audio()
	-- Disabled: AUDIO::_AUDIO_SOUNDBANK_CREATE expects a struct pointer (newobj 0x7fcc in bf544a02),
	-- passing integer 0 causes a native crash/freeze.
	return
end

local function stop_cut_ptfx()
	stop_cut_audio()
	if state.cut_ptfx_handle then
		pcall(vise.native.call, "GRAPHICS::STOP_PARTICLE_FX_LOOPED", "i32->", state.cut_ptfx_handle)
		state.cut_ptfx_handle = nil
	end
	state.cut_ptfx_started = false
	state.cut_ptfx_elapsed = 0.0
	state.cut_ptfx_last_log = 0.0
	state.cut_fx_asset_requested = false
	state.cut_anim_started = false
end

local function start_cut_ptfx_at(x: number, y: number, z: number): boolean
	if state.cut_ptfx_handle then
		pcall(vise.native.call, "GRAPHICS::STOP_PARTICLE_FX_LOOPED", "i32->", state.cut_ptfx_handle)
		state.cut_ptfx_handle = nil
	end
	if not CONFIG.hooks.use_cut_ptfx_fallback then
		return
	end
	local asset = CONFIG.hooks.cut_ptfx_asset_hash
	local fx = CONFIG.hooks.cut_ptfx_effect_coord_a
	if not asset or not fx then
		return false
	end
	local ok_use = pcall(vise.native.call, "GRAPHICS::USE_PARTICLE_FX_ASSET", "u32->", asset)
	local ok, handle = pcall(
		vise.native.call,
		"GRAPHICS::_START_PTFX_LOOPED_AT_COORD",
		"u32,v3,v3,f32,b,b,b,b,i32->i32",
		fx,
		x,
		y,
		z,
		0.0,
		0.0,
		0.0,
		1.0,
		false,
		false,
		false,
		true,
		0
	)

	if ok and type(handle) == "number" and handle ~= 0 then
		state.cut_ptfx_handle = handle
		state.cut_ptfx_started = true
		pcall(vise.native.call, "GRAPHICS::SET_PARTICLE_FX_LOOPED_EVOLUTION", "i32,u32,f32->", handle, 0x5DCCB711, 1.0)
		return true
	end
	return false
end

local function update_cut_fx(dt: number, px: number, py: number, pz: number, heading_rad: number)
	if not CONFIG.hooks.use_cut_ptfx_fallback then
		return
	end
	local asset = CONFIG.hooks.cut_ptfx_asset_hash
	if not asset then
		return
	end
	if not state.cut_fx_asset_requested then
		local ok_req = pcall(vise.native.call, "STREAMING::REQUEST_NAMED_PTFX_ASSET", "u32->", asset)
		state.cut_fx_asset_requested = true

	end
	if state.cut_ptfx_started then
		return
	end
	state.cut_ptfx_elapsed += dt
	local ok_ld, loaded = pcall(vise.native.call, "STREAMING::HAS_NAMED_PTFX_ASSET_LOADED", "u32->b", asset)
	if (ok_ld and loaded == true) or state.cut_ptfx_elapsed >= 1.5 then
		local fx_x = px - math.sin(heading_rad) * 0.75
		local fx_y = py + math.cos(heading_rad) * 0.75
		local fx_z = pz + 0.15
		start_cut_ptfx_at(fx_x, fx_y, fx_z)
		if not state.cut_ptfx_started then
			-- Avoid spamming every frame if the effect call failed
			state.cut_ptfx_started = true
		end
	elseif state.cut_ptfx_elapsed - state.cut_ptfx_last_log >= 0.5 then
		state.cut_ptfx_last_log = state.cut_ptfx_elapsed
		pcall(vise.native.call, "STREAMING::REQUEST_NAMED_PTFX_ASSET", "u32->", asset)

	end
end

local function start_cut_scenario(ped: any)
	if not CONFIG.hooks.use_cut_scenario or not CONFIG.hooks.cut_scenario_hash then
		return
	end
	if not ped or not vise.native.handle_valid(ped) then
		return
	end
	local sh = CONFIG.hooks.cut_scenario_hash
	local ok, err = pcall(
		vise.native.call,
		"TASK::TASK_START_SCENARIO_IN_PLACE_HASH",
		"h,u32,i32,b,i32,f32,b->",
		ped,
		sh,
		-1,
		false,
		0,
		-1.0,
		false
	)
	state.cut_anim_started = ok == true

end

local function stop_cut_scenario(ped: any)
	if state.cut_anim_started and ped and vise.native.handle_valid(ped) then
		pcall(vise.native.call, "TASK::CLEAR_PED_TASKS", "h,b,b->", ped, true, false)
	end
	state.cut_anim_started = false
end

local function clear_drill_prop()
	stop_cut_ptfx()
	delete_prop(state.drill_entity, true)
	state.drill_entity = nil
end

local function clear_vault_prompt()
	if state.vault_prompt then
		Prompt.remove(state.vault_prompt)
		state.vault_prompt = nil
	end
	state.vault_prompt_site_id = nil
	state.vault_prompt_exists_poll = 0.0
end

local function get_cached_door_info(site_id: string?, x: number, y: number, z: number, radius: number): (any, boolean, number, number)
	if site_id then
		local cached = state.cached_door_ids[site_id]
		if is_nonzero_id(cached) then
			local ok_i, found_i, _flags, open_ratio, target_ratio =
				pcall(vise.native.call, "VISE::_DOOR_GET_INFO", "u64->b,u32,f32,f32", cached)
			if ok_i and found_i then
				return cached, true, open_ratio or 0.0, target_ratio or 0.0
			end
			state.cached_door_ids[site_id] = nil
		end
	end
	if site_id then
		local retry_at = state.door_find_retry_at[site_id]
		if type(retry_at) == "number" and state.elapsed_sec < retry_at then
			return nil, false, 0.0, 0.0
		end
	end
	local ok, id = pcall(vise.native.call, "VISE::_DOOR_FIND_NEAREST", "f32,f32,f32,f32->u64", x, y, z, radius)
	if not ok or not is_nonzero_id(id) then
		if site_id then
			state.door_find_retry_at[site_id] = state.elapsed_sec + 5.0
		end
		return nil, false, 0.0, 0.0
	end
	if site_id then
		state.cached_door_ids[site_id] = id
		state.door_find_retry_at[site_id] = nil
	end
	local ok_i, found_i, _flags, open_ratio, target_ratio =
		pcall(vise.native.call, "VISE::_DOOR_GET_INFO", "u64->b,u32,f32,f32", id)
	if ok_i and found_i then
		return id, true, open_ratio or 0.0, target_ratio or 0.0
	end
	return id, false, 0.0, 0.0
end

local function is_any_door_open_near(x: number, y: number, z: number, radius: number, site_id: string?): boolean
	if not CONFIG.respect_vanilla_open_vault then
		return false
	end
	local _id, found_i, open_ratio, target_ratio = get_cached_door_info(site_id, x, y, z, radius)
	if found_i then
		local thr = CONFIG.vanilla_open_threshold
		if open_ratio > thr or target_ratio > thr then
			return true
		end
	end
	return false
end

local function update_vault_prompt(site, dist: number, px: number, py: number, pz: number)
	local max_dist = (state.vault_prompt ~= nil) and 17.0 or 15.0
	if not site or dist > max_dist then
		clear_vault_prompt()
		return
	end
	local cd = is_on_cooldown(site.id)
	if cd then
		clear_vault_prompt()
		return
	end
	local now = state.elapsed_sec
	local held_this_site = false
	if #state.held_open_doors > 0 then
		local cid = state.cached_door_ids[site.id]
		if cid then
			for _, hid in ipairs(state.held_open_doors) do
				if hid == cid then
					held_this_site = true
					break
				end
			end
		end
	end
	if held_this_site then
		state.vault_prompt_door_open_site_id = site.id
		state.vault_prompt_door_open = true
	elseif state.vault_prompt_door_open_site_id ~= site.id or (now - state.vault_prompt_door_open_poll) >= 2.5 then
		state.vault_prompt_door_open_site_id = site.id
		state.vault_prompt_door_open_poll = now
		state.vault_prompt_door_open = is_any_door_open_near(site.x, site.y, site.z, 3.5, site.id)
	end
	if state.vault_prompt_door_open then
		clear_vault_prompt()
		return
	end
	-- Snap prompt to the exact center of the outer vault door leaf (not the left/right hinge pivot)
	local tx, ty, tz = site.x, site.y, site.z + 1.1
	local key = site.id
	local kdp = CONFIG.models.known_door_prompt_pos and CONFIG.models.known_door_prompt_pos[site.id]
	if kdp then
		tx, ty, tz = kdp.x, kdp.y, kdp.z
		key = site.id .. "_center"
	else
		local ok_n, nid = pcall(vise.native.call, "VISE::_DOOR_FIND_NEAREST", "f32,f32,f32,f32->u64", site.x, site.y, site.z, 3.0)
		if ok_n and is_nonzero_id(nid) then
			local ok_p, found_p, dx, dy, dz = pcall(vise.native.call, "VISE::_DOOR_GET_POS", "u64->b,v3", nid)
			if ok_p and found_p and type(dx) == "number" then
				tx, ty, tz = dx, dy, dz + 1.1
				key = nid
			end
		end
	end
	if state.vault_prompt_site_id == key and state.vault_prompt then
		if (now - state.vault_prompt_exists_poll) < 0.5 then
			return
		end
		state.vault_prompt_exists_poll = now
		if Prompt.exists(state.vault_prompt) then
			return
		end
		-- Prompt disappeared (e.g. script transition or temporary control loss); back off before recreating
		clear_vault_prompt()
		state.vault_prompt_retry_at = now + 1.0
		return
	end
	if now < state.vault_prompt_retry_at then
		return
	end
	clear_vault_prompt()
	local pid, perr = Prompt.at(tx, ty, tz, get_prompt_text("drill_vault"))
	if pid then
		state.vault_prompt = pid
		state.vault_prompt_site_id = key
		state.vault_prompt_exists_poll = now
		state.vault_prompt_retry_at = now + 1.0
		local pd = dist3(px, py, pz, tx, ty, tz)

	else
		state.vault_prompt_retry_at = now + 1.5

	end
end

local function clear_loot_props()
	for _, item in ipairs(state.loot_items) do
		if item.prompt then
			Prompt.remove(item.prompt)
			item.prompt = nil
		end
		if item.entity then
			delete_prop(item.entity, false)
			item.entity = nil
		end
		if item.extra_entities then
			for _, eh in ipairs(item.extra_entities) do
				delete_prop(eh, false)
			end
			item.extra_entities = nil
		end
	end
	state.loot_items = {}
end

local function unlock_and_open_doors_near(x: number, y: number, z: number, radius: number, site_id: string?): number
	local matched = {}
	local nearest_id = nil
	if site_id then
		local cid, found_i = get_cached_door_info(site_id, x, y, z, radius)
		if found_i and is_nonzero_id(cid) then
			nearest_id = cid
		end
	end
	if not nearest_id then
		local ok_n, nid = pcall(vise.native.call, "VISE::_DOOR_FIND_NEAREST", "f32,f32,f32,f32->u64", x, y, z, radius)
		if ok_n and is_nonzero_id(nid) then
			nearest_id = nid
		end
	end
	if nearest_id then
		table.insert(matched, nearest_id)
	end
	state.held_open_doors = matched
	state.held_open_locked = {}
	state.held_open_origin = (#matched > 0) and { x = x, y = y, z = z } or nil
	state.last_door_hold_poll = 0.0
	for _, id in ipairs(matched) do
		pcall(vise.native.call, "OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 0, 0)
	end
	if #matched > 0 then
		vise.timer.after(200, function()
			for _, id in ipairs(matched) do
				pcall(vise.native.call, "OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", id, 1.0, false, 2)
			end

		end)
	end
	return #matched
end

local function clear_held_open_doors()
	state.held_open_doors = {}
	state.held_open_locked = {}
	state.held_open_origin = nil
end

local function maintain_held_open_doors(now: number, has_pos: boolean, px: number, py: number, pz: number)
	if #state.held_open_doors == 0 then
		return
	end
	local all_locked = true
	for _, id in ipairs(state.held_open_doors) do
		if not state.held_open_locked[id] then
			all_locked = false
			break
		end
	end
	-- Poll every 0.5s while swinging open, then back off to 3.0s once locked wide open to avoid _DOOR_GET_INFO hitches
	local poll_interval = all_locked and 3.0 or 0.5
	if now - state.last_door_hold_poll < poll_interval then
		return
	end
	state.last_door_hold_poll = now
	-- Stop polling once the player has left the vault area (e.g. after escaping)
	if has_pos and state.held_open_origin and dist3(px, py, pz, state.held_open_origin.x, state.held_open_origin.y, state.held_open_origin.z) > 45.0 then
		clear_held_open_doors()
		return
	end
	for _, id in ipairs(state.held_open_doors) do
		local ok_i, found_i, _flags, open_ratio =
			pcall(vise.native.call, "VISE::_DOOR_GET_INFO", "u64->b,u32,f32,f32", id)
		if ok_i and found_i and type(open_ratio) == "number" then
			if open_ratio >= 0.85 then
				if not state.held_open_locked[id] then
					pcall(vise.native.call, "OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 1, 0)
					state.held_open_locked[id] = true

				end
			elseif (not state.held_open_locked[id]) or open_ratio < 0.70 then
				-- Door hasn't reached full open or swung back noticeably -> unlock, drive open, and re-lock once wide open
				state.held_open_locked[id] = nil
				pcall(vise.native.call, "OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", id, true, 1, 0, 0)
				pcall(vise.native.call, "OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", id, 1.0, false, 2)
			end
		elseif not state.held_open_locked[id] then
			pcall(vise.native.call, "OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", id, 1.0, false, 2)
		end
	end
end

local function trigger_alarm_and_wanted(ped: any, site)
	if ped then
		-- Target build: wanted natives use ped handle ABI (not player index)
		local ok_w = pcall(vise.native.call, "PLAYER::SET_PLAYER_WANTED_LEVEL", "h,i32,b->", ped, site.wanted_level, false)

	end
	-- Try original robbery-site alarm native (verified ABI: v3,f32,i32,i32->u32 and u32,h->)
	if CONFIG.hooks.use_native_robbery_site_alarm and vise.native.resolve("SCRIPT::_TRIGGER_ROBBERY_SITE_ALARM") ~= nil then
		local ok_site, site_handle = pcall(
			vise.native.call,
			"SCRIPT::_GET_NEAREST_ROBBERY_SITE",
			"v3,f32,i32,i32->u32",
			site.x,
			site.y,
			site.z,
			25.0,
			0,
			0
		)
		if ok_site and type(site_handle) == "number" and site_handle ~= 0 then
			local ok_alarm = pcall(vise.native.call, "SCRIPT::_TRIGGER_ROBBERY_SITE_ALARM", "u32,h->", site_handle, ped)
		end
	end
	-- Optional explicit soundbank hook if custom sound/set configured
	if CONFIG.hooks.alarm_sound_name and CONFIG.hooks.alarm_sound_set then
		pcall(
			vise.native.call,
			"AUDIO::_AUDIO_SOUNDBANK_SOUND_PLAY",
			"i32,str,str,b->",
			-1,
			CONFIG.hooks.alarm_sound_name,
			CONFIG.hooks.alarm_sound_set,
			true
		)
	end
end

local function find_existing_trolley_near(x: number, y: number, z: number, radius: number): (boolean, number, number, number, string?)
	local models = CONFIG.models.existing_trolley_models
	if not models then
		return false, 0, 0, 0, nil
	end
	for _, mname in ipairs(models) do
		local mhash = vise.mm3_64(mname)
		local ok, obj = pcall(
			vise.native.call,
			"OBJECT::GET_CLOSEST_OBJECT_OF_TYPE",
			"v3,f32,u64,b,b,b->h",
			x,
			y,
			z,
			radius,
			mhash,
			false,
			false,
			false
		)
		if ok and obj and vise.native.handle_valid(obj) then
			local ok_p, tx, ty, tz = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", obj, true)
			if ok_p and type(tx) == "number" then

				return true, tx, ty, tz, mname
			end
		end
	end
	return false, 0, 0, 0, nil
end

local function spawn_vault_loot(site, heading_rad: number)
	clear_loot_props()
	local is_jewelry = (site.kind == "jewelry")
	local model_name = is_jewelry and CONFIG.models.jewelry_loot or CONFIG.models.bank_loot
	local label = is_jewelry and "Stolen Jewelry" or "Marked Cash"
	local n = CONFIG.loot_spots_per_site
	local per_value = math.floor(site.base_payout / n)

	-- For banks, try placing cash directly on top of the existing empty trolley (no new trolley spawned)
	local found_trolley, tx, ty, tz = false, 0, 0, 0
	if not is_jewelry then
		local kt = CONFIG.models.known_trolley_pos and CONFIG.models.known_trolley_pos[site.id]
		if kt then
			found_trolley, tx, ty, tz = true, kt.x, kt.y, kt.z

		else
			found_trolley, tx, ty, tz = find_existing_trolley_near(site.x, site.y, site.z, 7.0)
		end
	end

	if found_trolley then
		n = 1
		per_value = site.base_payout
		local top_z = tz + (CONFIG.models.existing_trolley_top_z or 0.88)
		table.insert(state.loot_items, {
			x = tx,
			y = ty,
			z = top_z,
			entity = nil,
			extra_entities = {},
			is_bank = true,
			on_trolley = true,
			prompt = nil,
			collected = false,
			value = per_value,
			label = label,
		})
		queue_object_spawn("loot", model_name, tx, ty, top_z, 1)

		return
	end

	-- Fallback: place loot spots slightly behind/beside the vault entrance
	local fwd_x = -math.sin(heading_rad)
	local fwd_y = math.cos(heading_rad)
	local right_x = math.cos(heading_rad)
	local right_y = math.sin(heading_rad)

	for i = 1, n do
		local lat = (i - (n + 1) * 0.5) * 1.15
		local lx = site.x + fwd_x * 2.2 + right_x * lat
		local ly = site.y + fwd_y * 2.2 + right_y * lat
		local lz = site.z + 0.05
		local item_idx = i
		table.insert(state.loot_items, {
			x = lx,
			y = ly,
			z = lz,
			entity = nil,
			extra_entities = {},
			is_bank = not is_jewelry,
			on_trolley = false,
			prompt = nil,
			collected = false,
			value = per_value,
			label = label,
		})
		-- Stagger spawns by 200ms each to avoid a single-frame streaming hitch
		if i == 1 then
			queue_object_spawn("loot", model_name, lx, ly, lz, item_idx)
		else
			vise.timer.after((i - 1) * 200, function()
				if state.phase == STATE_LOOTING then
					queue_object_spawn("loot", model_name, lx, ly, lz, item_idx)
				end
			end)
		end
	end

end

local function reset_robbery(reason: string)
	clear_drill_prop()
	clear_loot_props()
	clear_vault_prompt()
	if not string.find(reason, "ESCAPED", 1, true) then
		clear_held_open_doors()
	end
	state.phase = STATE_HAS_DRILL
	state.active_site = nil
	state.drill_progress = 0.0
	state.drill_heat = 0.0
	state.overheat_timer = 0.0
	state.total_collected = 0
	state.alarm_pending = false
	state.alarm_site = nil
	state.status = reason

end

local function find_nearest_site(px: number, py: number, pz: number)
	local best = nil
	local best_d2 = 999999999999.0
	for _, s in ipairs(VAULT_SITES) do
		local dx = px - s.x
		local dy = py - s.y
		local dz = pz - s.z
		local d2 = dx * dx + dy * dy + dz * dz
		if d2 < best_d2 then
			best_d2 = d2
			best = s
		end
	end
	return best, math.sqrt(best_d2)
end

local native_mg = {
	id = 0,
	ent = nil :: any,
	req = 0,
	ready = false,
	last_prog = -1.0,
	base_prog = -1.0,
	heading_deg = 0.0,
}

local function clear_native_minigame()
	if native_mg.id ~= 0 then
		pcall(vise.native.call, "PLAYER::_UNREGISTER_STANDALONE_INTERACTION", "i32->", native_mg.id)
		native_mg.id = 0
	end
	if native_mg.req ~= 0 then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", native_mg.req)
		native_mg.req = 0
	end
	if native_mg.ent and vise.native.handle_valid(native_mg.ent) then
		local ent = native_mg.ent
		native_mg.ent = nil
		pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", ent, false, false)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_COLLISION", "h,b,b->", ent, false, false)
		delete_prop(ent, false)
	else
		native_mg.ent = nil
	end
	native_mg.ready = false
	native_mg.last_prog = -1.0
	native_mg.base_prog = -1.0
end

local function start_native_minigame(site: any, px: number, py: number, pz: number, heading_rad: number)
	clear_native_minigame()
	-- Align minigame (R) icon with the exact [F] DRILL VAULT doorway center, nudged 0.22m toward player so door collision doesn't occlude LOS
	local dx, dy, dz = site.x, site.y, site.z + 1.15
	local kdp = CONFIG.models.known_door_prompt_pos and CONFIG.models.known_door_prompt_pos[site.id]
	if kdp then
		dx, dy, dz = kdp.x, kdp.y, kdp.z
	end
	local vx, vy = px - dx, py - dy
	local dlen = math.sqrt(vx * vx + vy * vy)
	local tx, ty, tz = dx, dy, dz + 0.30
	if dlen > 0.05 then
		local nudge = math.max(0.22, math.min(0.42, dlen - 0.55))
		tx = dx + (vx / dlen) * nudge
		ty = dy + (vy / dlen) * nudge
	end
	native_mg.heading_deg = (math.deg(heading_rad) + 180.0) % 360.0
	local anchor_model = CONFIG.minigame.native_anchor_model or "0xA8FDF57D9C40EC8C"
	local ok_c, req = pcall(vise.native.call, "VISE::_CREATE_OBJECT_TRACKED", "u64,v3,b->u32", anchor_model, tx, ty, tz, true)
	if ok_c and type(req) == "number" and req ~= 0 then
		native_mg.req = req
	end
end

local function tick_native_minigame(): boolean
	if native_mg.req ~= 0 then
		local ok_r, st, ent = pcall(vise.native.call, "VISE::_CREATE_RESULT", "u32->i32,h", native_mg.req)
		if ok_r and st == 2 and ent and vise.native.handle_valid(ent) then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", native_mg.req)
			native_mg.req = 0
			native_mg.ent = ent
			pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ent, true)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ent, true)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", ent, 0, false)
			local mg_hash = CONFIG.minigame.native_minigame_hash or 0xC52AEB1E
			local ok_reg, id = pcall(
				vise.native.call,
				"PLAYER::_REGISTER_STANDALONE_INTERACTION",
				"u32,v3,h,v3,b,b,i32,b->i32",
				mg_hash,
				0.0,
				0.0,
				0.0,
				ent,
				0.0,
				0.0,
				-0.30,
				true,
				false,
				0,
				false
			)
			if ok_reg and type(id) == "number" and id ~= 0 then
				native_mg.id = id
				pcall(vise.native.call, "PLAYER::_REQUEST_INTERACTION_PRIORITY", "i32,u32->", id, 0x904757EF)
				for _, fl in ipairs({ 0xF9B887A1, 0x832C49A4, 0xA2A940D6, 0xC489216E, 0x22BF81F1 }) do
					pcall(vise.native.call, "PLAYER::_ADD_INTERACTION_OPTION_FLAG", "i32,u32->", id, fl)
				end
				pcall(vise.native.call, "PLAYER::_GRANT_INTERACTION", "i32->", id)
				native_mg.ready = true

			else

				clear_native_minigame()
				return false
			end
		elseif ok_r and st ~= 0 and st ~= 1 then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", native_mg.req)
			native_mg.req = 0
			return false
		end
		return true
	end

	if native_mg.id ~= 0 then
		local ok_p, prog = pcall(vise.native.call, "PLAYER::_GET_MINIGAME_INTERACTION_PROGRESS", "i32->f32", native_mg.id)
		local ok_done, done = pcall(vise.native.call, "PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED", "i32->b", native_mg.id)
		if ok_p and type(prog) == "number" and prog >= 0 then
			if native_mg.base_prog < 0 or prog < native_mg.base_prog then
				native_mg.base_prog = prog
			end
			local span = 1.0 - native_mg.base_prog
			local norm = (span > 0.05) and math.clamp((prog - native_mg.base_prog) / span, 0.0, 1.0) or prog
			state.drill_progress = norm
			if math.abs(prog - native_mg.last_prog) > 0.05 then
				native_mg.last_prog = prog

			end
		end
		if (ok_done and done) or (ok_p and type(prog) == "number" and prog >= 0.99) then
			state.drill_progress = 1.0
			clear_native_minigame()
		end
		return true
	end
	return false
end

local queue_native_trolley_fill: (site: any, kt: any, heading_rad: number, only_if_looted: boolean) -> ()
local queue_spawned_native_trolley: (site: any, stp: any, heading_rad: number) -> ()

-- Native blowtorch cutting minigame via an aligned invisible shipping container (prop_am_con_container_02a)
local container_mg = {
	req = 0,
	ent = nil :: any,
	dx = 0.0,
	dy = 0.0,
	dz = 0.0,
	cx = 0.0,
	cy = 0.0,
	cz = 0.0,
	in_x = 0.0,
	in_y = 0.0,
	depth = 1.15,
	z_off = -0.45,
	side_off = -0.35,
	scale = 0.40,
	alpha = 255,
	hdg_rad = 0.0,
	ready = false,
	started_cut = false,
	cut_done = false,
	cut_done_at = 0.0,
	last_poll = 0.0,
	last_en0 = nil :: any,
}

local function clear_container_minigame()
	if container_mg.req ~= 0 then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", container_mg.req)
		container_mg.req = 0
	end
	if container_mg.ent and vise.native.handle_valid(container_mg.ent) then
		local ent = container_mg.ent
		local old_x, old_y, old_z = container_mg.cx, container_mg.cy, container_mg.cz
		container_mg.ent = nil
		pcall(vise.native.call, "OBJECT::_FORCE_PROP_STATE", "h,u32->", ent, 0xBBD57BED)
		pcall(vise.native.call, "ENTITY::_REQUEST_ENTITY_PROP_STATE_UPDATE", "h,i32,i32,i32->", ent, 0, 0, 0)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", ent, false, false)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_COLLISION", "h,b,b->", ent, false, false)
		pcall(
			vise.native.call,
			"ENTITY::SET_ENTITY_COORDS_NO_OFFSET",
			"h,v3,b,b,b,f32->",
			ent,
			old_x,
			old_y,
			old_z - 50.0,
			false,
			false,
			false,
			0.0
		)
		delete_prop(ent, false)
	else
		container_mg.ent = nil
	end
	container_mg.ready = false
	container_mg.started_cut = false
	container_mg.cut_done = false
	container_mg.cut_done_at = 0.0
	container_mg.last_poll = 0.0
	container_mg.last_en0 = nil
end

local function start_container_minigame(site: any, px: number, py: number, pz: number, heading_rad: number)
	clear_container_minigame()
	local dx, dy, dz = site.x, site.y, site.z + 1.15
	local kdp = CONFIG.models.known_door_prompt_pos and CONFIG.models.known_door_prompt_pos[site.id]
	if kdp then
		dx, dy, dz = kdp.x, kdp.y, kdp.z
	end
	-- Use exact MLO portal inward normal when available so container doors sit strictly parallel to the vault door
	local in_x, in_y
	if kdp and type(kdp.in_x) == "number" and type(kdp.in_y) == "number" then
		in_x, in_y = kdp.in_x, kdp.in_y
	else
		local vx, vy = dx - px, dy - py
		local dlen = math.sqrt(vx * vx + vy * vy)
		if dlen > 0.15 then
			in_x, in_y = vx / dlen, vy / dlen
		else
			in_x, in_y = -math.sin(heading_rad), math.cos(heading_rad)
		end
	end
	local hdg_rad = math.atan2(-in_x, in_y)
	local depth = (kdp and type(kdp.depth) == "number") and kdp.depth or ((CONFIG.minigame and CONFIG.minigame.container_door_depth) or 1.15)
	local z_off = (kdp and type(kdp.z_off) == "number") and kdp.z_off or ((CONFIG.minigame and CONFIG.minigame.container_z_offset) or -0.45)
	local default_side = (kdp and kdp.door_side == "l")
		and ((CONFIG.minigame and CONFIG.minigame.container_side_offset_left) or -0.25)
		or ((CONFIG.minigame and CONFIG.minigame.container_side_offset_right) or 0.30)
	local side_off = (kdp and type(kdp.side_off) == "number") and kdp.side_off or default_side
	local scale = (CONFIG.minigame and CONFIG.minigame.container_scale) or 0.40
	container_mg.alpha = (CONFIG.minigame and CONFIG.minigame.container_alpha) or 0
	-- Right vector when facing into vault (in_x, in_y) is (in_y, -in_x)
	local right_x, right_y = in_y, -in_x
	local cx = dx + in_x * depth + right_x * side_off
	local cy = dy + in_y * depth + right_y * side_off
	local cz = dz + z_off
	container_mg.dx, container_mg.dy, container_mg.dz = dx, dy, dz
	container_mg.cx, container_mg.cy, container_mg.cz = cx, cy, cz
	container_mg.in_x, container_mg.in_y = in_x, in_y
	container_mg.depth = depth
	container_mg.z_off = z_off
	container_mg.side_off = side_off
	container_mg.scale = scale
	container_mg.hdg_rad = hdg_rad
	local model_hash = (CONFIG.minigame and CONFIG.minigame.container_model) or "0x30C4EDFF75B22870"
	local ok_c, req = pcall(vise.native.call, "VISE::_CREATE_OBJECT_TRACKED", "u64,v3,b->u32", model_hash, cx, cy, cz, true)
	if ok_c and type(req) == "number" and req ~= 0 then
		container_mg.req = req

	else

		start_native_minigame(site, px, py, pz, heading_rad)
	end
end

local function bind_container_to_ped_room(ent: any, ped: any)
	if not ent or not ped or not vise.native.handle_valid(ent) or not vise.native.handle_valid(ped) then
		return
	end
	local ok_i, int_id = pcall(vise.native.call, "INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
	local ok_r, room_key = pcall(vise.native.call, "INTERIOR::GET_ROOM_KEY_FROM_ENTITY", "h->u32", ped)
	if ok_i and ok_r and type(int_id) == "number" and int_id ~= 0 and type(room_key) == "number" and room_key ~= 0 then
		local ok_f = pcall(vise.native.call, "INTERIOR::FORCE_ROOM_FOR_ENTITY", "h,i32,u32->", ent, int_id, room_key)

	end
end

local function tick_container_minigame(now: number, ped: any): boolean
	if container_mg.req ~= 0 then
		local ok_r, st, ent = pcall(vise.native.call, "VISE::_CREATE_RESULT", "u32->i32,h", container_mg.req)
		if ok_r and st == 2 and ent and vise.native.handle_valid(ent) then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", container_mg.req)
			container_mg.req = 0
			container_mg.ent = ent
			local alpha = (CONFIG.minigame and CONFIG.minigame.container_alpha) or 0
			local scale = (CONFIG.minigame and CONFIG.minigame.container_scale) or 1.0
			local ok_sc = true
			if scale ~= 1.0 then
				ok_sc = pcall(vise.native.call, "OBJECT::_SET_OBJECT_SCALE", "h,f32->", ent, scale)
			end
			pcall(vise.native.call, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ent, container_mg.hdg_rad)
			pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ent, true)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ent, true)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", ent, true, false)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_ALPHA", "h,i32,b->", ent, alpha, false)
			if ped and vise.native.handle_valid(ped) then
				pcall(vise.native.call, "ENTITY::SET_ENTITY_NO_COLLISION_ENTITY", "h,h,b->", ent, ped, false)
				pcall(vise.native.call, "ENTITY::SET_ENTITY_NO_COLLISION_ENTITY", "h,h,b->", ped, ent, false)
			end
			-- Force vanilla 0-slot empty Prop State (0xBBD57BED) so the container never spawns random construction debris
			pcall(vise.native.call, "OBJECT::_FORCE_PROP_STATE", "h,u32->", ent, 0xBBD57BED)
			pcall(vise.native.call, "ENTITY::_REQUEST_ENTITY_PROP_STATE_UPDATE", "h,i32,i32,i32->", ent, 0, 0, 0)
			bind_container_to_ped_room(ent, ped)
			container_mg.ready = true
		elseif ok_r and st ~= 0 and st ~= 1 then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", container_mg.req)
			container_mg.req = 0
			return false
		end
		return true
	end

	if not container_mg.ent or not vise.native.handle_valid(container_mg.ent) then
		return false
	end

	if now - container_mg.last_poll < 0.05 then
		return true
	end
	container_mg.last_poll = now

	local ok_fl, fl = pcall(vise.native.call, "ENTITY::_IS_ENTITY_FULLY_LOOTED", "h->b", container_mg.ent)
	if ok_fl and fl and not container_mg.cut_done then
		container_mg.cut_done = true
		container_mg.cut_done_at = now
		state.drill_progress = 1.0
		clear_container_minigame()
		local ok_clr = false
		if ped and vise.native.handle_valid(ped) then
			ok_clr = pcall(vise.native.call, "TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, true)
		end

	end
	return true
end

local function update_drill_minigame(dt: number, ped: any, px: number, py: number, pz: number)
	local walked_away = state.active_site ~= nil and dist3(px, py, pz, state.active_site.x, state.active_site.y, state.active_site.z) > 18.0
	if walked_away or (CONFIG.key_abort and vise.input.just_pressed(CONFIG.key_abort)) then
		clear_container_minigame()
		clear_native_minigame()
		stop_cut_scenario(ped)
		clear_drill_prop()
		state.phase = STATE_HAS_DRILL
		state.active_site = nil
		state.drill_progress = 0.0
		state.drill_heat = 0.0
		state.overheat_timer = 0.0
		return
	end

	if container_mg.req ~= 0 or (container_mg.ent and vise.native.handle_valid(container_mg.ent)) then
		tick_container_minigame(state.elapsed_sec, ped)
	elseif CONFIG.minigame.use_native_minigame and (native_mg.req ~= 0 or native_mg.id ~= 0) then
		tick_native_minigame()
	else
		if CONFIG.hooks.use_cut_ptfx_fallback then
			update_cut_fx(dt, px, py, pz, get_player_heading(ped))
		end
		update_cut_audio()

		local mg = CONFIG.minigame
		if state.overheat_timer > 0 then
			state.overheat_timer = math.max(0, state.overheat_timer - dt)
			state.drill_heat = math.max(0, state.drill_heat - mg.cool_rate * 0.8 * dt)
			return
		end

		local holding = vise.input.is_down(CONFIG.key_interact)
		if holding then
			state.drill_progress = math.min(1.0, state.drill_progress + mg.progress_rate * dt)
			state.drill_heat = math.min(1.0, state.drill_heat + mg.heat_rate * dt)
			if state.drill_heat >= 1.0 then
				state.overheat_timer = mg.overheat_lock_sec
			end
		else
			state.drill_heat = math.max(0, state.drill_heat - mg.cool_rate * dt)
		end
	end

	if state.drill_progress >= 1.0 and state.active_site then
		local site = state.active_site
		clear_container_minigame()
		clear_native_minigame()
		stop_cut_scenario(ped)
		clear_drill_prop()
		if is_any_door_open_near(site.x, site.y, site.z, 2.5, site.id) then
			state.phase = STATE_HAS_DRILL
			state.active_site = nil
			state.drill_progress = 0.0
			state.drill_heat = 0.0

			return
		end
		local opened_cnt = unlock_and_open_doors_near(site.x, site.y, site.z, CONFIG.door_unlock_radius, site.id)
		if opened_cnt == 0 and dist3(px, py, pz, site.x, site.y, site.z) > 3.0 then
			unlock_and_open_doors_near(px, py, pz, 4.0)
		end
		local min_d = (CONFIG.hooks and CONFIG.hooks.alarm_delay_min_sec) or 10.0
		local max_d = (CONFIG.hooks and CONFIG.hooks.alarm_delay_max_sec) or 30.0
		if max_d > 0.0 then
			local delay = min_d + math.random() * math.max(0.0, max_d - min_d)
			state.alarm_pending = true
			state.alarm_fire_at = state.elapsed_sec + delay
			state.alarm_site = site

		else
			state.alarm_pending = false
			state.alarm_site = nil
			trigger_alarm_and_wanted(ped, site)
		end
		state.total_collected = 0
		local heading_rad = get_player_heading(ped)
		local kt = (site.kind == "bank") and CONFIG.models.known_trolley_pos and CONFIG.models.known_trolley_pos[site.id] or nil
		local stp = CONFIG.models.spawn_native_trolley_pos and CONFIG.models.spawn_native_trolley_pos[site.id] or nil
		local is_native_site = CONFIG.sites_with_native_loot and CONFIG.sites_with_native_loot[site.id]
		if kt and CONFIG.models.native_bank_trolley_states and #CONFIG.models.native_bank_trolley_states > 0 then
			-- Pin the silver trolley (prop_am_cart_medical_01a) and populate native [F] marked cash via Prop State.
			-- For confirmed vanilla-loot banks, only refill if already fully looted.
			state.loot_items = {}
			state.phase = STATE_ESCAPE
			queue_native_trolley_fill(site, kt, heading_rad, is_native_site == true)
		elseif stp and CONFIG.models.native_bank_trolley_states and #CONFIG.models.native_bank_trolley_states > 0 then
			-- Spawn a real silver trolley in the vault corner and populate native [F] marked cash via Prop State.
			state.loot_items = {}
			state.phase = STATE_ESCAPE
			queue_spawned_native_trolley(site, stp, heading_rad)
		elseif is_native_site then
			state.loot_items = {}
			state.phase = STATE_ESCAPE

		else
			spawn_vault_loot(site, heading_rad)
			state.phase = STATE_LOOTING
		end
	end
end

local function update_looting(px: number, py: number, pz: number, ped: any)
	local remaining = 0
	local near_item = nil
	local force_grab = false
	for _, item in ipairs(state.loot_items) do
		if not item.collected then
			remaining += 1
			if item.prompt and Prompt.pressed(item.prompt) then
				near_item = item
				force_grab = true
			elseif dist3(px, py, pz, item.x, item.y, item.z) <= CONFIG.loot_pickup_radius then
				near_item = item
			end
		end
	end

	if near_item and (force_grab or vise.input.just_pressed(CONFIG.key_interact)) then
		near_item.collected = true
		if near_item.prompt then
			Prompt.remove(near_item.prompt)
			near_item.prompt = nil
		end
		if near_item.entity and vise.native.handle_valid(near_item.entity) then
			local stuff_ent = near_item.entity
			near_item.entity = nil
			if ped then
				local ok_stuff = pcall(vise.native.call, "TASK::_STUFF_ROBBERY_ITEM_FROM_OBJECT", "h,h->", ped, stuff_ent)

			end
			-- Delay hiding the real robbery entity by 1.5s so the async stuff-into-bag task completes cleanly
			vise.timer.after(1500, function()
				delete_prop(stuff_ent, false)
			end)
		end
		if near_item.extra_entities then
			local extras = near_item.extra_entities
			near_item.extra_entities = nil
			vise.timer.after(400, function()
				for _, eh in ipairs(extras) do
					delete_prop(eh, false)
				end
			end)
		end
		-- Cancel any still-pending loot/loot_deco spawns so nothing pops in after grabbing
		local idx_keep = 1
		while idx_keep <= #state.pending_spawns do
			local pe = state.pending_spawns[idx_keep]
			if pe.kind == "loot_deco" and state.loot_items[pe.loot_index] == near_item then
				release_spawn_req(pe.req_id)
				table.remove(state.pending_spawns, idx_keep)
			else
				idx_keep += 1
			end
		end
		state.total_collected += near_item.value
		remaining -= 1

	end

	if remaining == 0 then
		state.phase = STATE_ESCAPE
		return
	end

	if state.active_site and dist3(px, py, pz, state.active_site.x, state.active_site.y, state.active_site.z) >= CONFIG.escape_leave_radius then
		state.phase = STATE_ESCAPE
		return
	end
end

local function update_escape(now: number, ped: any)
	if state.alarm_pending then
		return
	end
	if ped and now - state.last_wanted_poll >= 0.5 then
		state.last_wanted_poll = now
		local ok, wl = pcall(vise.native.call, "PLAYER::GET_PLAYER_WANTED_LEVEL", "h->i32", ped)
		if ok and type(wl) == "number" then
			state.current_wanted = wl
		end
	end

	if state.current_wanted == 0 then
		local earned = state.total_collected
		if earned > 0 then
			if CONFIG.hooks.use_vise_bank_credit and vise.native.resolve("VISE::_BANK_CREDIT") ~= nil then
				local ok_cr = pcall(vise.native.call, "VISE::_BANK_CREDIT", "i64->i64", earned)

			end
			state.lifetime_earnings += earned
			save_earnings()
		end
		if state.active_site then
			state.cooldowns[state.active_site.id] = CONFIG.cooldown_seconds
			save_cooldowns()
		end
		reset_robbery(string.format("ESCAPED! Loot value: $%d (use fence/launder flow)", earned))
	end
end

local function init()
	load_persisted()
	if not vise.native.available() then
		state.status = "Offline stub (native bridge unavailable)"

		return
	end
	state.ready = true
	state.phase = STATE_HAS_DRILL
	state.status = string.format("Ready (%d vault sites) | Go to any vault door", #VAULT_SITES)

end

local native_trolley_job = {
	active = false,
	mode = "pin", -- "pin" | "spawn"
	pin_id = 0,
	req_id = 0,
	spawn_pos = nil :: any,
	site = nil :: any,
	heading_rad = 0.0,
	only_if_looted = false,
	tier = "medium",
	timer = 0.0,
}

local extra_trolley_job = {
	active = false,
	req_id = 0,
	spawn_pos = nil :: any,
	site = nil :: any,
	tier = "high",
	timer = 0.0,
}

local function get_game_clock_hour(): number?
	local ok, h = pcall(vise.native.call, "CLOCK::GET_CLOCK_HOURS", "->i32")
	if ok and type(h) == "number" and h >= 0 and h <= 23 then
		return math.floor(h)
	end
	return nil
end

local function hour_in_range(hour: number, start_h: number, end_h: number): boolean
	if start_h <= end_h then
		return hour >= start_h and hour <= end_h
	end
	return hour >= start_h or hour <= end_h
end

local function pick_weighted_tier(weights: any, allow_empty: boolean, allow_double: boolean): string
	local candidates = {
		{ name = "empty", w = allow_empty and (tonumber(weights.empty) or 0) or 0 },
		{ name = "sparse", w = tonumber(weights.sparse) or 0 },
		{ name = "low", w = tonumber(weights.low) or 0 },
		{ name = "medium", w = tonumber(weights.medium) or 0 },
		{ name = "high", w = tonumber(weights.high) or 0 },
		{ name = "jackpot", w = allow_double and (tonumber(weights.jackpot) or 0) or 0 },
	}
	local total = 0
	for _, c in ipairs(candidates) do
		if c.w > 0 then
			total += c.w
		end
	end
	if total <= 0 then
		return "medium"
	end
	local roll = math.random() * total
	local acc = 0
	for _, c in ipairs(candidates) do
		if c.w > 0 then
			acc += c.w
			if roll <= acc then
				return c.name
			end
		end
	end
	return "medium"
end

local function pick_loot_tier(site: any): (string, number?, number)
	local lv = CONFIG.models and CONFIG.models.loot_variation
	local rec_pct = get_vault_recovery_pct(site and site.id or nil)
	if type(lv) ~= "table" then
		return "medium", nil, rec_pct
	end
	local allow_empty = (lv.allow_empty == true)
	local can_double = (lv.allow_double_trolley == true) and site ~= nil and site.kind == "bank"
	local mode = lv.mode or "time_based"
	if mode == "fixed" then
		local t = lv.fixed_tier or "medium"
		if t == "empty" and not allow_empty then
			t = "low"
		elseif t == "jackpot" and not can_double then
			t = "high"
		end
		return t, nil, rec_pct
	end
	local weights = lv.random_weights or { low = 30, medium = 40, high = 30 }
	local hour = nil
	if mode == "time_based" and type(lv.time_schedule) == "table" then
		hour = get_game_clock_hour()
		if hour ~= nil then
			for _, band in ipairs(lv.time_schedule) do
				if type(band) == "table"
					and type(band.start_hour) == "number"
					and type(band.end_hour) == "number"
					and type(band.weights) == "table"
					and hour_in_range(hour, band.start_hour, band.end_hour)
				then
					weights = band.weights
					break
				end
			end
		end
	end
	-- Apply gradual post-robbery recovery cap when vault has not yet recovered to high_threshold
	local rec = get_recovery_cfg()
	if rec and rec.enabled == true and rec_pct < 1.0 then
		local sparse_thr = tonumber(rec.sparse_threshold) or 0.15
		local low_thr = tonumber(rec.low_threshold) or 0.45
		local med_thr = tonumber(rec.medium_threshold) or 0.70
		local high_thr = tonumber(rec.high_threshold) or 0.90
		if rec_pct < sparse_thr then
			if rec.allow_empty_when_fresh == true then
				return "empty", hour, rec_pct
			end
			return "sparse", hour, rec_pct
		elseif rec_pct < low_thr then
			return "sparse", hour, rec_pct
		elseif rec_pct < med_thr then
			return "low", hour, rec_pct
		elseif rec_pct < high_thr then
			local capped = {
				empty = weights.empty,
				sparse = weights.sparse,
				low = weights.low,
				medium = weights.medium,
				high = 0,
				jackpot = 0,
			}
			return pick_weighted_tier(capped, allow_empty, false), hour, rec_pct
		end
	end
	return pick_weighted_tier(weights, allow_empty, can_double), hour, rec_pct
end

local function pick_native_trolley_state(tier: string?, site_id: string?): number
	local lv = CONFIG.models and CONFIG.models.loot_variation
	local pool = CONFIG.models.native_bank_trolley_states
	if type(lv) == "table" then
		if tier == "empty" then
			return lv.empty_state or 0xBBD57BED
		end
		local lookup = (tier == "jackpot") and "high" or (tier or "medium")
		local tpool = lv.tiers and lv.tiers[lookup]
		if type(tpool) == "table" and #tpool > 0 then
			pool = tpool
		end
	end
	local last_sh = site_id and state.last_trolley_state_by_site[site_id] or nil
	if #pool > 1 and last_sh ~= nil then
		local filtered = {}
		for _, h in ipairs(pool) do
			if h ~= last_sh then
				table.insert(filtered, h)
			end
		end
		if #filtered > 0 then
			pool = filtered
		end
	end
	local chosen = pool[math.random(1, #pool)]
	if site_id then
		state.last_trolley_state_by_site[site_id] = chosen
	end
	return chosen
end

local function apply_native_trolley_prop_state(cart_h: any, site_name: string, tier: string?, site_id: string?)
	local sh = pick_native_trolley_state(tier, site_id)
	local ok_cl = pcall(vise.native.call, "OBJECT::_CLEAR_PROP_STATE", "h->", cart_h)
	local ok_fs = pcall(vise.native.call, "OBJECT::_FORCE_PROP_STATE", "h,u32->", cart_h, sh)
	local ok_up = pcall(vise.native.call, "ENTITY::_REQUEST_ENTITY_PROP_STATE_UPDATE", "h,i32,i32,i32->", cart_h, 0, 0, 0)

end

local function hide_extra_trolley_for_site(site_id: string)
	local existing = state.spawned_extra_trolleys[site_id]
	if existing and vise.native.handle_valid(existing) then
		local lv = CONFIG.models and CONFIG.models.loot_variation
		local empty_sh = (type(lv) == "table" and lv.empty_state) or 0xBBD57BED
		pcall(vise.native.call, "OBJECT::_FORCE_PROP_STATE", "h,u32->", existing, empty_sh)
		pcall(vise.native.call, "ENTITY::_REQUEST_ENTITY_PROP_STATE_UPDATE", "h,i32,i32,i32->", existing, 0, 0, 0)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", existing, false, false)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_COLLISION", "h,b,b->", existing, false, false)
		local ok_c, ex, ey, ez = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", existing, true)
		if ok_c and type(ex) == "number" and ez > -30.0 then
			pcall(vise.native.call, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", existing, ex, ey, ez - 50.0, false, false, false, 0.0)
		end
	end
end

local function compute_extra_trolley_pos(site: any, kt: any)
	local custom = CONFIG.models.extra_trolley_pos and CONFIG.models.extra_trolley_pos[site.id]
	if custom then
		return {
			x = custom.x,
			y = custom.y,
			z = custom.z or kt.z,
			hdg = custom.hdg or 0.0,
		}
	end
	local lv = CONFIG.models and CONFIG.models.loot_variation
	local offset = (type(lv) == "table" and tonumber(lv.double_trolley_offset)) or 1.05
	local kdp = CONFIG.models.known_door_prompt_pos and CONFIG.models.known_door_prompt_pos[site.id]
	if kdp and type(kdp.in_x) == "number" and type(kdp.in_y) == "number" then
		local vx, vy = kt.x - kdp.x, kt.y - kdp.y
		local inward = vx * kdp.in_x + vy * kdp.in_y
		local hdg = math.atan2(-kdp.in_x, kdp.in_y)
		if inward < 2.0 then
			-- Shallow-entry vaults (e.g. tw5_07, tw7_12): place 2nd trolley flush against the far back wall so the entrance stays wide open
			return {
				x = kdp.x + kdp.in_x * 3.40,
				y = kdp.y + kdp.in_y * 3.40,
				z = kt.z,
				hdg = hdg,
			}
		end
		-- Standard deep-corner vaults: shift toward the vault centerline (opposite the main trolley's side wall)
		local rx, ry = kdp.in_y, -kdp.in_x
		local lat = vx * rx + vy * ry
		local dir = (lat >= 0) and -1.0 or 1.0
		return {
			x = kt.x + rx * dir * offset,
			y = kt.y + ry * dir * offset,
			z = kt.z,
			hdg = hdg,
		}
	end
	return { x = kt.x + offset, y = kt.y, z = kt.z, hdg = 0.0 }
end

local function queue_extra_native_trolley(site: any, kt: any)
	local pos = compute_extra_trolley_pos(site, kt)
	local existing = state.spawned_extra_trolleys[site.id]
	if existing and vise.native.handle_valid(existing) then
		pcall(vise.native.call, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", existing, pos.x, pos.y, pos.z, false, false, false, 0.0)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_HEADING", "h,f32->", existing, pos.hdg or 0.0)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_VISIBLE", "h,b,b->", existing, true, false)
		pcall(vise.native.call, "ENTITY::SET_ENTITY_COLLISION", "h,b,b->", existing, true, false)
		apply_native_trolley_prop_state(existing, site.name .. " [2nd]", "high")
		return
	end
	if extra_trolley_job.req_id ~= 0 then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", extra_trolley_job.req_id)
		extra_trolley_job.req_id = 0
	end
	local guid = CONFIG.models.trolley_map_guid or "0x084638FBEBC5B0B0"
	local ok_c, req = pcall(vise.native.call, "VISE::_CREATE_OBJECT_TRACKED", "u64,v3,b->u32", guid, pos.x, pos.y, pos.z, true)
	if ok_c and type(req) == "number" and req ~= 0 then
		extra_trolley_job.active = true
		extra_trolley_job.req_id = req
		extra_trolley_job.spawn_pos = pos
		extra_trolley_job.site = site
		extra_trolley_job.tier = "high"
		extra_trolley_job.timer = 0.0

	end
end

local function tick_extra_trolley_job(dt: number)
	if not extra_trolley_job.active then
		return
	end
	extra_trolley_job.timer += dt
	if extra_trolley_job.req_id == 0 then
		extra_trolley_job.active = false
		return
	end
	local ok_r, st, ent = pcall(vise.native.call, "VISE::_CREATE_RESULT", "u32->i32,h", extra_trolley_job.req_id)
	if ok_r and st == 2 and ent and vise.native.handle_valid(ent) then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", extra_trolley_job.req_id)
		local s = extra_trolley_job.site
		local sp = extra_trolley_job.spawn_pos
		local tier = extra_trolley_job.tier
		extra_trolley_job.active = false
		extra_trolley_job.req_id = 0
		extra_trolley_job.spawn_pos = nil
		extra_trolley_job.site = nil
		if sp then
			pcall(vise.native.call, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ent, sp.x, sp.y, sp.z, false, false, false, 0.0)
			pcall(vise.native.call, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ent, sp.hdg or 0.0)
		end
		pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ent, true)
		if s then
			state.spawned_extra_trolleys[s.id] = ent
		end
		apply_native_trolley_prop_state(ent, (s and s.name or "?") .. " [2nd]", tier)
	elseif (ok_r and st ~= 0 and st ~= 1) or extra_trolley_job.timer > 5.0 then
		pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", extra_trolley_job.req_id)
		extra_trolley_job.active = false
		extra_trolley_job.req_id = 0
		extra_trolley_job.spawn_pos = nil
		extra_trolley_job.site = nil

	end
end

queue_spawned_native_trolley = function(site: any, stp: any, heading_rad: number)
	local tier, hour, rec_pct = pick_loot_tier(site)

	mark_vault_robbed(site.id)
	local existing = state.spawned_trolleys[site.id]
	if existing and vise.native.handle_valid(existing) then
		apply_native_trolley_prop_state(existing, site.name, tier, site.id)
		return
	end
	local guid = CONFIG.models.trolley_map_guid or "0x084638FBEBC5B0B0"
	local ok_c, req = pcall(vise.native.call, "VISE::_CREATE_OBJECT_TRACKED", "u64,v3,b->u32", guid, stp.x, stp.y, stp.z, true)
	if ok_c and type(req) == "number" and req ~= 0 then
		native_trolley_job.active = true
		native_trolley_job.mode = "spawn"
		native_trolley_job.pin_id = 0
		native_trolley_job.req_id = req
		native_trolley_job.spawn_pos = stp
		native_trolley_job.site = site
		native_trolley_job.heading_rad = heading_rad
		native_trolley_job.only_if_looted = false
		native_trolley_job.tier = tier
		native_trolley_job.timer = 0.0

	else

		spawn_vault_loot(site, heading_rad)
		state.phase = STATE_LOOTING
	end
end

queue_native_trolley_fill = function(site: any, kt: any, heading_rad: number, only_if_looted: boolean)
	local tier, hour, rec_pct = pick_loot_tier(site)

	mark_vault_robbed(site.id)
	if tier == "jackpot" then
		queue_extra_native_trolley(site, kt)
	else
		hide_extra_trolley_for_site(site.id)
	end
	if native_trolley_job.pin_id ~= 0 then
		pcall(vise.native.call, "ENTITY::_UNPIN_MAP_ENTITY", "i32->", native_trolley_job.pin_id)
		native_trolley_job.pin_id = 0
	end
	local guid = CONFIG.models.trolley_map_guid or "0x084638FBEBC5B0B0"
	local ok_pin, pin_id = pcall(
		vise.native.call,
		"ENTITY::PIN_CLOSEST_MAP_ENTITY",
		"u64,v3,i32->i32",
		guid,
		kt.x,
		kt.y,
		kt.z,
		5
	)
	if ok_pin and type(pin_id) == "number" and pin_id ~= 0 then
		native_trolley_job.active = true
		native_trolley_job.mode = "pin"
		native_trolley_job.pin_id = pin_id
		native_trolley_job.req_id = 0
		native_trolley_job.spawn_pos = nil
		native_trolley_job.site = site
		native_trolley_job.heading_rad = heading_rad
		native_trolley_job.only_if_looted = only_if_looted
		native_trolley_job.tier = tier
		native_trolley_job.timer = 0.0

	else

		if not only_if_looted then
			spawn_vault_loot(site, heading_rad)
			state.phase = STATE_LOOTING
		end
	end
end

local function tick_native_trolley_job(dt: number)
	if not native_trolley_job.active then
		return
	end
	native_trolley_job.timer += dt

	if native_trolley_job.mode == "spawn" then
		if native_trolley_job.req_id == 0 then
			native_trolley_job.active = false
			return
		end
		local ok_r, st, ent = pcall(vise.native.call, "VISE::_CREATE_RESULT", "u32->i32,h", native_trolley_job.req_id)
		if ok_r and st == 2 and ent and vise.native.handle_valid(ent) then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", native_trolley_job.req_id)
			local s = native_trolley_job.site
			local stp = native_trolley_job.spawn_pos
			native_trolley_job.active = false
			native_trolley_job.req_id = 0
			native_trolley_job.spawn_pos = nil
			native_trolley_job.site = nil
			if stp then
				pcall(vise.native.call, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ent, stp.x, stp.y, stp.z, false, false, false, 0.0)
				pcall(vise.native.call, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ent, stp.hdg or 0.0)
			end
			pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ent, true)
			if s then
				state.spawned_trolleys[s.id] = ent
			end
			apply_native_trolley_prop_state(ent, s and s.name or "?", native_trolley_job.tier, s and s.id or nil)
		elseif (ok_r and st ~= 0 and st ~= 1) or native_trolley_job.timer > 5.0 then
			pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", native_trolley_job.req_id)
			local s = native_trolley_job.site
			local hdg = native_trolley_job.heading_rad
			native_trolley_job.active = false
			native_trolley_job.req_id = 0
			native_trolley_job.spawn_pos = nil
			native_trolley_job.site = nil

			if s then
				spawn_vault_loot(s, hdg)
				state.phase = STATE_LOOTING
			end
		end
		return
	end

	if native_trolley_job.pin_id == 0 then
		native_trolley_job.active = false
		return
	end
	local ok_isp, is_pinned = pcall(vise.native.call, "ENTITY::IS_MAP_ENTITY_PINNED", "i32->b", native_trolley_job.pin_id)
	if not (ok_isp and is_pinned) then
		if native_trolley_job.timer > 3.5 then
			local pid_to = native_trolley_job.pin_id
			local s = native_trolley_job.site
			local hdg = native_trolley_job.heading_rad
			local oif = native_trolley_job.only_if_looted
			native_trolley_job.active = false
			native_trolley_job.pin_id = 0
			native_trolley_job.site = nil
			pcall(vise.native.call, "ENTITY::_UNPIN_MAP_ENTITY", "i32->", pid_to)

			if s and not oif then
				spawn_vault_loot(s, hdg)
				state.phase = STATE_LOOTING
			end
		end
		return
	end

	local pid = native_trolley_job.pin_id
	local s = native_trolley_job.site
	local hdg = native_trolley_job.heading_rad
	local oif = native_trolley_job.only_if_looted
	native_trolley_job.active = false
	native_trolley_job.pin_id = 0
	native_trolley_job.site = nil

	local ok_get, cart_h = pcall(vise.native.call, "ENTITY::_GET_PINNED_MAP_ENTITY", "i32->h", pid)
	if not (ok_get and cart_h and vise.native.handle_valid(cart_h)) then
		pcall(vise.native.call, "ENTITY::_UNPIN_MAP_ENTITY", "i32->", pid)
		if s and not oif then
			spawn_vault_loot(s, hdg)
			state.phase = STATE_LOOTING
		end
		return
	end

	if oif then
		local ok_fl, fully_looted = pcall(vise.native.call, "ENTITY::_IS_ENTITY_FULLY_LOOTED", "h->b", cart_h)
		if ok_fl and not fully_looted then
			pcall(vise.native.call, "ENTITY::_UNPIN_MAP_ENTITY", "i32->", pid)

			return
		end
	end

	apply_native_trolley_prop_state(cart_h, s and s.name or "?", native_trolley_job.tier, s and s.id or nil)
	pcall(vise.native.call, "ENTITY::_UNPIN_MAP_ENTITY", "i32->", pid)
end

vise.on_tick(function(dt_seconds: number)
	local dt = math.min(0.1, math.max(0.0, type(dt_seconds) == "number" and dt_seconds or 0.016))
	state.elapsed_sec += dt
	local now = state.elapsed_sec
	tick_cooldowns(dt)

	if not state.ready then
		return
	end

	-- Accelerate vault recovery when in-game clock jumps forward (e.g. sleeping at a safehouse)
	if (now - state.last_clock_poll) >= 5.0 and next(state.vault_recovery) ~= nil then
		state.last_clock_poll = now
		local cur_h = get_game_clock_hour()
		if cur_h ~= nil then
			if state.last_clock_hour ~= nil and cur_h ~= state.last_clock_hour then
				local delta_h = (cur_h - state.last_clock_hour) % 24
				if delta_h >= 2 and delta_h <= 18 then
					local rec = get_recovery_cfg()
					local bonus = (rec and tonumber(rec.sleep_bonus_per_game_hour)) or 150
					if bonus > 0 then

						advance_all_vault_recovery(delta_h * bonus)
					end
				end
			end
			state.last_clock_hour = cur_h
		end
	end

	local abort_pressed = CONFIG.key_abort and vise.input.just_pressed(CONFIG.key_abort) and state.phase ~= STATE_DRILLING

	-- Low-power idle sleep: when roaming >50m away from all vaults with no active jobs, poll player coords at 4 Hz
	local idle_can_sleep = not abort_pressed
		and state.phase == STATE_HAS_DRILL
		and state.lang_resolved
		and state.vault_prompt == nil
		and state.nearest_site_dist > 50.0
		and #state.pending_spawns == 0
		and not native_trolley_job.active
		and not extra_trolley_job.active
		and #state.held_open_doors == 0
		and not state.alarm_pending
	if idle_can_sleep and (now - state.last_idle_pos_poll) < 0.25 then
		return
	end
	state.last_idle_pos_poll = now

	local ped, has_pos, px, py, pz = get_player()

	-- Detect UI language once per session / save reload (triggered when player ped handle changes)
	if ped and vise.native.handle_valid(ped) and (ped ~= state.last_lang_ped or not state.lang_resolved) and now >= state.lang_retry_at then
		if ped ~= state.last_lang_ped then
			state.cached_door_ids = {}
			state.door_find_retry_at = {}
		end
		local next_lang, ok_lang = resolve_prompt_language()
		if ok_lang then
			state.last_lang_ped = ped
			state.lang_resolved = true
			if next_lang ~= state.resolved_lang then
				state.resolved_lang = next_lang
				if state.vault_prompt and Prompt.exists(state.vault_prompt) then
					Prompt.set_text(state.vault_prompt, get_prompt_text("drill_vault"))
				end

			end
		else
			state.lang_retry_at = now + 5.0
		end
	end

	poll_pending_spawns(dt, ped)
	tick_native_trolley_job(dt)
	tick_extra_trolley_job(dt)
	maintain_held_open_doors(now, has_pos, px, py, pz)
	if state.alarm_pending and now >= state.alarm_fire_at then
		local a_site = state.alarm_site
		state.alarm_pending = false
		state.alarm_site = nil
		if a_site and ped then
			state.current_wanted = a_site.wanted_level or 3
			state.last_wanted_poll = now
			trigger_alarm_and_wanted(ped, a_site)
		end
	end

	if not has_pos then
		return
	end

	if abort_pressed then
		reset_robbery("Reset by user (P)")
		state.cooldowns = {}
		save_cooldowns()
		local cx, cy, cz, rad = px, py, pz, 4.0
		if state.nearest_site and state.nearest_site_dist <= 15.0 then
			cx, cy, cz, rad = state.nearest_site.x, state.nearest_site.y, state.nearest_site.z, 3.0
		end
		local ok_cd, cid = pcall(vise.native.call, "VISE::_DOOR_FIND_NEAREST", "f32,f32,f32,f32->u64", cx, cy, cz, rad)
		if ok_cd and is_nonzero_id(cid) then
			pcall(vise.native.call, "OBJECT::_REQUEST_SET_DOOR_FLAGS", "u64,b,i32,i32,i32->", cid, true, 1, 0, 0)
			pcall(vise.native.call, "OBJECT::_SET_DOOR_OPEN_RATIO", "u64,f32,b,i32->", cid, 0.0, true, 0)

		end
	end

	state.nearest_site, state.nearest_site_dist = find_nearest_site(px, py, pz)

	if state.phase == STATE_HAS_DRILL then
		local site = state.nearest_site
		update_vault_prompt(site, state.nearest_site_dist, px, py, pz)
		local v_prompt_pressed = false
		if state.vault_prompt and Prompt.pressed(state.vault_prompt) then
			v_prompt_pressed = true
		end
		if site and (v_prompt_pressed or state.nearest_site_dist <= CONFIG.vault_prompt_radius) then
			local cd = is_on_cooldown(site.id)
			if not cd then
				if v_prompt_pressed or vise.input.just_pressed(CONFIG.key_interact) then
					if is_any_door_open_near(site.x, site.y, site.z, 2.5, site.id) then

					else
						clear_vault_prompt()
						stop_cut_ptfx()
						state.active_site = site
						state.drill_progress = 0.0
						state.drill_heat = 0.0
						state.overheat_timer = 0.0
						state.phase = STATE_DRILLING
						local heading = get_player_heading(ped)
						local mg_mode = (CONFIG.minigame and CONFIG.minigame.mode) or (CONFIG.minigame.use_native_minigame and "native_tug" or "thermal_bar")
						if mg_mode == "container_cut" then
							start_container_minigame(site, px, py, pz, heading)

						elseif mg_mode == "native_tug" then
							start_native_minigame(site, px, py, pz, heading)

						else
							if CONFIG.hooks.use_cut_ptfx_fallback and CONFIG.hooks.cut_ptfx_asset_hash then
								pcall(vise.native.call, "STREAMING::REQUEST_NAMED_PTFX_ASSET", "u32->", CONFIG.hooks.cut_ptfx_asset_hash)
								state.cut_fx_asset_requested = true
							end
							start_cut_scenario(ped)

						end
					end
				end
			end
		end
	elseif state.phase == STATE_DRILLING then
		update_drill_minigame(dt, ped, px, py, pz)
	elseif state.phase == STATE_LOOTING then
		update_looting(px, py, pz, ped)
	elseif state.phase == STATE_ESCAPE then
		update_escape(now, ped)
	end
end)

if type(vise.on_unload) == "function" then
	pcall(vise.on_unload, function(reason: string)
		if state.recovery_dirty then
			save_vault_recovery()
		end
		if reason ~= "shutdown" then
			clear_container_minigame()
			clear_native_minigame()
			clear_drill_prop()
			clear_loot_props()
			clear_vault_prompt()
			if extra_trolley_job.req_id ~= 0 then
				pcall(vise.native.call, "VISE::_CREATE_RELEASE", "u32->b", extra_trolley_job.req_id)
				extra_trolley_job.req_id = 0
				extra_trolley_job.active = false
			end
			for site_id, _ in pairs(state.spawned_extra_trolleys) do
				hide_extra_trolley_for_site(site_id)
			end
			state.spawned_extra_trolleys = {}
		end
	end)
end

init()
