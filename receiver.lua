-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER (ONLY JOIN SENDER JOBID)
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().ReceiverConfig or {}

local BRIDGE_URL = Config.BridgeUrl or ""
local WEBHOOK_URL = Config.Webhook or ""
local MIN_POINTS = tonumber(Config.MinPoints) or 100
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate", "Fruits" }
local ALLOWED_SENDERS = Config.AllowedSenders or {}
local AUTO_ACCEPT = (Config.AutoAccept ~= false)
local POLL_INTERVAL = tonumber(Config.PollInterval) or 5
local FPS_CAP = tonumber(Config.FpsCap) or 30
local HOP_COOLDOWN = tonumber(Config.HopCooldown) or 35

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

-- Simpan state lintas teleport di getgenv() agar tidak reset saat queue_on_teleport jalan
getgenv()._ReceiverRuntime = getgenv()._ReceiverRuntime or {
	attemptedJobs = {},
	lastTeleportUnix = 0,
}
local Runtime = getgenv()._ReceiverRuntime

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local queueTeleport = (type(queue_on_teleport) == "function" and queue_on_teleport)
	or (syn and type(syn.queue_on_teleport) == "function" and syn.queue_on_teleport)
	or (fluxus and type(fluxus.queue_on_teleport) == "function" and fluxus.queue_on_teleport)

if queueTeleport and BRIDGE_URL ~= "" then
	local bootstrap = string.format([[
getgenv().ReceiverConfig = {
	BridgeUrl = %q,
	Webhook = %q,
	MinPoints = %d,
	AutoTrade = %s,
	AllowedSenders = %s,
	AutoAccept = %s,
	PollInterval = %d,
	FpsCap = %d,
	HopCooldown = %d,
}
loadstring(game:HttpGet("https://raw.githubusercontent.com/linzzx-Z/chopatree/refs/heads/main/receiver.lua"))()
]],
		BRIDGE_URL,
		WEBHOOK_URL,
		MIN_POINTS,
		HttpService:JSONEncode(AUTO_TRADE),
		HttpService:JSONEncode(ALLOWED_SENDERS),
		tostring(AUTO_ACCEPT),
		POLL_INTERVAL,
		FPS_CAP,
		HOP_COOLDOWN
	)
	pcall(queueTeleport, bootstrap)
end

local currentStatus = "Starting"
local currentTargetSender = ""
local inTrade = false
local activePartner = nil
local activePartnerName = nil
local lastPoints = 0
local lastChocolate = 0
local lastFruitsCount = 0
local sentReady = false
local teleportBusy = false

local function nowUnix()
	return os.time()
end

local function isValidJobId(jid)
	if type(jid) ~= "string" then
		return false
	end
	local clean = jid:gsub("%s+", "")
	return #clean >= 10
end

local function isJobOnCooldown(jid)
	local key = tostring(jid or "")
	local exp = Runtime.attemptedJobs[key]
	if not exp then
		return false
	end
	if nowUnix() >= exp then
		Runtime.attemptedJobs[key] = nil
		return false
	end
	return true
end

local function markJobAttempted(jid, seconds)
	if isValidJobId(jid) then
		Runtime.attemptedJobs[tostring(jid)] = nowUnix() + (seconds or HOP_COOLDOWN)
	end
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

local function getHolding(attrName)
	local val = LocalPlayer:GetAttribute(attrName)
	if typeof(val) == "number" then
		return val
	end
	return tonumber(val) or 0
end

local function countHoldingFruitsByMutation()
	local counts = { Divine = 0, Astral = 0, Glitch = 0 }
	local seen = {}
	local roots = { LocalPlayer:FindFirstChild("Backpack"), LocalPlayer.Character }

	for _, root in ipairs(roots) do
		if root then
			for _, item in ipairs(root:GetChildren()) do
				if item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil then
					local uid = tostring(item:GetAttribute("Uid") or item:GetDebugId())
					if not seen[uid] then
						seen[uid] = true
						local mut = string.lower(tostring(item:GetAttribute("Mutation") or ""))
						if mut == "divine" then
							counts.Divine += 1
						elseif mut == "astral" then
							counts.Astral += 1
						elseif mut == "glitch" then
							counts.Glitch += 1
						end
					end
				end
			end
		end
	end

	local total = counts.Divine + counts.Astral + counts.Glitch
	return counts, total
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

