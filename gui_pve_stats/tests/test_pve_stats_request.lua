local root = PVE_STATS_TEST_ROOT or (arg and arg[1]) or "./"
local T = dofile(root .. "tests/support.lua")
local Request = dofile(root .. "include/request.lua")

local function RaptorsSpring()
	return {
		GetModOptionsCopy = function() return { stale = "old", startmetal = 1000 } end,
		GetModOptions = function() return { stale = "new", scav_boss_count = 8 } end,
		GetMyPlayerID = function() return 1 end,
		GetPlayerList = function() return {1, 2, 3} end,
		GetPlayerInfo = function(playerID)
			local players = {
				[1] = {"Alice", false, 10, {accountid = "101"}},
				[2] = {"Bob", false, 11, {accountID = 202}},
				[3] = {"Spectator", true, 12, {account_id = 303}},
			}
			local player = players[playerID]
			return player[1], nil, player[2], player[3], nil, nil, nil, nil, nil, player[4]
		end,
		GetTeamInfo = function(teamID)
			local multipliers = {[10] = 1, [11] = 1.25}
			return nil, nil, nil, false, nil, nil, multipliers[teamID]
		end,
		GetTeamList = function() return {} end,
		GetTeamColor = function(teamID)
			if teamID == 10 then return 0.1, 0.2, 0.3 end
			return 0.4, 0.5, 0.6
		end,
		Utilities = {Gametype = {IsRaptors = function() return true end, IsScavengers = function() return false end}},
	}
end

local function testBuildUsesTheLobbyDomain()
	local request = assert(Request.Build(RaptorsSpring(), {
		mapName = "Supreme Isthmus",
		gameID = "ABCDEF0123456789ABCDEF0123456789",
	}))
	T.equals(request.game_id, "abcdef0123456789abcdef0123456789")
	T.equals(request.ai_type, "Raptors")
	T.equals(request.map, "Supreme Isthmus")
	T.equals(request.game_settings.stale, "new")
	T.equals(request.encounter_context.human_team_size, 2)
	T.equals(request.encounter_context.human_player_income_multipliers[2], 1.25)
	T.equals(request.player_names[3], "Spectator")
	T.equals(request.player_ids[3], 303)
	T.equals(request._own_player_id, 101)
	T.equals(request._modoption_collection, "copy+iterated")
	T.equals(request._modoption_count, 3)
	T.truthy(request._request_key)
end

local function ReadOnlyProxy(backing, locked)
	local metatable = {__index = backing, __newindex = function() error("read-only", 2) end}
	if locked then metatable.__metatable = "locked" end
	return setmetatable({}, metatable)
end

local function ProxySpring(backing, locked)
	return {
		GetModOptionsCopy = function() error("table.copy is missing") end,
		GetModOptions = function() return ReadOnlyProxy(backing, locked) end,
		GetPlayerList = function() return {} end,
		Utilities = {Gametype = {IsRaptors = function() return true end, IsScavengers = function() return false end}},
	}
end

local function testCollectionPiercesTheReadOnlyProxy()
	-- BAR's Spring.GetModOptions returns a proxy whose entries hide behind
	-- __index (pairs yields nothing), and GetModOptionsCopy can throw when its
	-- table utilities go missing; the backing table on the metatable still
	-- serves the data.
	local request = assert(Request.Build(
		ProxySpring({scav_difficulty = "hard", startmetal = 1000}), {mapName = "Map"}))
	T.equals(request.game_settings.scav_difficulty, "hard")
	T.equals(request.game_settings.startmetal, 1000)
	T.equals(request._modoption_collection, "metatable")
	T.equals(request._modoption_count, 2)
end

