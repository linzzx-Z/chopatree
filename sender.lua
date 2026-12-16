-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER (STAY + AUTO ACCEPT + ONLY ACCEPT)
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().TradeConfig or {}

local PLACE_ID = Config.PlaceId or game.PlaceId
local JOB_ID = Config.JobId or ""
local ONLY_ACCEPT = Config.OnlyAccept or {}
local AUTO_TRADE = Config.AutoTrade or {}
local MAX_AMOUNT = Config.MaxAmount or 0
local FINISH_ON_DONE = (Config.FinishOnDone ~= false)
local FPS_CAP = Config.FpsCap or 5

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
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

local function getRawAmount(attrName)
	local raw = LocalPlayer:GetAttribute(attrName)
	local num = tonumber(raw) or 0
	return math.max(0, num)
end

local function getAmount(attrName)
	local num = getRawAmount(attrName)
	if MAX_AMOUNT and MAX_AMOUNT > 0 then
		return math.min(num, MAX_AMOUNT)
	end
	return num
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

local finishCalled = false
local function finishAccount(reason)
	if not FINISH_ON_DONE or finishCalled then
		return
	end
	finishCalled = true
	local ws = rawget(getgenv(), "WService") or rawget(getgenv(), "wservice") or rawget(_G, "WService") or rawget(_G, "wservice")
	if ws and type(ws.finish) == "function" then
		pcall(function()
			ws.finish(tostring(reason or "auto trade done"))
		end)
	end
end

local teleportBusy = false

TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if player == LocalPlayer then
		teleportBusy = false
		warn(string.format("[Sender] Gagal teleport (%s): %s", tostring(teleportResult), tostring(errorMessage)))
	end
end)

local function ensureTargetServer()
	if PLACE_ID and PLACE_ID > 0 and game.PlaceId ~= PLACE_ID then
		if not teleportBusy then
			teleportBusy = true
			pcall(function()
				TeleportService:Teleport(PLACE_ID, LocalPlayer)
			end)
			task.delay(6, function()
				teleportBusy = false
			end)
		end
		return false
	end

	if JOB_ID ~= "" and game.JobId ~= JOB_ID then
		if not teleportBusy then
			teleportBusy = true
			pcall(function()
				TeleportService:TeleportToPlaceInstance(PLACE_ID > 0 and PLACE_ID or game.PlaceId, JOB_ID, LocalPlayer)
			end)
			task.delay(6, function()
				teleportBusy = false
			end)
		end
		return false
	end

	return true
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

local inTrade = false
local hadActiveTrade = false
local tradeJustClosed = false
local offeredInSession = false
local sentReadyInSession = false
local done = false

local function pushOfferAndReady()
	local ptsVal = hasStat("TimePoints") and getAmount("TimePoints") or 0
	local chocVal = hasStat("Chocholate") and getAmount("Chocholate") or 0

	if ptsVal <= 0 and chocVal <= 0 then
		return
	end

	local payload = {
		pets = {},
		chocolate = chocVal,
		fruits = {},
		points = ptsVal,
		eggs = {}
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
				points = ptsVal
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
	while not done do
		scanAndHandlePopup()
		task.wait(0.2)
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
		hadActiveTrade = true
		tradeJustClosed = false
		pushOfferAndReady()
		return
	elseif action == "closed" then
		inTrade = false
		offeredInSession = false
		sentReadyInSession = false
		if hadActiveTrade then
			tradeJustClosed = true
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

print("[Sender] Aktif (Diam + OnlyAccept + Safe Finish)")

while not done do
	if not ensureTargetServer() then
		task.wait(2)
		continue
	end

	if tradeJustClosed and not inTrade then
		tradeJustClosed = false
		task.wait(1.2) -- beri waktu attribute ter-update setelah trade tertutup

		local remPts = hasStat("TimePoints") and getRawAmount("TimePoints") or 0
		local remChoc = hasStat("Chocholate") and getRawAmount("Chocholate") or 0

		if remPts <= 0 and remChoc <= 0 then
			done = true
			finishAccount("sent TimePoints and Chocholate")
			break
		else
			-- Masih ada sisa item: reset flag agar siap trade lagi dengan Receiver
			hadActiveTrade = false
		end
	end

	task.wait(0.25)
end