local function isTargetAllowed(playerOrName)
	local nameStr = ""
	local uidNum = nil
	if typeof(playerOrName) == "Instance" and playerOrName:IsA("Player") then
		if playerOrName == LocalPlayer then return false end
		nameStr = playerOrName.Name
		uidNum = playerOrName.UserId
	else
		nameStr = tostring(playerOrName or "")
		uidNum = tonumber(playerOrName)
	end

	if #ALLOWED_SENDERS == 0 then
		return nameStr ~= ""
	end
	for _, entry in ipairs(ALLOWED_SENDERS) do
		local s = tostring(entry)
		if (uidNum and tonumber(s) == uidNum) or (nameStr ~= "" and string.lower(s) == string.lower(nameStr)) then
			return true
		end
	end
	return false
end

local function postReceiverStatus(statusText, targetName)
	if statusText then currentStatus = tostring(statusText) end
	if targetName ~= nil then currentTargetSender = tostring(targetName) end

	if BRIDGE_URL == "" or not requestFunc then
		return
	end

	local payload = {
		role = "receiver",
		username = LocalPlayer.Name,
		userId = LocalPlayer.UserId,
		placeId = game.PlaceId,
		jobId = tostring(game.JobId),
		timePoints = getHolding("TimePoints"),
		chocolate = getHolding("Chocolate"),
		playersCount = #Players:GetPlayers(),
		targetSender = currentTargetSender,
		status = currentStatus,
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

local function sendCombinedWebhook(pts, choc, fruitsCount, senderName)
	if WEBHOOK_URL == "" or not requestFunc then
		return
	end
	if pts <= 0 and choc <= 0 and fruitsCount <= 0 then
		return
	end

	local receivedParts = {}
	if hasStat("TimePoints") and pts > 0 then
		table.insert(receivedParts, "TimePoints (x" .. tostring(pts) .. ")")
	end
	if hasStat("Chocolate") and choc > 0 then
		table.insert(receivedParts, "Chocolate (x" .. tostring(choc) .. ")")
	end
	if hasStat("Fruits") and fruitsCount > 0 then
		table.insert(receivedParts, "Fruits (x" .. tostring(fruitsCount) .. ")")
	end
	if #receivedParts == 0 then
		return
	end

	local mutCounts, mutTotal = countHoldingFruitsByMutation()
	local holdingText = string.format(
		"Total: %d (Divine: %d | Astral: %d | Glitch: %d)",
		mutTotal, mutCounts.Divine, mutCounts.Astral, mutCounts.Glitch
	)

	local payload = {
		["embeds"] = {{
			["title"] = "📥 TRADE RECEIVED!",
			["color"] = 3066993,
			["description"] = string.format(
				"**Sender:** `%s`\n**Receiver:** `%s`\n**Received:** `%s`\n**Now Holding:** `%s`",
				senderName or "Unknown",
				LocalPlayer.Name,
				table.concat(receivedParts, " • "),
				holdingText
			),
			["footer"] = {
				["text"] = "Chop a Tree Auto Trade • " .. LocalPlayer.Name,
			},
			["timestamp"] = DateTime.now():ToIsoDate(),
		}},
	}

	pcall(function()
		requestFunc({
			Url = WEBHOOK_URL,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = HttpService:JSONEncode(payload),
		})
	end)
end

local function fetchEligibleSenders()
	if BRIDGE_URL == "" or not requestFunc then
		return {}
	end

	local sep = string.find(BRIDGE_URL, "?", 1, true) and "&" or "?"
	local url = string.format("%s%sformat=json&minPoints=%d", BRIDGE_URL, sep, MIN_POINTS)

	local ok, res = pcall(function()
		return requestFunc({
			Url = url,
			Method = "GET",
		})
	end)

	if not ok or not res or type(res.Body) ~= "string" or res.Body == "" then
		return {}
	end

	local trimmed = res.Body:match("^%s*(.-)%s*$") or ""
	if trimmed:sub(1, 1) == "<" then
		warn("[Receiver] Respons bukan JSON (HTML terdeteksi)")
		return {}
	end

	local decodedOk, data = pcall(function()
		return HttpService:JSONDecode(trimmed)
	end)

	if not decodedOk or type(data) ~= "table" or data.ok ~= true or type(data.eligibleSenders) ~= "table" then
		return {}
	end

	local filtered = {}
	for _, entry in ipairs(data.eligibleSenders) do
		if type(entry) == "table" and isValidJobId(entry.jobId) then
			local uname = tostring(entry.username or "")
			local tp = tonumber(entry.timePoints) or 0
			if uname ~= "" and tp > MIN_POINTS and isTargetAllowed(uname) then
				table.insert(filtered, entry)
			end
		end
	end
	return filtered
end

local function getRoot(char)
	return char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChildWhichIsA("BasePart"))