local function testCollectionReadsDefinitionKeysThroughAProtectedProxy()
	local definitions = {
		{key = "scav_difficulty", type = "list"},
		{key = "startmetal", type = "number"},
		{key = "unset_option", type = "bool"},
		{type = "section", name = "options"},
	}
	local request = assert(Request.Build(
		ProxySpring({scav_difficulty = "epic", startmetal = 500, unlisted = "invisible"}, true),
		{mapName = "Map"}, nil, definitions))
	T.equals(request.game_settings.scav_difficulty, "epic")
	T.equals(request.game_settings.startmetal, 500)
	-- Only keys the definitions name are reachable through a locked proxy.
	T.equals(request.game_settings.unlisted, nil)
	T.equals(request._modoption_collection, "definitions")
	T.equals(request._modoption_count, 2)
end

local function testCollectionReportsWhenNothingIsReadable()
	local request = assert(Request.Build(ProxySpring({}, true), {mapName = "Map"}))
	T.equals(next(request.game_settings), nil)
	T.equals(request._modoption_collection, "none")
	T.equals(request._modoption_count, 0)
	-- The degraded request still ships; the caller surfaces the shortfall.
	T.truthy(Request.Wire(request))
end

local function testCollectionDropsNonPrimitiveValues()
	local spring = {
		GetModOptionsCopy = function()
			return {good = "yes", count = 2, bad_table = {}, bad_fn = function() end}
		end,
		GetModOptions = function() return {} end,
		GetPlayerList = function() return {} end,
		Utilities = {Gametype = {IsRaptors = function() return true end, IsScavengers = function() return false end}},
	}
	local request = assert(Request.Build(spring, {mapName = "Map"}))
	T.equals(request.game_settings.good, "yes")
	T.equals(request.game_settings.count, 2)
	T.equals(request.game_settings.bad_table, nil)
	T.equals(request.game_settings.bad_fn, nil)
	T.equals(request._modoption_collection, "copy")
	-- A function value in the settings used to fail the canonical request key.
	T.truthy(request._request_key)
end

local function testGameIdFailsClosedAndReplaysOmitIt()
	T.equals(Request.CurrentGameId({}, {gameID = "not-valid"}), nil)
	T.equals(Request.CurrentGameId({}, {gameID = " abcdef0123456789abcdef0123456789"}), nil)
	T.equals(Request.CurrentGameId({IsReplay = function() return true end}, {
		gameID = "abcdef0123456789abcdef0123456789",
	}), nil)
	T.equals(Request.CurrentGameId({
		GetGameRulesParam = function() return "ABCDEF0123456789ABCDEF0123456789" end,
	}, {}), "abcdef0123456789abcdef0123456789")
	T.equals(Request.CurrentGameId({}, {}, "ABCDEF0123456789ABCDEF0123456789"),
		"abcdef0123456789abcdef0123456789")
	local request = assert(Request.Build(RaptorsSpring(), {mapName = "Map"},
		"ABCDEF0123456789ABCDEF0123456789"))
	T.equals(request.game_id, "abcdef0123456789abcdef0123456789")
end

local function testAiDetectionFailsClosedWhenNamedTeamsConflict()
	local spring = {
		GetTeamList = function() return {1, 2} end,
		GetTeamLuaAI = function(teamID) return teamID == 1 and "RaptorsAI" or "ScavengersAI" end,
		GetTeamInfo = function() return nil, nil, nil, true end,
	}
	local request, err = Request.Build(spring, {mapName = "Map"})
	T.equals(request, nil)
	T.equals(err, "ambiguous_team_ai_identity")
end

-- A native AI answers GetAIInfo with its short name in fourth place; a team
-- the engine will not name is an AI team with nothing to send.
local function SkirmishSpring(shortNames)
	local teamIDs = {}
	for index = 1, #shortNames do teamIDs[index] = index + 3 end
	return {
		GetTeamList = function() return teamIDs end,
		GetAIInfo = function(teamID)
			local shortName = shortNames[teamID - 3]
			if shortName == false then return 9, "Unnamed AI" end
			return 9, shortName .. "(1)", 0, shortName, "stable"
		end,
		GetTeamInfo = function() return nil, nil, nil, true, nil, nil, 1.5 end,
		GetPlayerList = function() return {} end,
		GetModOptions = function() return {} end,
	}
