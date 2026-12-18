l-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER (MAX 6 PLAYERS HOP + STAY + BRIDGE)
-- FRUITS BY MUTATION | PETS BY RARITY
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
local FRUIT_MUTATION_FILTER = Config.FruitMutationFilter or Config.MutationFilter or { "Astral", "Divine", "Glitch" }
local PET_RARITY_FILTER = Config.PetRarityFilter or Config.RarityFilter or { "Astral", "Divine", "Glitch" }
local MAX_PLAYERS = tonumber(Config.MaxPlayers) or 6
local RESERVED_SLOTS = tonumber(Config.ReservedSlots) or 0
local HOP_CONFIRM_DELAY = tonumber(Config.HopConfirmDelay) or 2.5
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
local overLimitSince = nil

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
	if teleportBusy then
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

-- ── Scanner Fruits (Mutation) & Pets (Rarity) ──────
local function getValueChildString(inst, names)
	for _, n in ipairs(names) do
		local child = inst:FindFirstChild(n)
		if child and child:IsA("ValueBase") then
			local v = tostring(child.Value or "")
			if v ~= "" then
				return v
			end
		end
	end
	return ""
end

local function getItemMeta(inst, keys)
	for _, k in ipairs(keys) do
		local attr = inst:GetAttribute(k)
		if attr ~= nil and tostring(attr) ~= "" then
			return tostring(attr)
		end
	end
	local val = getValueChildString(inst, keys)
	if val ~= "" then
		return val
	end
	return ""
end

local function extractItemId(inst)
	local id = inst:GetAttribute("UUID") or inst:GetAttribute("Id") or inst:GetAttribute("ID") or inst:GetAttribute("Guid")
	if id ~= nil and tostring(id) ~= "" then
		return tostring(id)
	end
	local idVal = getValueChildString(inst, { "UUID", "Id", "ID", "Guid" })
	if idVal ~= "" then
		return idVal
	end
	return inst.Name
end

local function collectFilteredItems(category)
	local results = {}
	local seen = {}

	local containers = {}
	local backpack = LocalPlayer:FindFirstChild("Backpack")
	if backpack then table.insert(containers, backpack) end
	if LocalPlayer.Character then table.insert(containers, LocalPlayer.Character) end

	for _, folderName in ipairs(category == "fruits" and { "Fruits", "FruitInventory", "Inventory" } or { "Pets", "PetInventory", "Inventory" }) do
		local f = LocalPlayer:FindFirstChild(folderName)
		if f then table.insert(containers, f) end
	end

	local filterList = (category == "fruits") and FRUIT_MUTATION_FILTER or PET_RARITY_FILTER
	local metaKeys = (category == "fruits")
		and { "Mutation", "Mutations", "Variant", "Trait" }
		or { "Rarity", "Tier", "Rank" }

	for _, root in ipairs(containers) do
		for _, item in ipairs(root:GetDescendants()) do
			local isCandidate = false
			if item:IsA("Tool") or item:IsA("Folder") or item:IsA("Configuration") or item:IsA("StringValue") then
				local lowerName = string.lower(item.Name)
				local itemType = string.lower(tostring(item:GetAttribute("Type") or item:GetAttribute("Category") or ""))
				if category == "fruits" then
					isCandidate = (itemType == "fruit" or itemType == "fruits" or root.Name == "Fruits" or string.find(lowerName, "fruit", 1, true) ~= nil)
				else
					isCandidate = (itemType == "pet" or itemType == "pets" or root.Name == "Pets" or string.find(lowerName, "pet", 1, true) ~= nil)
				end
			end

			if isCandidate then
				local metaVal = getItemMeta(item, metaKeys)
				if listMatches(filterList, metaVal) then
					local id = extractItemId(item)
					local key = string.lower(id .. "|" .. metaVal)
					if not seen[key] then
						seen[key] = true
						table.insert(results, id)
					end
				end
			end
		end
	end

	return results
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

local function pushOfferAndReady()
	local ptsVal = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
	local chocVal = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
	local fruitsList = hasStat("Fruits") and collectFilteredItems("fruits") or {}
	local petsList = hasStat("Pets") and collectFilteredItems("pets") or {}

	if ptsVal <= 0 and chocVal <= 0 and #fruitsList == 0 and #petsList == 0 then
		return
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
				fruits = fruitsList,
				pets = petsList,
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
		inTrade = true
		overLimitSince = nil
		setStatus("Trading")
		postBridge("Trading")
		pushOfferAndReady()
		return
	elseif action == "closed" then
		inTrade = false
		offeredInSession = false
		sentReadyInSession = false
		setStatus("Idle / Waiting")
		task.delay(0.6, function()
			postBridge()
		end)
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
	postBridge()
end

task.spawn(function()
	while true do
		task.wait(SYNC_INTERVAL)
		if not checkPlayerCap() and not inTrade then
			if hasReceiverInServer() then
				setStatus("Receiver in server")
			else
				setStatus(getAttrNum("TimePoints") > 100 and "Ready (>100 TP)" or "Farming / Waiting")
			end
		end
		postBridge()
	end
end)
