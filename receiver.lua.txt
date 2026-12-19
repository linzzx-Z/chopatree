-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER (ONLY JOIN SENDER JOBID)
-- LOCK BY BRIDGE FRUITSCOUNT | SINGLE ORANGE WEBHOOK + LIVE CONSOLE SYNC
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
local GIANT_MIN = tonumber(Config.GiantMin) or 0
local MAX_FRUITS_PER_TRADE = math.max(1, tonumber(Config.MaxFruitsPerTrade) or 8)

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

local function toLuaStringArray(tbl)
	local out = {}
	for _, v in ipairs(tbl) do
		table.insert(out, string.format("%q", tostring(v)))
	end
	return "{ " .. table.concat(out, ", ") .. " }"
end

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
	MinPoints = %s,
	AutoTrade = %s,
	AllowedSenders = %s,
	AutoAccept = %s,
	PollInterval = %s,
	FpsCap = %s,
	HopCooldown = %s,
	GiantMin = %s,
	MaxFruitsPerTrade = %s,
}
loadstring(game:HttpGet("https://raw.githubusercontent.com/linzzx-Z/chopatree/refs/heads/main/receiver.lua"))()
]],
		BRIDGE_URL,
		WEBHOOK_URL,
		tostring(MIN_POINTS),
		toLuaStringArray(AUTO_TRADE),
		toLuaStringArray(ALLOWED_SENDERS),
		tostring(AUTO_ACCEPT),
		tostring(POLL_INTERVAL),
		tostring(FPS_CAP),
		tostring(HOP_COOLDOWN),
		tostring(GIANT_MIN),
		tostring(MAX_FRUITS_PER_TRADE)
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
local lastFruitsBreakdown = nil
local tradeStartHolding = nil
local sentReady = false
local teleportBusy = false

local lockedSenderName = nil
local postTradeWaitUntil = 0
local emptyTradeStreak = {}
local skipSenderUntil = {}

local function nowUnix()
	return os.time()
end

local function formatNumber(n)
	local num = math.floor(tonumber(n) or 0)
	local sign = num < 0 and "-" or ""
	local s = tostring(math.abs(num))
	local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if formatted:sub(1, 1) == "," then
		formatted = formatted:sub(2)
	end
	return sign .. formatted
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

local function isSenderSkipped(name)
	local key = string.lower(tostring(name or ""))
	local exp = skipSenderUntil[key]
	if not exp then
		return false
	end
	if nowUnix() >= exp then
		skipSenderUntil[key] = nil
		return false
	end
	return true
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

local function getGiantPercentFromName(nameStr)
	local pctStr = string.match(string.lower(tostring(nameStr or "")), "giant%s*%+?%s*(%d+%.?%d*)%%")
	if pctStr then
		return tonumber(pctStr) or 0
	end
	return 0
end

local function matchesGiantRuleFromName(nameStr)
	local pct = getGiantPercentFromName(nameStr)
	if GIANT_MIN > 0 then
		return pct >= GIANT_MIN
	end
	return pct > 0
end

local function parseFruitBreakdown(list)
	local bd = { Divine = 0, Astral = 0, Glitch = 0, Giant = 0 }
	local readable = 0
	if type(list) ~= "table" then
		return bd, 0
	end

	for _, f in ipairs(list) do
		if typeof(f) == "Instance" and f:IsA("Tool") then
			readable = readable + 1
			local mut = string.lower(tostring(f:GetAttribute("Mutation") or ""))
			if mut == "divine" then
				bd.Divine = bd.Divine + 1
			elseif mut == "astral" then
				bd.Astral = bd.Astral + 1
			elseif mut == "glitch" then
				bd.Glitch = bd.Glitch + 1
			end
			if matchesGiantRuleFromName(f.Name) then
				bd.Giant = bd.Giant + 1
			end
		elseif type(f) == "table" then
			local mut = string.lower(tostring(f.Mutation or f.mutation or ""))
			local nm = tostring(f.Name or f.name or f.label or f.text or "")
			if mut ~= "" or nm ~= "" then
				readable = readable + 1
				if mut == "divine" then
					bd.Divine = bd.Divine + 1
				elseif mut == "astral" then
					bd.Astral = bd.Astral + 1
				elseif mut == "glitch" then
					bd.Glitch = bd.Glitch + 1
				end
				if matchesGiantRuleFromName(nm) then
					bd.Giant = bd.Giant + 1
				end
			end
		end
	end

	return bd, readable
end

