-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER (MAX 6 PLAYERS HOP + STAY + BRIDGE)
-- FRUITS BY MUTATION & GIANT MIN (MAX 8/TRADE) | BRIDGE FRUITSCOUNT
-- FIX: NON-BLOCKING BRIDGE + IGNORE NON-STATE IN TRADE + OFFER RETRY & DIAGNOSTIC
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().TradeConfig or {}

local BRIDGE_URL = Config.BridgeUrl or ""
local PLACE_ID = tonumber(Config.PlaceId) or game.PlaceId
local ONLY_ACCEPT = Config.OnlyAccept or {}
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate", "Fruits" }
local FRUIT_MUTATION_FILTER = Config.FruitMutationFilter or Config.MutationFilter or { "Astral", "Divine", "Glitch" }
local GIANT_MIN = tonumber(Config.GiantMin) or 0
local MAX_FRUITS_PER_TRADE = math.max(1, tonumber(Config.MaxFruitsPerTrade) or 8)
local MAX_PLAYERS = tonumber(Config.MaxPlayers) or 6
local RESERVED_SLOTS = tonumber(Config.ReservedSlots) or 0
local HOP_CONFIRM_DELAY = tonumber(Config.HopConfirmDelay) or 2.5
local SYNC_INTERVAL = tonumber(Config.SyncInterval) or 8
local FPS_CAP = tonumber(Config.FpsCap) or 5

local MAX_OFFER_RETRIES = 5
local OFFER_RETRY_INTERVAL = 0.85
local MAX_READY_RETRIES = 5
local READY_RETRY_INTERVAL = 1.0
local TRADING_BRIDGE_COOLDOWN = 4.0

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local currentStatus = "Initializing"
local teleportBusy = false
local inTrade = false
local offeredInSession = false
local sentReadyInSession = false
local tradeSessionId = 0
local overLimitSince = nil

local lastStateData = nil
local offerAttempts = 0
local readyAttempts = 0
local lastOfferAt = -999
local lastReadyAt = -999
local emptyCheckPending = false
local retryPending = false
local cancelAfterFailPending = false
local lastTradingBridgeAt = -999

local function resetTradeSessionState()
	offeredInSession = false
	sentReadyInSession = false
	lastStateData = nil
	offerAttempts = 0
	readyAttempts = 0
	lastOfferAt = -999
	lastReadyAt = -999
	emptyCheckPending = false
	retryPending = false
	cancelAfterFailPending = false
end

local function hasStat(name)
	if #AUTO_TRADE == 0 then
		return true
	end
	for _, item in ipairs(AUTO_TRADE) do
		if string.lower(tostring(item)) == string.lower(name) then
			return true
		end
	end
	return false
end

local function listMatches(list, value)
	if type(list) ~= "table" or #list == 0 then
		return true
	end
	local target = string.lower(tostring(value or ""))
	if target == "" then
		return false
	end
	for _, entry in ipairs(list) do
		if string.lower(tostring(entry)) == target then
			return true
		end
	end
	return false
end

local function getAttrNum(attrName)
	local raw = LocalPlayer:GetAttribute(attrName)
	local num = tonumber(raw) or 0
	return math.max(0, num)
end

local function setStatus(txt)
	currentStatus = tostring(txt)
end

local function countTableEntries(tbl)
	if type(tbl) ~= "table" then
		return 0
	end
	local n = #tbl
	if n > 0 then
		return n
	end
	local count = 0
	for _ in pairs(tbl) do
		count = count + 1
	end
	return count
end

-- ── Scanner Fruits by Mutasi / GiantMin ─────────────
local function getGiantPercent(inst)
	local pctStr = string.match(string.lower(inst.Name), "giant%s*%+?%s*(%d+%.?%d*)%%")
	if pctStr then
		return tonumber(pctStr) or 0
	end
	return 0
end

local function matchesFruitFilter(item)
	if not item:IsA("Tool") or item:GetAttribute("Fruit") == nil then
		return false
	end
	local mutation = item:GetAttribute("Mutation")
	local matchMut = listMatches(FRUIT_MUTATION_FILTER, mutation)
	local matchGiant = (GIANT_MIN > 0) and (getGiantPercent(item) >= GIANT_MIN)
	return matchMut or matchGiant