end

local function testAnAiTheWidgetCannotNameIsNotABarbarian()
	local request, err = Request.Build(SkirmishSpring({false}), {mapName = "Delta Siege"})
	T.equals(request, nil)
	T.equals(err, "unknown_ai_family")
end

local function testExactSkirmishNamesTravelWithTheRequest()
	local request = assert(Request.Build(SkirmishSpring({"BARb", "BARb"}), {mapName = "Delta Siege"}))
	T.equals(request.ai_type, "Barbarian")
	T.equals(request.encounter_context.enemy_ai_count, 2)
	T.equals(request.encounter_context.enemy_ai_income_multipliers[2], 1.5)
	T.equals(#request.encounter_context.enemy_ai_names, 2)
	T.equals(request.encounter_context.enemy_ai_names[1], "BARb")

	-- A host-built Barbarian and a practice bot are asked about under their
	-- own names; whether the service can score them is the service's to say.
	for _, family in ipairs({"SMRTBARb", "SimpleAI"}) do
		local own = assert(Request.Build(SkirmishSpring({family}), {mapName = "Delta Siege"}))
		T.equals(own.ai_type, "Barbarian")
		T.equals(own.encounter_context.enemy_ai_names[1], family)
	end
end

local function testMixedAndStrangeRoomsAreSentAsTheyAreForTheServiceToJudge()
	local mixed = assert(Request.Build(SkirmishSpring({"BARb", "SMRTBARb"}), {mapName = "Delta Siege"}))
	T.equals(mixed.ai_type, "Barbarian")
	T.equals(mixed.encounter_context.enemy_ai_names[2], "SMRTBARb")

	local stranger = assert(Request.Build(SkirmishSpring({"BARb", "Circuit"}), {mapName = "Delta Siege"}))
	T.equals(stranger.encounter_context.enemy_ai_count, 1)
	T.equals(stranger.encounter_context.enemy_ai_names[2], "Circuit")

	local request, err = Request.Build(SkirmishSpring({"Circuit"}), {mapName = "Delta Siege"})
	T.equals(request, nil)
	T.equals(err, "unknown_ai_family")
end

local function testAScenarioGameReportsEveryAiBesideItsController()
	local spring = {
		Utilities = {Gametype = {
			IsRaptors = function() return true end,
			IsScavengers = function() return false end,
		}},
		GetTeamList = function() return {4, 5} end,
		GetTeamLuaAI = function(teamID) return teamID == 4 and "RaptorsAI" or "SimpleAI" end,
		GetTeamInfo = function() return nil, nil, nil, true, nil, nil, 2 end,
		GetPlayerList = function() return {} end,
		GetModOptions = function() return {} end,
	}
	local request = assert(Request.Build(spring, {mapName = "Raptor Map"}))
	T.equals(request.ai_type, "Raptors")
	T.equals(request.encounter_context.enemy_ai_count, nil)
	T.equals(request.encounter_context.enemy_ai_names[1], "RaptorsAI")
	T.equals(request.encounter_context.enemy_ai_names[2], "SimpleAI")
end

local function testScavengerModeUsesTheSingleControllerEncounter()
	local spring = {
		Utilities = {Gametype = {
			IsRaptors = function() return false end,
			IsScavengers = function() return true end,
		}},
		GetTeamList = function() return {4, 5} end,
		GetTeamLuaAI = function() return "ScavengersAI" end,
		GetTeamInfo = function() return nil, nil, nil, true, nil, nil, 2 end,
		GetPlayerList = function() return {} end,
		GetModOptions = function() return {} end,
	}
	local request = assert(Request.Build(spring, {mapName = "Scavenger Map"}))
	T.equals(request.ai_type, "Scavengers")
	T.equals(request.encounter_context.enemy_ai_count, nil)
end

local function testWireRequestIsAPositiveAllowlist()
	local request = assert(Request.Build(RaptorsSpring(), {mapName = "Map"}))
	request.future_internal_value = "must not leave"
	request._another_private_value = "must not leave"
	local wire = assert(Request.Wire(request))
	local expected = {
		ai_type = true, map = true, game_settings = true, encounter_context = true,
		player_names = true, player_ids = true, player_filter_requested = true,
	}
	local count = 0
	for key in pairs(wire) do
		T.truthy(expected[key], "unexpected wire key " .. tostring(key))
		count = count + 1
	end
	T.equals(count, 7)
	T.equals(wire.future_internal_value, nil)
	T.equals(wire._another_private_value, nil)
end

local function testWireValidationRejectsInvalidInputs()
	local wire, err = Request.Wire({ai_type = "Raptors"})
	T.equals(wire, nil)
	T.equals(err, "invalid_map")
	wire, err = Request.Wire({
		ai_type = "Raptors", map = "Map", game_settings = {}, encounter_context = {},
		player_names = {2}, player_ids = {}, player_filter_requested = true,
	})
	T.equals(wire, nil)
	T.equals(err, "invalid_players")
end

local function RequestForIdentity(settings, encounter)
	return T.request({
		map = "Map", game_settings = settings,
		encounter_context = encounter, player_names = {"A"}, player_ids = {1},
	})
end

local function testCanonicalIdentitySupportsNestedData()
	local left = RequestForIdentity({b = 2, a = {true, "x"}}, {multipliers = {1, 1.25}})
	local right = RequestForIdentity({a = {true, "x"}, b = 2}, {multipliers = {1, 1.25}})
	T.equals(Request.SettingKey(left), Request.SettingKey(right))
	T.equals(Request.Key(left), Request.Key(right))
	right.encounter_context.multipliers[2] = 1.5
	T.truthy(Request.SettingKey(left) ~= Request.SettingKey(right))
	T.truthy(Request.SettingKey(RequestForIdentity({value = 1}, {}))
		~= Request.SettingKey(RequestForIdentity({value = "1"}, {})))
end

local function testCanonicalIdentityRejectsUnsupportedAndCyclicValues()
	local unsupported = RequestForIdentity({value = function() end}, {})
	local key, err = Request.SettingKey(unsupported)
	T.equals(key, nil)
	T.equals(err, "unsupported_type:function")
	local cycle = {}
	cycle.self = cycle
	local cyclicRequest = RequestForIdentity(cycle, {})
	key, err = Request.SettingKey(cyclicRequest)
	T.equals(key, nil)
	T.equals(err, "cyclic_table")
	key, err = Request.Key(cyclicRequest)
	T.equals(key, nil)
	T.equals(err, "cyclic_table")
end

local function testPlayerColorsAreCapturedAtTheEngineBoundary()
	local colors = Request.PlayerColorLookup(RaptorsSpring())
	T.equals(colors.Alice, "#1A334D")
	T.equals(colors[101], "#1A334D")
	T.equals(colors.Spectator, nil)
end

testBuildUsesTheLobbyDomain()
testCollectionPiercesTheReadOnlyProxy()
testCollectionReadsDefinitionKeysThroughAProtectedProxy()
testCollectionReportsWhenNothingIsReadable()
testCollectionDropsNonPrimitiveValues()
testGameIdFailsClosedAndReplaysOmitIt()
testAiDetectionFailsClosedWhenNamedTeamsConflict()
testAnAiTheWidgetCannotNameIsNotABarbarian()
testExactSkirmishNamesTravelWithTheRequest()
testMixedAndStrangeRoomsAreSentAsTheyAreForTheServiceToJudge()
testAScenarioGameReportsEveryAiBesideItsController()
testScavengerModeUsesTheSingleControllerEncounter()
testWireRequestIsAPositiveAllowlist()
testWireValidationRejectsInvalidInputs()
testCanonicalIdentitySupportsNestedData()
testCanonicalIdentityRejectsUnsupportedAndCyclicValues()
testPlayerColorsAreCapturedAtTheEngineBoundary()

print("test_pve_stats_request.lua: ok")