local function countHoldingFruitsSummary()
	local counts = { Divine = 0, Astral = 0, Glitch = 0, Giant = 0 }
	local seen = {}
	local matchedTotal = 0
	local roots = { LocalPlayer:FindFirstChild("Backpack"), LocalPlayer.Character }

	for _, root in ipairs(roots) do
		if root then
			for _, item in ipairs(root:GetChildren()) do
				if item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil then
					local uid = tostring(item:GetAttribute("Uid") or item:GetDebugId())
					if not seen[uid] then
						seen[uid] = true
						local matched = false
						local mut = string.lower(tostring(item:GetAttribute("Mutation") or ""))
						if mut == "divine" then
							counts.Divine = counts.Divine + 1
							matched = true
						elseif mut == "astral" then
							counts.Astral = counts.Astral + 1
							matched = true
						elseif mut == "glitch" then
							counts.Glitch = counts.Glitch + 1
							matched = true
						end
						if matchesGiantRuleFromName(item.Name) then
							counts.Giant = counts.Giant + 1
							matched = true
						end
						if matched then
							matchedTotal = matchedTotal + 1
						end
					end
				end
			end
		end
	end

	return counts, matchedTotal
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

	local mutCounts, mutTotal = countHoldingFruitsSummary()

	local payload = {
		role = "receiver",
		username = LocalPlayer.Name,
		userId = LocalPlayer.UserId,
		placeId = game.PlaceId,
		jobId = tostring(game.JobId),
		timePoints = getHolding("TimePoints"),
		chocolate = getHolding("Chocolate"),
		fruitsCount = mutTotal,
		divine = mutCounts.Divine,
		astral = mutCounts.Astral,
		glitch = mutCounts.Glitch,
		giant = mutCounts.Giant,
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

local function postLatestTrade(senderName, pts, choc, fruitsCount, fruitsBreakdown)
	if BRIDGE_URL == "" or not requestFunc then
		return
	end
	if pts <= 0 and choc <= 0 and fruitsCount <= 0 then
		return
	end

	local bd = fruitsBreakdown or {}
	local payload = {
		role = "trade",
		sender = tostring(senderName or "Unknown"),
		receiver = LocalPlayer.Name,
		points = pts,
		chocolate = choc,
		fruitsCount = fruitsCount,
		divine = tonumber(bd.Divine) or 0,
		astral = tonumber(bd.Astral) or 0,
		glitch = tonumber(bd.Glitch) or 0,
		giant = tonumber(bd.Giant) or 0,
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

local function sendCombinedWebhook(pts, choc, fruitsCount, fruitsBreakdown, senderName)
	if WEBHOOK_URL == "" or not requestFunc then
		return
	end

	local receivedLines = {}
	if hasStat("TimePoints") and pts > 0 then
		table.insert(receivedLines, "⏱️ TimePoints: **+" .. formatNumber(pts) .. "**")
	end
	if hasStat("Chocolate") and choc > 0 then
		table.insert(receivedLines, "🍫 Chocolate: **+" .. formatNumber(choc) .. "**")
	end
	if hasStat("Fruits") and fruitsCount > 0 then
		local line = "🍎 Fruits: **+" .. formatNumber(fruitsCount) .. "**"
		if type(fruitsBreakdown) == "table" then
			local parts = {}
			if (fruitsBreakdown.Divine or 0) > 0 then table.insert(parts, "Divine: " .. fruitsBreakdown.Divine) end
			if (fruitsBreakdown.Astral or 0) > 0 then table.insert(parts, "Astral: " .. fruitsBreakdown.Astral) end
			if (fruitsBreakdown.Glitch or 0) > 0 then table.insert(parts, "Glitch: " .. fruitsBreakdown.Glitch) end
			if (fruitsBreakdown.Giant or 0) > 0 then table.insert(parts, "Giant: " .. fruitsBreakdown.Giant) end
			if #parts > 0 then
				line = line .. " _(" .. table.concat(parts, " • ") .. ")_"
			end
		end
		table.insert(receivedLines, line)
	end

	if #receivedLines == 0 then
		return
	end

	local mutCounts, mutTotal = countHoldingFruitsSummary()
	local holdingFruitsText = string.format(
		"**Total: %s**\n✨ Divine: **%s** • 🌌 Astral: **%s** • ⚡ Glitch: **%s** • 🗿 Giant: **%s**",
		formatNumber(mutTotal),
		formatNumber(mutCounts.Divine),
		formatNumber(mutCounts.Astral),
		formatNumber(mutCounts.Glitch),
		formatNumber(mutCounts.Giant)
	)
	local balanceText = string.format(
		"⏱️ TimePoints: **%s** • 🍫 Chocolate: **%s**",
		formatNumber(getHolding("TimePoints")),
		formatNumber(getHolding("Chocolate"))
	)

	local payload = {
		["embeds"] = {{
			["title"] = "📦 Trade Received",
			["color"] = 16744192, -- #FF7F00 (Orange)
			["fields"] = {
				{
					["name"] = "Sender",
					["value"] = "`" .. tostring(senderName or "Unknown") .. "`",
					["inline"] = true,
				},
				{
					["name"] = "Receiver",
					["value"] = "`" .. LocalPlayer.Name .. "`",
					["inline"] = true,
				},
				{
					["name"] = "🎁 Received This Trade",
					["value"] = table.concat(receivedLines, "\n"),
					["inline"] = false,
				},
				{
					["name"] = "🎒 Now Holding (Fruits)",
					["value"] = holdingFruitsText,
					["inline"] = false,
				},
				{
					["name"] = "💰 Current Balance",
					["value"] = balanceText,
					["inline"] = false,
				},
			},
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
			local fruitsCnt = tonumber(entry.fruitsCount) or 0
			if uname ~= "" and isTargetAllowed(uname) and not isSenderSkipped(uname) and (tp > MIN_POINTS or fruitsCnt > 0) then
				entry.timePoints = tp
				entry.fruitsCount = fruitsCnt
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
		if not inTrade then
			tradeStartHolding = countHoldingFruitsSummary()
		end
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
		if fruitsCnt > 0 then
			lastFruitsCount = fruitsCnt
			local bd, readable = parseFruitBreakdown(theirs.fruits)
			if readable > 0 then
				lastFruitsBreakdown = bd
			end
		end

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
		local snapPartner = activePartner
		local snapPartnerName = activePartnerName
		local snapPts = lastPoints
		local snapChoc = lastChocolate
		local snapFruits = lastFruitsCount
		local snapBreakdown = lastFruitsBreakdown
		local snapStartHolding = tradeStartHolding

		inTrade = false
		activePartner = nil
		activePartnerName = nil
		lastPoints = 0
		lastChocolate = 0
		lastFruitsCount = 0
		lastFruitsBreakdown = nil
		tradeStartHolding = nil
		sentReady = false
		postTradeWaitUntil = os.clock() + 2.2

		if snapPartner or snapPartnerName then
			local partnerPlayer = resolvePlayer(snapPartner)
			local senderName = (partnerPlayer and partnerPlayer.Name) or snapPartnerName or tostring(snapPartner)
			if not partnerPlayer or isTargetAllowed(partnerPlayer) then
				local key = string.lower(senderName)
				if senderName ~= "" and senderName ~= "nil" then
					if snapPts == 0 and snapChoc == 0 and snapFruits == 0 then
						emptyTradeStreak[key] = (emptyTradeStreak[key] or 0) + 1
						if emptyTradeStreak[key] >= 2 then
							skipSenderUntil[key] = nowUnix() + 30
							if lockedSenderName and string.lower(lockedSenderName) == key then
								lockedSenderName = nil
							end
						end
					else
						emptyTradeStreak[key] = 0
						skipSenderUntil[key] = nil
					end
				end

				task.spawn(function()
					task.wait(0.4)
					if snapFruits > 0 and not snapBreakdown and snapStartHolding then
						local after = countHoldingFruitsSummary()
						snapBreakdown = {
							Divine = math.max(0, after.Divine - snapStartHolding.Divine),
							Astral = math.max(0, after.Astral - snapStartHolding.Astral),
							Glitch = math.max(0, after.Glitch - snapStartHolding.Glitch),
							Giant = math.max(0, after.Giant - snapStartHolding.Giant),
						}
					end
					sendCombinedWebhook(snapPts, snapChoc, snapFruits, snapBreakdown, senderName)
					postLatestTrade(senderName, snapPts, snapChoc, snapFruits, snapBreakdown)
					postReceiverStatus("Trade finished, syncing bridge", lockedSenderName or "")
				end)
			end
		end

		postReceiverStatus("Trade finished, syncing bridge", lockedSenderName or "")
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
	postReceiverStatus(
		string.format("Joining JobId (%s TP | %d Fruits)", formatNumber(senderEntry.timePoints or 0), tonumber(senderEntry.fruitsCount) or 0),
		senderName
	)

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
		if os.clock() < postTradeWaitUntil then
			task.wait(0.25)
			continue
		end

		local myJobId = tostring(game.JobId or "")
		local candidates = fetchEligibleSenders()

		if #candidates == 0 then
			lockedSenderName = nil
			postReceiverStatus("Idle (No sender > " .. tostring(MIN_POINTS) .. " TP / Fruits)", "")
		else
			local localSender = nil
			local localEntry = nil

			if lockedSenderName then
				local lockKey = string.lower(lockedSenderName)
				for _, entry in ipairs(candidates) do
					local uname = tostring(entry.username or "")
					if string.lower(uname) == lockKey then
						local plr = Players:FindFirstChild(uname)
						if plr and plr.Parent and isTargetAllowed(plr) then
							localSender = plr
							localEntry = entry
						end
						break
					end
				end
				if not localSender then
					lockedSenderName = nil
				end
			end

			if not localSender then
				for _, entry in ipairs(candidates) do
					local uname = tostring(entry.username or "")
					local plr = Players:FindFirstChild(uname)
					if plr and plr.Parent and isTargetAllowed(plr) then
						if not localSender or (entry.fruitsCount or 0) > (localEntry.fruitsCount or 0) then
							localSender = plr
							localEntry = entry
						end
					end
				end
			end

			if localSender and localEntry then
				local senderName = tostring(localEntry.username or "")
				if (localEntry.fruitsCount or 0) > 0 then
					lockedSenderName = senderName
				end

				postReceiverStatus(
					string.format("Walking to sender (%s TP | %d Fruits)", formatNumber(localEntry.timePoints or 0), localEntry.fruitsCount or 0),
					senderName
				)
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

	task.wait(lockedSenderName and math.min(POLL_INTERVAL, 2) or POLL_INTERVAL)
end