end

local function walkToPlayer(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent then
		return false
	end

	local myChar = LocalPlayer.Character
	local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
	local myRoot = getRoot(myChar)
	local targetChar = targetPlayer.Character
	local targetRoot = targetChar and getRoot(targetChar)

	if not myHum or not myRoot or not targetRoot then
		return false
	end

	if (myRoot.Position - targetRoot.Position).Magnitude <= 6 then
		return true
	end

	local path = PathfindingService:CreatePath({
		AgentRadius = 2,
		AgentHeight = 5,
		AgentCanJump = true,
	})

	local ok = pcall(function()
		path:ComputeAsync(myRoot.Position, targetRoot.Position)
	end)

	local deadline = os.clock() + 10

	if ok and path.Status == Enum.PathStatus.Success then
		for _, wp in ipairs(path:GetWaypoints()) do
			if inTrade or not targetPlayer.Parent or os.clock() > deadline then
				break
			end
			myChar = LocalPlayer.Character
			myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
			myRoot = getRoot(myChar)
			targetChar = targetPlayer.Character
			targetRoot = targetChar and getRoot(targetChar)
			if not myHum or not myRoot or not targetRoot then
				return false
			end
			if (myRoot.Position - targetRoot.Position).Magnitude <= 6 then
				return true
			end

			myHum:MoveTo(wp.Position)
			if wp.Action == Enum.PathWaypointAction.Jump then
				myHum.Jump = true
			end

			local moved = false
			local conn = myHum.MoveToFinished:Connect(function()
				moved = true
			end)
			local stepStart = os.clock()
			while not moved and (os.clock() - stepStart) < 2.5 and not inTrade do
				task.wait(0.05)
			end
			conn:Disconnect()
		end
	else
		myHum:MoveTo(targetRoot.Position)
		local moved = false
		local conn = myHum.MoveToFinished:Connect(function()
			moved = true
		end)
		local stepStart = os.clock()
		while not moved and (os.clock() - stepStart) < 3 and not inTrade do
			task.wait(0.05)
		end
		conn:Disconnect()
	end

	myRoot = getRoot(LocalPlayer.Character)
	targetRoot = getRoot(targetPlayer.Character)
	return (myRoot and targetRoot and (myRoot.Position - targetRoot.Position).Magnitude <= 9) or false
end

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local function sendTradeRequestTo(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent then
		return
	end

	local triggeredPrompt = false
	if typeof(fireproximityprompt) == "function" and targetPlayer.Character then
		for _, desc in ipairs(targetPlayer.Character:GetDescendants()) do
			if desc:IsA("ProximityPrompt") then
				pcall(function()
					fireproximityprompt(desc)
				end)
				triggeredPrompt = true
				break
			end
		end
	end

	pcall(function()
		tradeRemote:FireServer("request", targetPlayer)
		tradeRemote:FireServer("request", targetPlayer.UserId)
		if not triggeredPrompt then
			tradeRemote:FireServer("invite", targetPlayer)
		end
	end)
end

tradeRemote.OnClientEvent:Connect(function(action, data)
	if action == "state" and type(data) == "table" then
		inTrade = true
		activePartner = data.partner
		local partnerPlayer = resolvePlayer(activePartner)
		if partnerPlayer then
			activePartnerName = partnerPlayer.Name
		elseif type(data.partnerName) == "string" and data.partnerName ~= "" then
			activePartnerName = data.partnerName
		elseif activePartner ~= nil and not activePartnerName then
			activePartnerName = tostring(activePartner)
		end

		postReceiverStatus("Trading", activePartnerName or "")

		local theirs = data.theirs or {}
		local pts = tonumber(theirs.points) or 0
		local choc = tonumber(theirs.chocolate) or 0
		local fruitsCnt = (type(theirs.fruits) == "table" and #theirs.fruits) or 0

		if pts > 0 then lastPoints = pts end
		if choc > 0 then lastChocolate = choc end
		if fruitsCnt > 0 then lastFruitsCount = fruitsCnt end

		if AUTO_ACCEPT and not data.readyMine and not sentReady then
			local validOffer = (hasStat("TimePoints") and pts > 0)
				or (hasStat("Chocolate") and choc > 0)
				or (hasStat("Fruits") and fruitsCnt > 0)
			if validOffer then
				sentReady = true
				pcall(function()
					tradeRemote:FireServer("ready", true, {
						chocolate = 0,
						points = 0,
					})
				end)
			end
		end
	elseif action == "closed" then
		if activePartner or activePartnerName then
			local partnerPlayer = resolvePlayer(activePartner)
			local senderName = (partnerPlayer and partnerPlayer.Name) or activePartnerName or tostring(activePartner)
			if not partnerPlayer or isTargetAllowed(partnerPlayer) then
				sendCombinedWebhook(lastPoints, lastChocolate, lastFruitsCount, senderName)
			end
		end
		inTrade = false
		activePartner = nil
		activePartnerName = nil
		lastPoints = 0
		lastChocolate = 0
		lastFruitsCount = 0
		sentReady = false
		postReceiverStatus("Trade finished, checking next", "")
	end
end)

TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if player == LocalPlayer then
		teleportBusy = false
		warn("[Receiver] Teleport ke JobId gagal:", tostring(teleportResult), tostring(errorMessage))
		postReceiverStatus("Teleport failed, staying put", "")
	end
end)

local function joinSenderJob(senderEntry)
	local myJobId = tostring(game.JobId or "")
	local targetPlaceId = tonumber(senderEntry.placeId) or game.PlaceId
	local targetJobId = tostring(senderEntry.jobId or "")
	local senderName = tostring(senderEntry.username or "Sender")

	if not isValidJobId(myJobId) or not isValidJobId(targetJobId) then
		return false
	end

	-- Hanya join jika JobId berbeda dengan server saat ini
	if myJobId == targetJobId then
		return false
	end

	if (nowUnix() - (Runtime.lastTeleportUnix or 0)) < HOP_COOLDOWN then
		return false
	end

	if isJobOnCooldown(targetJobId) or teleportBusy then
		return false
	end

	teleportBusy = true
	Runtime.lastTeleportUnix = nowUnix()
	markJobAttempted(targetJobId, HOP_COOLDOWN)
	postReceiverStatus("Joining JobId (" .. tostring(senderEntry.timePoints or 0) .. " TP)", senderName)

	local ok = pcall(function()
		TeleportService:TeleportToPlaceInstance(targetPlaceId, targetJobId, LocalPlayer)
	end)

	task.delay(10, function()
		teleportBusy = false
	end)

	return ok
end

postReceiverStatus("Auto-started", "")

while true do
	if not inTrade and not teleportBusy then
		local myJobId = tostring(game.JobId or "")
		local candidates = fetchEligibleSenders()

		if #candidates == 0 then
			postReceiverStatus("Idle (No sender > " .. tostring(MIN_POINTS) .. " TP)", "")
		else
			-- 1. Jika Sender target ada di server ini, fokus trade di server ini saja (jangan hop)
			local localSender = nil
			local localEntry = nil
			for _, entry in ipairs(candidates) do
				local senderName = tostring(entry.username or "")
				local plr = Players:FindFirstChild(senderName)
				if plr and plr.Parent and isTargetAllowed(plr) then
					localSender = plr
					localEntry = entry
					break
				end
			end

			if localSender and localEntry then
				local senderName = tostring(localEntry.username or "")
				postReceiverStatus("Walking to sender (" .. tostring(localEntry.timePoints or 0) .. " TP)", senderName)
				if walkToPlayer(localSender) and not inTrade then
					postReceiverStatus("Sending trade request", senderName)
					sendTradeRequestTo(localSender)

					local waitStart = os.clock()
					while not inTrade and (os.clock() - waitStart) < 3 do
						task.wait(0.1)
					end

					local tradeStart = os.clock()
					while inTrade and (os.clock() - tradeStart) < 20 do
						task.wait(0.1)
					end

					if inTrade and (os.clock() - tradeStart) >= 20 then
						inTrade = false
						sentReady = false
					end
				end
			else
				-- 2. Jika belum ada Sender target di server ini, join ke JobId Sender yang valid
				if (nowUnix() - (Runtime.lastTeleportUnix or 0)) >= HOP_COOLDOWN and isValidJobId(myJobId) then
					local joined = false
					for _, entry in ipairs(candidates) do
						local targetJobId = tostring(entry.jobId or "")
						if myJobId ~= targetJobId and not isJobOnCooldown(targetJobId) then
							if joinSenderJob(entry) then
								joined = true
								break
							end
						end
					end
					if not joined then
						postReceiverStatus("Waiting sender JobId / cooldown", candidates[1] and tostring(candidates[1].username) or "")
					end
				else
					postReceiverStatus("Staying in server (cooldown)", candidates[1] and tostring(candidates[1].username) or "")
				end
			end
		end
	end

	task.wait(POLL_INTERVAL)
end
