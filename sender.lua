-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER (MAX 6 PLAYERS + BRIDGE + WSERVICE)
-- FRUITS & PETS BY MUTATION | ANTI-HOP | STRICT FINISH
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
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate", "Fruits", "Pets" }
local MUTATION_FILTER = Config.MutationFilter or { "Astral", "Divine", "Glitch" }
local MAX_PLAYERS = tonumber(Config.MaxPlayers) or 6
local RESERVED_SLOTS = tonumber(Config.ReservedSlots) or 1
local HOP_CONFIRM_DELAY = tonumber(Config.HopConfirmDelay) or 3
local SYNC_INTERVAL = tonumber(Config.SyncInterval) or 8
local FPS_CAP = tonumber(Config.FpsCap) or 5

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local currentStatus = "Initializing"
local teleportBusy = false
local inTrade = false
local offeredInSession = false
local sentReadyInSession = false
local finishedCalled = false
local overLimitSince = nil

-- Snapshot saldo saat masuk sesi trade untuk deteksi ketat
local preTradeTP = nil
local preTradeChoc = nil
local preTradeItems = 0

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

local function getAttrNum(attrName)
	local raw = LocalPlayer:GetAttribute(attrName)
	local num = tonumber(raw) or 0
	return math.max(0, num)
end

local function setStatus(txt)
	currentStatus = tostring(txt)
end

-- ── WService Helpers ───────────────────────────────
local function wTrack(fields)
	if WService and WService.track and type(fields) == "table" then
		pcall(WService.track, fields)
	end
end

local function wFinish(reason)
	if finishedCalled then
		return
	end
	finishedCalled = true
	setStatus("Done / Finished")
	wTrack({
		Status = "Done",
		TradeDone = 1,
		TimePoints = getAttrNum("TimePoints"),
		Chocolate = getAttrNum("Chocolate"),
	})
	if WService and WService.finish then
		pcall(WService.finish, reason or "trade selesai")
	end
end

local function postBridge(extraStatus)
	if BRIDGE_URL == "" or not requestFunc then
		return
	end

	local tp = getAttrNum("TimePoints")
	local choc = getAttrNum("Chocolate")
	local statusText = extraStatus or currentStatus

	local payload = {
		role = "sender",
		username = LocalPlayer.Name,
		userId = LocalPlayer.UserId,
		placeId = game.PlaceId,
		jobId = tostring(game.JobId),
		timePoints = tp,
		chocolate = choc,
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

TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if player == LocalPlayer then
		teleportBusy = false
		setStatus("Hop failed: " .. tostring(teleportResult))
		warn("[Sender] Teleport gagal:", tostring(teleportResult), tostring(errorMessage))
	end
end)

local function hopServer(reason)
	if teleportBusy or finishedCalled then
		return
	end
	teleportBusy = true
	setStatus("Hopping (" .. tostring(reason) .. ")")
	postBridge()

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

local function hasReceiverInServer()
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer and isOnlyAcceptAllowed(plr) then
			return true
		end
	end
	return false
end

-- ── Scanner Fruits & Pets (Mutation Filter) ────────
local function hasAllowedMutation(inst)
	if #MUTATION_FILTER == 0 then
		return true
	end
	local raw = inst:GetAttribute("Mutation")
		or inst:GetAttribute("Mutations")
		or inst:GetAttribute("Variant")
		or ""
	if tostring(raw) == "" then
		local val = inst:FindFirstChild("Mutation") or inst:FindFirstChild("Mutations") or inst:FindFirstChild("Variant")
		if val and val:IsA("ValueBase") then
			raw = val.Value
		end
	end
	local target = string.lower(tostring(raw or ""))
	for _, m in ipairs(MUTATION_FILTER) do
		if string.lower(tostring(m)) == target then
			return true
		end
	end
	return false
end

local function getItemId(inst)
	local id = inst:GetAttribute("UUID") or inst:GetAttribute("Id") or inst:GetAttribute("ID")
	if id and tostring(id) ~= "" then
		return tostring(id)
	end
	return inst.Name
end

local function collectByCategory(category)
	local list, seen = {}, {}
	local roots = {}
	if LocalPlayer:FindFirstChild("Backpack") then table.insert(roots, LocalPlayer.Backpack) end
	if LocalPlayer.Character then table.insert(roots, LocalPlayer.Character) end
	local folder = LocalPlayer:FindFirstChild(category == "fruits" and "Fruits" or "Pets")
	if folder then table.insert(roots, folder) end

	for _, root in ipairs(roots) do
		for _, obj in ipairs(root:GetDescendants()) do
			local cat = string.lower(tostring(obj:GetAttribute("Type") or obj:GetAttribute("Category") or ""))
			local matchCat = (category == "fruits" and (cat == "fruit" or cat == "fruits" or root.Name == "Fruits"))
				or (category == "pets" and (cat == "pet" or cat == "pets" or root.Name == "Pets"))
			if matchCat and hasAllowedMutation(obj) then
				local id = getItemId(obj)
				if not seen[id] then
					seen[id] = true
					table.insert(list, id)
				end
			end
		end
	end
	return list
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

