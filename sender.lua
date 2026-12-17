-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER (RESERVED SLOT + STAY FOR RECEIVER + BRIDGE)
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
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate" }
local MAX_PLAYERS = tonumber(Config.MaxPlayers) or 6
local RESERVED_SLOTS = tonumber(Config.ReservedSlots) or 1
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

local function checkPlayerCap()
	-- 1. Sedang trade atau ada Receiver di server = JANGAN HOP
	if inTrade or hasReceiverInServer() then
		overLimitSince = nil
		return false
	end

	-- 2. Sisakan slot kosong untuk Receiver (contoh: MaxPlayers 6 - ReservedSlots 1 = batas aman 5)
	local safeLimit = math.max(1, MAX_PLAYERS - RESERVED_SLOTS)
	local allCount = #Players:GetPlayers()

	if allCount <= safeLimit then
		overLimitSince = nil
		return false
	end

	-- 3. Jeda konfirmasi cepat agar segera cari server yang pas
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
		hopServer("Players > " .. tostring(safeLimit) .. " (reserve slot)")
		return true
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
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	