end

local function countEquippedMatchingFruits()
	if not hasStat("Fruits") then
		return 0
	end
	local char = LocalPlayer.Character
	if not char then
		return 0
	end
	local count = 0
	for _, item in ipairs(char:GetChildren()) do
		if matchesFruitFilter(item) then
			count = count + 1
		end
	end
	return count
end

local function collectFilteredFruits(limit)
	local results = {}
	local seen = {}

	if not hasStat("Fruits") then
		return results, 0
	end

	local backpack = LocalPlayer:FindFirstChild("Backpack")
	if not backpack then
		return results, 0
	end

	local totalCount = 0
	for _, item in ipairs(backpack:GetChildren()) do
		if matchesFruitFilter(item) then
			local uid = item:GetAttribute("Uid")
			local key = (uid ~= nil and tostring(uid) ~= "") and tostring(uid) or item
			if not seen[key] then
				seen[key] = true
				totalCount = totalCount + 1
				if not limit or #results < limit then
					table.insert(results, item)
				end
			end
		end
	end

	return results, totalCount
end

local function postBridge(extraStatus)
	if BRIDGE_URL == "" or not requestFunc then
		return
	end

	local tp = getAttrNum("TimePoints")
	local choc = getAttrNum("Chocolate")
	local _, fruitsCount = collectFilteredFruits(0)
	local statusText = extraStatus or currentStatus

	local payload = {
		role = "sender",
		username = LocalPlayer.Name,
		userId = LocalPlayer.UserId,
		placeId = game.PlaceId,
		jobId = tostring(game.JobId),
		timePoints = tp,
		chocolate = choc,
		fruitsCount = fruitsCount,
		playersCount = #Players:GetPlayers(),
		maxPlayers = MAX_PLAYERS,
		status = statusText,
	}

	pcall(function()
		requestFunc({
			Url = BRIDGE_URL,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = HttpService:JSONEncode(payload),
		})
	end)
end

local function postBridgeAsync(extraStatus)
	task.spawn(postBridge, extraStatus)
end

TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if player == LocalPlayer then
		teleportBusy = false
		setStatus("Hop failed: " .. tostring(teleportResult))
		warn("[Sender] Teleport gagal:", tostring(teleportResult), tostring(errorMessage))
	end
end)

local function hopServer(reason)
	if teleportBusy then
		return
	end
	teleportBusy = true
	setStatus("Hopping (" .. tostring(reason) .. ")")
	postBridgeAsync()

	pcall(function()
		TeleportService:Teleport(PLACE_ID, LocalPlayer)
	end)

	task.delay(8, function()
		teleportBusy = false
	end)
end

local function resolvePlayer(ref)
	if typeof(ref) == "Instance" and ref:IsA("Player") then
		return ref
	end
	local num = tonumber(ref)
	if num then
		return Players:GetPlayerByUserId(num)
	end
	if type(ref) == "string" and ref ~= "" then
		return Players:FindFirstChild(ref)
	end
	return nil
end

local function isOnlyAcceptAllowed(ref)
	if #ONLY_ACCEPT == 0 then
		return true
	end
	local p = resolvePlayer(ref)
	local pId = p and p.UserId or tonumber(ref)
	local pName = p and string.lower(p.Name) or string.lower(tostring(ref))

	for _, entry in ipairs(ONLY_ACCEPT) do
		local s = tostring(entry)
		if (pId and tonumber(s) == pId) or (pName ~= "" and string.lower(s) == pName) then
			return true
		end
	end
	return false
end

local function isReceiverPlayer(plr)
	if not plr or plr == LocalPlayer then
		return false
	end
	if type(ONLY_ACCEPT) == "table" and #ONLY_ACCEPT > 0 then
		for _, allowed in ipairs(ONLY_ACCEPT) do
			local s = tostring(allowed)
			if tonumber(s) == plr.UserId or string.lower(s) == string.lower(plr.Name) then
				return true
			end
		end
	end
	return false
end

local function hasReceiverInServer()
	for _, plr in ipairs(Players:GetPlayers()) do
		if isReceiverPlayer(plr) then
			return true
		end
	end
	return false
end

