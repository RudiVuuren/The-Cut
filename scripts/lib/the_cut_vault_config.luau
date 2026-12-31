-- Configuration for Vault Heist (VISE Luau)
-- All models below were verified inside the target build's levels.rpf.

local CONFIG = {
	-- Verified prop model names & hashes from live target build
	models = {
		drill = "prop_am_tool_blowtorch_01a", -- verified live container-cutting blowtorch (alt: prop_am_ld_bank_drill_01a)
		bank_loot = "0xBD2A16E130122F21", -- REAL native bag-stuffable marked cash entity (passed to _STUFF_ROBBERY_ITEM_FROM_OBJECT)
		bank_loot_alt = "prop_am_com_cash_bundle_bagged_01b",
		bank_loot_cash_a = "prop_am_com_cash_bundle_bagged_01b", -- visible flush cash bundle left
		bank_loot_cash_b = "prop_am_com_cash_bundle_bagged_01b", -- visible flush cash bundle right
		existing_trolley_models = {
			"prop_am_cart_medical_01a",
			"prop_am_com_cash_trolley_01a",
			"prop_am_rob_vault_trolley_01a",
		},
		existing_trolley_top_z = 0.96,
		-- Exact world coords of existing silver trolley (prop_am_cart_medical_01a, guid=0x084638FBEBC5B0B0) across all 16 standard banks
		trolley_map_guid = "0x084638FBEBC5B0B0",
		-- 9 verified zero-clipping native bank-trolley Prop State hashes (43..67 slots, z=1.25 from unnamed_1beda000.pso)
		native_bank_trolley_states = {
			0x4A035959, -- 43 slots
			0x6C541DFA, -- 49 slots
			0x79A2B897, -- 46 slots
			0xF0583BDB, -- 64 slots
			0x8687E838, -- 67 slots
			0xED396306, -- 44 slots
			0xF622A4C6, -- 57 slots
			0x0FDFD840, -- 64 slots
			0xEF965018, -- 51 slots
		},
		-- Dynamic cash quantity variation (random or by in-game clock hour)
		-- Uses 100% native [F] marked cash Prop States (43..67 stacks per trolley)
		loot_variation = {
			-- "time_based": weights shift by in-game hour (falls back to "random" if clock native is unavailable)
			-- "random":     pure weighted random every heist
			-- "fixed":      always use fixed_tier below
			mode = "time_based",
			fixed_tier = "medium", -- "empty" | "low" | "medium" | "high"
			allow_empty = false, -- set true to allow 0-stack empty vault rolls
			allow_double_trolley = false, -- experimental/future: disabled by default; set true to allow "jackpot" 2nd trolley
			double_trolley_offset = 1.05, -- meters shifted toward vault center when double trolley is enabled
			empty_state = 0xBBD57BED, -- verified 0-slot empty Prop State
			tiers = {
				sparse = { 0x032FAAA9 }, -- verified zero-clipping ultra-low native bank trolley (3 small top stacks)
				low = { 0x4A035959, 0xED396306, 0x79A2B897 }, -- 43..46 stacks
				medium = { 0x6C541DFA, 0xEF965018, 0xF622A4C6 }, -- 49..57 stacks
				high = { 0xF0583BDB, 0x0FDFD840, 0x8687E838 }, -- 64..67 stacks
			},
			-- Fallback / "random" mode weights (relative integers)
			random_weights = {
				empty = 5,
				sparse = 15,
				low = 30,
				medium = 35,
				high = 20,
				jackpot = 0,
			},
			-- In-game hour schedule (0..23) for "time_based" mode
			time_schedule = {
				-- Late night / early morning (22:00 - 06:59): vaults mostly cleared after closing
				{ start_hour = 22, end_hour = 6, weights = { empty = 10, sparse = 35, low = 45, medium = 15, high = 5, jackpot = 0 } },
				-- Morning opening hours (07:00 - 11:59): cash gradually building up
				{ start_hour = 7, end_hour = 11, weights = { empty = 0, sparse = 10, low = 30, medium = 45, high = 15, jackpot = 0 } },
				-- Afternoon business rush (12:00 - 17:59): heavy deposits, well-stocked vaults
				{ start_hour = 12, end_hour = 17, weights = { empty = 0, sparse = 0, low = 10, medium = 35, high = 55, jackpot = 0 } },
				-- Evening pre-pickup peak (18:00 - 21:59): highest cash reserves of the day
				{ start_hour = 18, end_hour = 21, weights = { empty = 0, sparse = 0, low = 5, medium = 20, high = 75, jackpot = 0 } },
			},
			-- Gradual post-robbery recovery per vault (persisted in vise.storage across reloads/restarts)
			recovery = {
				enabled = true,
				full_recovery_seconds = 2880, -- 1 full in-game day (24 in-game hours = 48 real minutes)
				sleep_bonus_per_game_hour = 120, -- 1 in-game hour = 120s (24h jumped = 100% recovery)
				allow_empty_when_fresh = true, -- 0%..15% recovery rolls empty (0 stacks); set false to floor at "sparse"
				sparse_threshold = 0.15, -- 15%..45%: native ultra-low "sparse" (0x032FAAA9)
				low_threshold = 0.45, -- 45%..70%: native "low" (43..46 stacks)
				medium_threshold = 0.70, -- 70%..90%: capped at native "medium" (49..57 stacks)
				high_threshold = 0.90, -- >=90%: fully recovered, normal time_schedule applies
			},
		},
		known_trolley_pos = {
			["1389c9010_1"] = { x = -729.31, y = -155.99, z = 2.00 }, -- Fleeca Bank (dn20)
			["138b7b010_1"] = { x = -605.97, y = -296.15, z = 2.45 }, -- Lombank (dn27)
			["13f306010_1"] = { x = -951.80, y = -1089.10, z = 1.64 }, -- Fleeca Bank (ds09)
			["13f530010_1"] = { x = -1292.81, y = -1682.92, z = 2.98 }, -- Fleeca Bank (ds22)
			["13f59c010_1"] = { x = -1323.85, y = -1789.92, z = 3.01 }, -- Lombank (ds26)
			["16b450010_1"] = { x = 1515.25, y = 1827.61, z = 4.92 }, -- Fleeca Bank (nb23)
			["186564010_1"] = { x = 1761.92, y = 1309.61, z = 2.85 }, -- Lombank (sb47_1)
			["186596010_1"] = { x = 1786.06, y = 1170.48, z = 3.09 }, -- ShoreFront Bank (sb47_2)
			["18ac09010_1"] = { x = 1625.79, y = 43.60, z = 2.16 }, -- Lombank (sb31)
			["18ac87010_1"] = { x = 1703.27, y = 65.54, z = 2.36 }, -- Fleeca Bank (sb32)
			["19733b010_1"] = { x = -1368.35, y = 810.93, z = 3.66 }, -- ShoreFront Bank (sn36)
			["1a0ec8010_1"] = { x = -1744.77, y = -495.18, z = 3.71 }, -- Fleeca Bank (ss29)
			["1b3e5d010_1"] = { x = -6938.70, y = 292.31, z = 13.35 }, -- Bank (tw4_19)
			["1b6aa1010_1"] = { x = -1400.18, y = 2784.74, z = 9.82 }, -- Bank (tw5_07)
			["1ba85e010_1"] = { x = -5053.11, y = -3282.40, z = 2.24 }, -- ShoreFront Bank (tw7_12)
			["fa8a7010_1"] = { x = -371.14, y = 1612.00, z = 1.94 }, -- Lombank (int_bnk1b) #1
			["fa8a7010_2"] = { x = 1393.41, y = 372.64, z = 2.72 }, -- Lombank (int_bnk1b) #2
		},
		-- Vaults without a map-placed silver trolley: spawn a real prop_am_cart_medical_01a in the corner and populate native [F] marked cash
		spawn_native_trolley_pos = {
			["174cc7010_1"] = { x = -288.45, y = 2212.60, z = 2.11, hdg = 0.0 }, -- Jewelry Store (nm01b) back-left corner
		},
		-- Exact center, inward normal & hinge side ("l" = _1m1_l, "r" = _1m1_r) of all 18 vault doorways
		known_door_prompt_pos = {
			["1389c9010_1"] = { x = -725.88, y = -157.01, z = 3.15, in_x = -1.0000, in_y = 0.0000, door_side = "l" },
			["138b7b010_1"] = { x = -606.77, y = -292.64, z = 3.59, in_x = 0.0000, in_y = -1.0000, door_side = "l" },
			["13f306010_1"] = { x = -948.02, y = -1089.58, z = 2.79, in_x = -0.9397, in_y = 0.3420, door_side = "r" },
			["13f530010_1"] = { x = -1289.75, y = -1685.41, z = 4.13, in_x = -0.9063, in_y = 0.4226, door_side = "r" },
			["13f59c010_1"] = { x = -1321.61, y = -1793.00, z = 4.16, in_x = -0.8660, in_y = 0.5000, door_side = "r" },
			["16b450010_1"] = { x = 1516.48, y = 1830.70, z = 6.07, in_x = -0.0872, in_y = -0.9962, door_side = "l" },
			["174cc7010_1"] = { x = -285.71, y = 2213.38, z = 3.26, in_x = -0.9962, in_y = -0.0871, door_side = "l" },
			["186564010_1"] = { x = 1758.46, y = 1310.85, z = 4.00, in_x = 0.9978, in_y = -0.0663, door_side = "r" },
			["186596010_1"] = { x = 1786.94, y = 1166.86, z = 4.24, in_x = 0.0000, in_y = 1.0000, door_side = "r" },
			["18ac09010_1"] = { x = 1626.92, y = 40.11, z = 3.31, in_x = -0.0872, in_y = 0.9962, door_side = "r" },
			["18ac87010_1"] = { x = 1704.37, y = 61.89, z = 3.51, in_x = 0.0000, in_y = 1.0000, door_side = "l" },
			["19733b010_1"] = { x = -1365.59, y = 812.36, z = 4.81, in_x = -1.0000, in_y = 0.0000, door_side = "l", side_off = -0.30 },
			["1a0ec8010_1"] = { x = -1741.39, y = -496.84, z = 4.86, in_x = -0.9763, in_y = 0.2165, door_side = "r" },
			["1b3e5d010_1"] = { x = -6939.56, y = 289.08, z = 14.54, in_x = -0.1218, in_y = 0.9926, door_side = "l" },
			["1b6aa1010_1"] = { x = -1398.89, y = 2783.89, z = 10.97, in_x = 0.0000, in_y = 1.0000, door_side = "r", depth = 1.25 },
			["1ba85e010_1"] = { x = -5053.14, y = -3283.75, z = 3.39, in_x = 0.7771, in_y = 0.6294, door_side = "r" },
			["fa8a7010_1"] = { x = -368.35, y = 1614.56, z = 3.09, in_x = -0.5000, in_y = -0.8660, door_side = "l" },
			["fa8a7010_2"] = { x = 1397.06, y = 371.66, z = 3.86, in_x = -0.9990, in_y = -0.0437, door_side = "l" },
		},
		jewelry_loot = "prop_am_cs_jewel_tray_01a", -- visible jewelry display tray
	},

	-- Attachment offsets for fallback drill prop (root/pelvis index)
	drill_attach = {
		bone_id = 0, -- safe root/pelvis index; avoid legacy placeholder bone IDs
		ox = 0.14,
		oy = 0.03,
		oz = -0.02,
		rx = 0.0,
		ry = 90.0,
		rz = 180.0,
	},

	-- Interaction radii (meters)
	vault_prompt_radius = 12.0,
	door_unlock_radius = 5.0, -- unlocks paired 01a/01b doors together
	loot_pickup_radius = 3.0,
	escape_leave_radius = 40.0,

	-- Non-interference with vanilla armored-truck bank vault robberies:
	-- Never modify game scripts or armored truck spawns; skip any vault whose door
	-- is already open or swinging open (controlled by the vanilla heist flow).
	respect_vanilla_open_vault = true,
	vanilla_open_threshold = 0.05,

	-- Drill / Native Minigame tuning
	minigame = {
		-- "container_cut": scaled invisible container blowtorch cutting minigame
		-- "native_tug":    native standalone minigame 0xC52AEB1E (rapid R press, verified across all 18 vaults)
		-- "thermal_bar":   fallback hold-U thermal drill HUD bar
		mode = "container_cut",
		use_native_minigame = true,
		container_model = "0x30C4EDFF75B22870",
		container_scale = 0.40, -- 0.40x scale (~2.4m long, ~1.04m tall)
		container_door_depth = 1.15, -- half-len ~1.21m -> doors sit ~0.06m flush with vault door
		container_z_offset = -0.45, -- align lock with vault door keypad height (dz)
		container_side_offset_left = -0.25, -- auto lateral offset for left-hinged doors (mint_door_vault_01a_1m1_l)
		container_side_offset_right = 0.30, -- auto lateral offset for right-hinged doors (mint_door_vault_01a_1m1_r)
		container_alpha = 0, -- fully invisible (alpha=0) while keeping native blowtorch cutting active
		native_minigame_hash = 0xC52AEB1E, -- verified live playable mtype=6 minigame
		native_anchor_model = "0xA8FDF57D9C40EC8C", -- compact solid non-interactable prop_am_phone_desk_02a (alpha=0 + invincible)
		progress_rate = 0.22, -- fallback thermal bar: full drill takes ~4.5 s of active drilling
		heat_rate = 0.34, -- heat gained per second while holding U
		cool_rate = 0.42, -- heat cooled per second while releasing U
		overheat_lock_sec = 2.0, -- jam duration when heat hits 100%
	},

	-- Loot & cooldown (set to 5s during testing; raise to 600 for final release)
	loot_spots_per_site = 3,
	cooldown_seconds = 5,

	-- Vault site IDs confirmed in-game to already contain native [F] marked cash.
	-- Smart mode skips spawning duplicate loot trolleys/prompts at these sites.
	sites_with_native_loot = {
		["18ac09010_1"] = true, -- Lombank (sb31) - confirmed native [F] 带标记的钞票
		["1a0ec8010_1"] = true, -- Fleeca Bank (ss29) - confirmed native [F] 带标记的钞票
		["186596010_1"] = true, -- ShoreFront Bank (sb47_2) - confirmed native [F] 带标记的钞票
	},

	-- Prompt language: "auto" (follow game UI language, checked once per save load), "zh" (Chinese), or "en" (English)
	prompt_language = "auto",
	prompts = {
		zh = {
			drill_vault = "切割金库",
			grab_cash = "拿取带标记的钞票",
			grab_jewelry = "拿取珠宝",
		},
		en = {
			drill_vault = "CUT VAULT",
			grab_cash = "GRAB MARKED CASH",
			grab_jewelry = "GRAB JEWELRY",
		},
	},

	-- Keys (chosen to avoid Suspect bindings.ini: F1/F4/F5/F6/F8/F10, E, F, Backspace)
	key_interact = "U",
	key_abort = "P", -- customizable reset/cancel key (e.g. "P", "K", "F9", or set nil to disable)
	key_debug_tp = nil, -- disabled by default to prevent conflicts

	-- Original heist script / alarm / animation extension hooks.
	-- Native robbery site alarm (SCRIPT::_TRIGGER_ROBBERY_SITE_ALARM) and
	-- VISE::_BANK_CREDIT are wired automatically when resolved at runtime.
	hooks = {
		use_native_robbery_site_alarm = true,
		alarm_delay_min_sec = 10.0, -- random alarm delay range (seconds) after vault opens
		alarm_delay_max_sec = 30.0,
		use_vise_bank_credit = false, -- disabled: use real interactive vault/jewelry loot instead of instant credit
		-- Scenario hashes extracted from 530a87aa.txt (TASK_START_SCENARIO_IN_PLACE_HASH).
		-- Disabled by default until native struct-pointer API exists for PLAY_ENTITY_SCRIPTED_ANIM.
		use_cut_scenario = false,
		cut_scenario_hash = nil,
		use_cut_ptfx_fallback = false,
		cut_soundbank_hash = 0x6F37B583,
		cut_sound_hash = 0xA1524084,
		cut_audio_asset_hash = 0x76AA4CC9,
		cut_anim_dict_shared = 0x10DB3069,
		cut_anim_dict_a = 0x6F2DE9F7,
		cut_anim_dict_b = 0x8F645441,
		cut_interaction_type = 0x113A0446,
		drill_anim_dict = nil,
		drill_anim_name = nil,
		alarm_sound_name = nil,
		alarm_sound_set = nil,
		native_minigame_script_id = nil,
	},
}

return CONFIG