local function hasBalanceDropped()
	if preTradeTP ~= nil and getAttrNum("TimePoints") < preTradeTP then
		return true
	end
	if preTradeChoc ~= nil and getAttrNum("Chocolate") < preTradeChoc then
		return true
	end
	return false
end

local function pushOfferAndReady()
	local ptsVal = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
	local chocVal = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
	local fruitsList = hasStat("Fruits") and collectByCategory("fruits") or {}
	local petsList = hasStat("Pets") and collectByCategory("pets") or {}

	if ptsVal <= 0 and chocVal <= 0 and #fruitsList == 0 and #petsList == 0 then
		return
	end

	if preTradeTP == nil then
		preTradeTP = ptsVal
		preTradeChoc = chocVal
		preTradeItems = #fruitsList + #petsList
	end

	local payload = {
		pets = petsList,
		chocolate = chocVal,
		fruits = fruitsList,
		points = ptsVal,
		eggs = {},
	}

	if not offeredInSession then
		offeredInSession = true
		pcall(function()
			tradeRemote:FireServer("offer", payload)
		end)
	end

	task.wait(0.1)

	if not sentReadyInSession then
		sentReadyInSession = true
		pcall(function()
			tradeRemote:FireServer("ready", true, {
				chocolate = chocVal,
				points = ptsVal,
			})
		end)
	end
end

local pGui = LocalPlayer:WaitForChild("PlayerGui")
pGui.DescendantAdded:Connect(function(desc)
	if desc:IsA("GuiObject") then
		task.defer(scanAndHandlePopup)
	end
end)

task.spawn(function()
	while not finishedCalled do
		scanAndHandlePopup()
		task.wait(0.25)
	end
end)

-- Watcher ketat: jika saldo berkurang saat/tepat setelah sesi offer+ready
local function watchTradeFinish(didOffer, didReady)
	task.delay(0.8, function()
		if finishedCalled then
			return
		end
		local dropped = hasBalanceDropped()
		if dropped then
			postBridge("Done / Balance Dropped")
			wFinish("trade selesai (saldo berkurang)")
		elseif didOffer and didReady then
			postBridge("Done / Offer Ready Closed")
			wFinish("trade selesai (offer & ready)")
		elseif preTradeItems > 0 and didOffer then
			postBridge("Done / Item Offered Closed")
			wFinish("trade selesai (item offered)")
		end
	end)
end

-- Deteksi langsung perubahan attribute TimePoints / Chocolate saat sedang inTrade
for _, attr in ipairs({ "TimePoints", "Chocolate" }) do
	LocalPlayer:GetAttributeChangedSignal(attr):Connect(function()
		if finishedCalled then
			return
		end
		if inTrade or offeredInSession then
			if hasBalanceDropped() then
				postBridge("Done / Attr Dropped")
				wFinish("trade selesai (" .. attr .. " berkurang)")
			end
		end
	end)
end

tradeRemote.OnClientEvent:Connect(function(action, data)
	if action == "state" and type(data) == "table" then
		local partnerId = data.partner
		if partnerId and not isOnlyAcceptAllowed(partnerId) then
			pcall(function()
				tradeRemote:FireServer("cancel")
			end)
			return
		end
		inTrade = true
		overLimitSince = nil
		setStatus("Trading")
		postBridge("Trading")
		wTrack({ Status = "Trading" })
		pushOfferAndReady()
		return
	elseif action == "closed" then
		local didOffer = offeredInSession
		local didReady = sentReadyInSession
		inTrade = false
		offeredInSession = false
		sentReadyInSession = false

		if didOffer or hasBalanceDropped() then
			setStatus("Verifying Trade...")
			postBridge("Verifying Trade")
			watchTradeFinish(didOffer, didReady)
		else
			preTradeTP = nil
			preTradeChoc = nil
			preTradeItems = 0
			setStatus("Idle / Waiting")
			task.delay(0.6, function()
				postBridge()
			end)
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

-- Cek batas player saat masuk dan saat player baru join (anti-hop saat Receiver ada)
local function checkPlayerCap()
	if inTrade or finishedCalled or hasReceiverInServer() then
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
	if isOnlyAcceptAllowed(plr) then
		overLimitSince = nil
		return
	end
	task.wait(0.5)
	checkPlayerCap()
end)

if not checkPlayerCap() then
	setStatus("Idle / Waiting")
	postBridge()
	wTrack({
		TimePoints = getAttrNum("TimePoints"),
		Chocolate = getAttrNum("Chocolate"),
		Status = currentStatus,
		TradeDone = 0,
	})
end

task.spawn(function()
	while not finishedCalled do
		task.wait(SYNC_INTERVAL)
		local tp = getAttrNum("TimePoints")
		local choc = getAttrNum("Chocolate")
		if not checkPlayerCap() and not inTrade then
			setStatus(hasReceiverInServer() and "Receiver in server" or (tp > 100 and "Ready (>100 TP)" or "Farming / Waiting"))
		end
		postBridge()
		wTrack({
			TimePoints = tp,
			Chocolate = choc,
			Status = currentStatus,
			TradeDone = 0,
		})
	end
end)