local function clickButtonAllSignals(btn)
	if type(getconnections) ~= "function" then
		return
	end
	local signals = { "Activated", "MouseButton1Click", "MouseButton1Up", "MouseButton1Down", "TouchTap" }
	for _, sigName in ipairs(signals) do
		local ok, sig = pcall(function() return btn[sigName] end)
		if ok and sig then
			for _, conn in ipairs(getconnections(sig)) do
				pcall(function()
					conn:Fire()
				end)
			end
		end
	end
end

local function isTrulyVisible(guiObj)
	local cur = guiObj
	while cur and cur:IsA("GuiObject") do
		if not cur.Visible then
			return false
		end
		cur = cur.Parent
	end
	return true
end

local function scanAndHandlePopup()
	if inTrade then
		return false
	end
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not pGui then return false end

	local hasTradePrompt = false
	local promptAllowed = true

	for _, obj in ipairs(pGui:GetDescendants()) do
		if obj:IsA("TextLabel") and isTrulyVisible(obj) then
			local low = string.lower(obj.Text)
			if string.find(low, "wants to trade", 1, true) then
				hasTradePrompt = true
				if #ONLY_ACCEPT > 0 then
					promptAllowed = false
					for _, entry in ipairs(ONLY_ACCEPT) do
						local s = string.lower(tostring(entry))
						local plr = tonumber(entry) and Players:GetPlayerByUserId(tonumber(entry)) or Players:FindFirstChild(tostring(entry))
						local targetName = plr and string.lower(plr.Name) or s
						if targetName ~= "" and string.find(low, targetName, 1, true) then
							promptAllowed = true
							break
						end
					end
				end
				break
			end
		end
	end

	for _, obj in ipairs(pGui:GetDescendants()) do
		if (obj:IsA("TextButton") or obj:IsA("ImageButton")) and isTrulyVisible(obj) then
			local labelText = obj:IsA("TextButton") and obj.Text or ""
			if labelText == "" then
				local subLbl = obj:FindFirstChildWhichIsA("TextLabel")
				if subLbl then labelText = subLbl.Text end
			end
			local combined = string.lower(obj.Name .. " " .. labelText)

			if promptAllowed then
				if string.find(combined, "accept", 1, true) and not string.find(combined, "decline", 1, true) then
					if hasTradePrompt or string.lower(labelText) == "accept" then
						clickButtonAllSignals(obj)
						return true
					end
				end
			else
				if string.find(combined, "decline", 1, true) or string.lower(labelText) == "decline" then
					clickButtonAllSignals(obj)
					return true
				end
			end
		end
	end
	return false
end

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local function logOfferDiagnostic(attempt, stateData, ptsVal, chocVal, fruitsList)
	local keys = {}
	if type(stateData) == "table" then
		for k in pairs(stateData) do
			table.insert(keys, tostring(k))
		end
	end
	local sample = fruitsList[1]
	warn(string.format(
		"[Sender] Offer #%d belum terbaca di server | pts=%d choc=%d fruits=%d | dataKeys=%s | sample=%s | uid=%s | mut=%s",
		attempt,
		ptsVal,
		chocVal,
		#fruitsList,
		table.concat(keys, ","),
		sample and sample.Name or "nil",
		sample and tostring(sample:GetAttribute("Uid")) or "nil",
		sample and tostring(sample:GetAttribute("Mutation")) or "nil"
	))
end

local function pushOfferAndReady(stateData)
	if not inTrade then
		return
	end
	local sid = tradeSessionId
	local activeState = (type(stateData) == "table" and stateData) or lastStateData

	local ptsVal = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
	local chocVal = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
	local fruitsList = collectFilteredFruits(MAX_FRUITS_PER_TRADE)

	if ptsVal <= 0 and chocVal <= 0 and #fruitsList == 0 then
		local equippedCount = countEquippedMatchingFruits()
		if equippedCount > 0 then
			warn(string.format("[Sender] %d fruit cocok ada di Character (equipped), bukan Backpack.", equippedCount))
		end
		if not emptyCheckPending then
			emptyCheckPending = true
			task.delay(0.25, function()
				emptyCheckPending = false
				if inTrade and sid == tradeSessionId then
					local p = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
					local c = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
					local f = collectFilteredFruits(MAX_FRUITS_PER_TRADE)
					if p <= 0 and c <= 0 and #f == 0 then
						pcall(function()
							tradeRemote:FireServer("cancel")
						end)
					else
						pushOfferAndReady(lastStateData)
					end
				end
			end)
		end
		return
	end

	local payload = {
		pets = {},
		chocolate = chocVal,
		fruits = fruitsList,
		points = ptsVal,
		eggs = {},
	}

	local mine = type(activeState) == "table" and (activeState.mine or activeState.yours or activeState.ours) or nil
	if type(mine) == "table" then
		local minePts = tonumber(mine.points) or 0
		local mineChoc = tonumber(mine.chocolate) or 0
		local mineFruits = countTableEntries(mine.fruits)
		local mineHasItems = (minePts > 0 or mineChoc > 0 or mineFruits > 0)

		if not mineHasItems then
			if offerAttempts < MAX_OFFER_RETRIES then
				if (os.clock() - lastOfferAt) >= OFFER_RETRY_INTERVAL then
					offerAttempts = offerAttempts + 1
					lastOfferAt = os.clock()
					offeredInSession = true

					local ok, err = pcall(function()
						tradeRemote:FireServer("offer", payload)
					end)
					if not ok then
						warn("[Sender] FireServer offer error:", tostring(err))
					end

					if offerAttempts >= 2 then
						logOfferDiagnostic(offerAttempts, activeState, ptsVal, chocVal, fruitsList)
					end
				end

				if not retryPending then
					retryPending = true
					task.delay(OFFER_RETRY_INTERVAL + 0.1, function()
						retryPending = false
						if inTrade and sid == tradeSessionId then
							pushOfferAndReady(lastStateData)
						end
					end)
				end
			elseif not cancelAfterFailPending then
				cancelAfterFailPending = true
				logOfferDiagnostic(offerAttempts, activeState, ptsVal, chocVal, fruitsList)
				warn("[Sender] Offer tetap kosong setelah " .. tostring(MAX_OFFER_RETRIES) .. "x percobaan, menutup trade agar tidak stuck.")
				task.delay(0.8, function()
					if inTrade and sid == tradeSessionId then
						local m = type(lastStateData) == "table" and (lastStateData.mine or lastStateData.yours or lastStateData.ours) or nil
						local stillEmpty = (type(m) == "table")
							and ((tonumber(m.points) or 0) <= 0)
							and ((tonumber(m.chocolate) or 0) <= 0)
							and (countTableEntries(m.fruits) == 0)
						if stillEmpty then
							pcall(function()
								tradeRemote:FireServer("cancel")
							end)
						end
					end
				end)
			end
			return
		end

		-- Offer sudah terbaca di server -> kirim ready
		if activeState.readyMine == true then
			return
		end
		if readyAttempts < MAX_READY_RETRIES and (os.clock() - lastReadyAt) >= READY_RETRY_INTERVAL then
			readyAttempts = readyAttempts + 1
			lastReadyAt = os.clock()
			sentReadyInSession = true
			local ok, err = pcall(function()
				tradeRemote:FireServer("ready", true, {
					chocolate = chocVal,
					points = ptsVal,
					fruits = fruitsList,
					pets = {},
				})
			end)
			if not ok then
				warn("[Sender] FireServer ready error:", tostring(err))
			end
		end
		return
	end

	-- Fallback bila server tidak menyertakan tabel mine/yours/ours di event state
	if not offeredInSession then
		offeredInSession = true
		local ok, err = pcall(function()
			tradeRemote:FireServer("offer", payload)
		end)
		if not ok then
			warn("[Sender] FireServer offer error:", tostring(err))
		end
	end

	task.wait(0.15)

	if not inTrade or sid ~= tradeSessionId then
		return
	end

	if not sentReadyInSession then
		sentReadyInSession = true
		local ok, err = pcall(function()
			tradeRemote:FireServer("ready", true, {
				chocolate = chocVal,
				points = ptsVal,
				fruits = fruitsList,
				pets = {},
			})
		end)
		if not ok then
			warn("[Sender] FireServer ready error:", tostring(err))
		end
	end
end

local pGui = LocalPlayer:WaitForChild("PlayerGui")
pGui.DescendantAdded:Connect(function(desc)
	if desc:IsA("GuiObject") then
		task.defer(scanAndHandlePopup)
	end
end)

task.spawn(function()
	while true do
		scanAndHandlePopup()
		task.wait(0.25)
	end
end)

tradeRemote.OnClientEvent:Connect(function(action, data)
	if action == "state" and type(data) == "table" then
		local partnerId = data.partner
		if partnerId and not isOnlyAcceptAllowed(partnerId) then
			pcall(function()
				tradeRemote:FireServer("cancel")
			end)
			return
		end

		local enteringTrade = not inTrade
		if enteringTrade then
			tradeSessionId = tradeSessionId + 1
			resetTradeSessionState()
		end
		inTrade = true
		overLimitSince = nil
		lastStateData = data
		setStatus("Trading")

		if enteringTrade or (os.clock() - lastTradingBridgeAt) >= TRADING_BRIDGE_COOLDOWN then
			lastTradingBridgeAt = os.clock()
			postBridgeAsync("Trading")
		end

		pushOfferAndReady(data)
		return
	elseif action == "closed" then
		tradeSessionId = tradeSessionId + 1
		inTrade = false
		resetTradeSessionState()
		setStatus("Idle / Waiting")
		task.delay(1.0, function()
			postBridgeAsync()
		end)
		return
	end

	-- Jangan sampai event notice/error lain selama inTrade memicu decline/cancel
	if inTrade then
		if data ~= nil then
			local okEnc, encoded = pcall(function()
				return typeof(data) == "table" and HttpService:JSONEncode(data) or tostring(data)
			end)
			warn("[Sender] Event trade saat inTrade:", tostring(action), okEnc and encoded or tostring(data))
		end
		return
	end

	local inviterRef = (type(data) == "table" and (data.sender or data.from or data.partner or data.userId or data.player)) or data or action
	local inviterPlayer = resolvePlayer(inviterRef)

	if inviterRef and not isOnlyAcceptAllowed(inviterRef) then
		scanAndHandlePopup()
		pcall(function()
			if inviterPlayer then
				tradeRemote:FireServer("decline", inviterPlayer)
				tradeRemote:FireServer("decline", inviterPlayer.UserId)
			end
			tradeRemote:FireServer("decline")
			tradeRemote:FireServer("cancel")
		end)
		return
	end

	scanAndHandlePopup()
	pcall(function()
		if inviterPlayer then
			tradeRemote:FireServer("accept", inviterPlayer)
			tradeRemote:FireServer("accept", inviterPlayer.UserId)
		end
		if data ~= nil then
			tradeRemote:FireServer("accept", data)
		end
		tradeRemote:FireServer("accept")
	end)
end)

-- Cek batas player saat masuk dan saat player baru join
local function checkPlayerCap()
	if inTrade or hasReceiverInServer() then
		overLimitSince = nil
		return false
	end

	local safeLimit = math.max(1, MAX_PLAYERS - RESERVED_SLOTS)
	if #Players:GetPlayers() <= safeLimit then
		overLimitSince = nil
		return false
	end

	if not overLimitSince then
		overLimitSince = os.clock()
		task.delay(HOP_CONFIRM_DELAY + 0.1, function()
			if not teleportBusy then
				checkPlayerCap()
			end
		end)
		return false
	end

	if (os.clock() - overLimitSince) >= HOP_CONFIRM_DELAY then
		overLimitSince = nil
		hopServer("Players > " .. tostring(safeLimit))
		return true
	end

	return false
end

Players.PlayerAdded:Connect(function(plr)
	if isReceiverPlayer(plr) then
		overLimitSince = nil
		return
	end
	task.wait(0.5)
	checkPlayerCap()
end)

if not checkPlayerCap() then
	setStatus("Idle / Waiting")
	postBridgeAsync()
end

task.spawn(function()
	while true do
		task.wait(SYNC_INTERVAL)
		if not checkPlayerCap() and not inTrade then
			if hasReceiverInServer() then
				setStatus("Receiver in server")
			else
				local tp = getAttrNum("TimePoints")
				local _, fruitsCnt = collectFilteredFruits(0)
				if tp > 100 or fruitsCnt > 0 then
					setStatus(string.format("Ready (%d TP | %d Fruits)", tp, fruitsCnt))
				else
					setStatus("Farming / Waiting")
				end
			end
		end
		postBridge()
	end
end)
