-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER v3 (ONLY JOIN SENDER JOBID)
-- UPDATE:
--   1. Fix nyangkut di pagar saat jalan / naik mount:
--      - AgentRadius/Height menyesuaikan mount + deteksi halangan depan (Raycast)
--      - Raycast otomatis mengabaikan part mount yg terhubung (Assembly/GetConnectedParts)
--      - forceJump (Humanoid.Jump + ChangeState + Space key) + nudgeUp AssemblyRootPart
--      - Stuck watchdog + dodge samping + auto repath
--   2. Webhook lebih simpel, bersih & tetap jelas (+ dedup & anti rate-limit 429)
--   3. GUI Pearl White → Soft Champagne Gold (bisa diperbesar, drag, minimize):
--      - 1 tombol toggle START / STOP AUTO TRADE (tersimpan across hop & rejoin)
--      - Counter DONE X SENDER | LEFT Y SENDER (+ tombol RESET 2-tap)
--      - Tombol SEND INV (kirim snapshot total item, buah ditulis per mutasi)
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local VirtualInputManager = nil
pcall(function()
	VirtualInputManager = game:GetService("VirtualInputManager")
end)

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().ReceiverConfig or {}

local BRIDGE_URL = Config.BridgeUrl or ""
local WEBHOOK_URL = Config.Webhook or ""
local MIN_POINTS = tonumber(Config.MinPoints) or 100
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate", "Fruits" }
local ALLOWED_SENDERS = Config.AllowedSenders or {}
local AUTO_ACCEPT = (Config.AutoAccept ~= false)
local DEFAULT_AUTO_START = (Config.AutoStart ~= false)
local POLL_INTERVAL = tonumber(Config.PollInterval) or 5
local FPS_CAP = tonumber(Config.FpsCap) or 30
local HOP_COOLDOWN = tonumber(Config.HopCooldown) or 35
local GIANT_MIN = tonumber(Config.GiantMin) or 0
local MAX_FRUITS_PER_TRADE = math.max(1, tonumber(Config.MaxFruitsPerTrade) or 8)
local WEBHOOK_MIN_INTERVAL = math.max(0.5, tonumber(Config.WebhookMinInterval) or 2.0)
local WEBHOOK_DEDUP_SECONDS = math.max(2, tonumber(Config.WebhookDedupSeconds) or 15)
local FORCE_MOUNT_PATH = (Config.ForceMountPath == true)
local MOUNT_NUDGE_Y = tonumber(Config.MountNudgeY) or 55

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

-- ── Persistent State (hop server & rejoin) ───────────────────────
local STATE_FILE = string.format("chopatree_receiver_state_%s.json", tostring(LocalPlayer.UserId))
local hasReadFile = (type(readfile) == "function")
local hasWriteFile = (type(writefile) == "function")
local hasIsFile = (type(isfile) == "function")

local function countMapKeys(tbl)
	local c = 0
	if type(tbl) == "table" then
		for _, v in pairs(tbl) do
			if v then
				c = c + 1
			end
		end
	end
	return c
end

local function loadSavedState()
	if not hasReadFile then
		return nil
	end
	if hasIsFile then
		local okExists, exists = pcall(isfile, STATE_FILE)
		if not okExists or not exists then
			return nil
		end
	end
	local okRead, raw = pcall(readfile, STATE_FILE)
	if not okRead or type(raw) ~= "string" or raw == "" then
		return nil
	end
	local okDec, decoded = pcall(function()
		return HttpService:JSONDecode(raw)
	end)
	if okDec and type(decoded) == "table" then
		return decoded
	end
	return nil
end

-- ── Runtime bersama (anti-dobel eksekusi & dedup webhook) ─────────
getgenv()._ReceiverRuntime = getgenv()._ReceiverRuntime or {
	attemptedJobs = {},
	lastTeleportUnix = 0,
	runId = 0,
	connections = {},
	queuedForKey = nil,
	lastWebhookAt = 0,
	webhookBackoffUntil = 0,
	webhookSending = false,
	recentWebhookSigs = {},
	autoTradeEnabled = nil,
	doneSenders = {},
	tradedSenders = {},
	lastLeftCount = 0,
	guiScale = 1.0,
	guiPos = nil,
	guiMinimized = false,
}
local Runtime = getgenv()._ReceiverRuntime
Runtime.attemptedJobs = Runtime.attemptedJobs or {}
Runtime.lastTeleportUnix = Runtime.lastTeleportUnix or 0
Runtime.connections = Runtime.connections or {}
Runtime.recentWebhookSigs = Runtime.recentWebhookSigs or {}
Runtime.lastWebhookAt = Runtime.lastWebhookAt or 0
Runtime.webhookBackoffUntil = Runtime.webhookBackoffUntil or 0
Runtime.webhookSending = false
Runtime.doneSenders = Runtime.doneSenders or {}
Runtime.tradedSenders = Runtime.tradedSenders or {}

local savedState = loadSavedState()
local autoTradeEnabled = DEFAULT_AUTO_START
if savedState then
	if type(savedState.autoTradeEnabled) == "boolean" then
		autoTradeEnabled = savedState.autoTradeEnabled
	end
	if type(savedState.doneSenders) == "table" then
		Runtime.doneSenders = {}
		for k, v in pairs(savedState.doneSenders) do
			if v then
				Runtime.doneSenders[tostring(k)] = true
			end
		end
	end
	if type(savedState.tradedSenders) == "table" then
		Runtime.tradedSenders = {}
		for k, v in pairs(savedState.tradedSenders) do
			if v then
				Runtime.tradedSenders[tostring(k)] = true
			end
		end
	end
	if tonumber(savedState.lastLeftCount) then
		Runtime.lastLeftCount = math.max(0, math.floor(tonumber(savedState.lastLeftCount)))
	end
	if tonumber(savedState.guiScale) then
		Runtime.guiScale = math.clamp(tonumber(savedState.guiScale), 0.75, 1.85)
	end
	if type(savedState.guiPos) == "table" then
		Runtime.guiPos = savedState.guiPos
	end
	if type(savedState.guiMinimized) == "boolean" then
		Runtime.guiMinimized = savedState.guiMinimized
	end
elseif type(Runtime.autoTradeEnabled) == "boolean" then
	autoTradeEnabled = Runtime.autoTradeEnabled
end
Runtime.autoTradeEnabled = autoTradeEnabled

local function saveState()
	Runtime.autoTradeEnabled = autoTradeEnabled
	if not hasWriteFile then
		return
	end
	local payload = {
		autoTradeEnabled = autoTradeEnabled,
		doneSenders = Runtime.doneSenders,
		tradedSenders = Runtime.tradedSenders,
		lastLeftCount = Runtime.lastLeftCount,
		guiScale = Runtime.guiScale,
		guiPos = Runtime.guiPos,
		guiMinimized = Runtime.guiMinimized,
		updatedAt = os.time(),
	}
	pcall(function()
		writefile(STATE_FILE, HttpService:JSONEncode(payload))
	end)
end

for _, conn in ipairs(Runtime.connections) do
	pcall(function()
		conn:Disconnect()
	end)
end
Runtime.connections = {}
Runtime.runId = (Runtime.runId or 0) + 1
local MY_RUN_ID = Runtime.runId

local function isAlive()
	return Runtime.runId == MY_RUN_ID
end

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local queueTeleport = (type(queue_on_teleport) == "function" and queue_on_teleport)
	or (syn and type(syn.queue_on_teleport) == "function" and syn.queue_on_teleport)
	or (fluxus and type(fluxus.queue_on_teleport) == "function" and fluxus.queue_on_teleport)

local queueKey = tostring(game.PlaceId) .. ":" .. tostring(game.JobId or "")
if queueTeleport and BRIDGE_URL ~= "" and Runtime.queuedForKey ~= queueKey then
	Runtime.queuedForKey = queueKey
	local bootstrap = string.format([[
getgenv().ReceiverConfig = {
	BridgeUrl = %q,
	Webhook = %q,
	MinPoints = %s,
	AutoTrade = %s,
	AllowedSenders = %s,
	AutoAccept = %s,
	AutoStart = %s,
	PollInterval = %s,
	FpsCap = %s,
	HopCooldown = %s,
	GiantMin = %s,
	MaxFruitsPerTrade = %s,
	WebhookMinInterval = %s,
	WebhookDedupSeconds = %s,
	ForceMountPath = %s,
	MountNudgeY = %s,
}
loadstring(game:HttpGet("https://raw.githubusercontent.com/linzzx-Z/chopatree/refs/heads/main/receiver.lua"))()
]],
		BRIDGE_URL,
		WEBHOOK_URL,
		tostring(MIN_POINTS),
		toLuaStringArray(AUTO_TRADE),
		toLuaStringArray(ALLOWED_SENDERS),
		tostring(AUTO_ACCEPT),
		tostring(DEFAULT_AUTO_START),
		tostring(POLL_INTERVAL),
		tostring(FPS_CAP),
		tostring(HOP_COOLDOWN),
		tostring(GIANT_MIN),
		tostring(MAX_FRUITS_PER_TRADE),
		tostring(WEBHOOK_MIN_INTERVAL),
		tostring(WEBHOOK_DEDUP_SECONDS),
		tostring(FORCE_MOUNT_PATH),
		tostring(MOUNT_NUDGE_Y)
	)
	pcall(queueTeleport, bootstrap)
end

local currentStatus = autoTradeEnabled and "Starting" or "Paused"
local currentTargetSender = ""
local inTrade = false
local activePartner = nil
local activePartnerName = nil
local lastPoints = 0
local lastChocolate = 0
local lastFruitsCount = 0
local lastFruitsBreakdown = nil
local tradeStartSnapshot = nil
local sentReady = false
local teleportBusy = false

local lockedSenderName = nil
local postTradeWaitUntil = 0
local emptyTradeStreak = {}
local skipSenderUntil = {}
local lastTradingBridgeAt = -999
local lastJumpAt = 0

local updateGuiFn = nil

local function setStatus(statusText)
	if statusText then
		currentStatus = tostring(statusText)
	end
	if updateGuiFn then
		pcall(updateGuiFn)
	end
end

local function resetTradeState()
	inTrade = false
	activePartner = nil
	activePartnerName = nil
	lastPoints = 0
	lastChocolate = 0
	lastFruitsCount = 0
	lastFruitsBreakdown = nil
	tradeStartSnapshot = nil
	sentReady = false
end

local function nowUnix()
	return os.time()
end

local function trimStr(v)
	return (tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trimLower(v)
	return string.lower(trimStr(v))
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

local function formatTitleCase(s)
	local clean = trimStr(s)
	if clean == "" then
		return "Normal"
	end
	return (clean:gsub("(%a)([%w_']*)", function(first, rest)
		return string.upper(first) .. string.lower(rest)
	end))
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
	local key = trimLower(name)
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

local function newBreakdown()
	return { Divine = 0, Astral = 0, Glitch = 0, Nebula = 0, Giant = 0 }
end

local function breakdownTotal(bd)
	if type(bd) ~= "table" then
		return 0
	end
	return (tonumber(bd.Divine) or 0)
		+ (tonumber(bd.Astral) or 0)
		+ (tonumber(bd.Glitch) or 0)
		+ (tonumber(bd.Nebula) or 0)
		+ (tonumber(bd.Giant) or 0)
end

local function formatBreakdownShort(bd)
	if type(bd) ~= "table" then
		return ""
	end
	local order = { "Divine", "Astral", "Glitch", "Nebula", "Giant" }
	local parts = {}
	for _, name in ipairs(order) do
		local v = tonumber(bd[name]) or 0
		if v > 0 then
			table.insert(parts, name .. " " .. formatNumber(v))
		end
	end
	return table.concat(parts, " • ")
end

local function parseFruitBreakdown(list)
	local bd = newBreakdown()
	local readable = 0
	if type(list) ~= "table" then
		return bd, 0
	end

	for _, f in pairs(list) do
		if typeof(f) == "Instance" and f:IsA("Tool") then
			readable = readable + 1
			local mut = trimLower(f:GetAttribute("Mutation"))
			if mut == "divine" then
				bd.Divine = bd.Divine + 1
			elseif mut == "astral" then
				bd.Astral = bd.Astral + 1
			elseif mut == "glitch" then
				bd.Glitch = bd.Glitch + 1
			elseif mut == "nebula" then
				bd.Nebula = bd.Nebula + 1
			end
			if matchesGiantRuleFromName(f.Name) then
				bd.Giant = bd.Giant + 1
			end
		elseif type(f) == "table" then
			local mut = trimLower(f.Mutation or f.mutation)
			local nm = tostring(f.Name or f.name or f.label or f.text or "")
			if mut ~= "" or nm ~= "" then
				readable = readable + 1
				if mut == "divine" then
					bd.Divine = bd.Divine + 1
				elseif mut == "astral" then
					bd.Astral = bd.Astral + 1
				elseif mut == "glitch" then
					bd.Glitch = bd.Glitch + 1
				elseif mut == "nebula" then
					bd.Nebula = bd.Nebula + 1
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
	local counts = newBreakdown()
	local seen = {}
	local matchedTotal = 0
	local allTotal = 0
	local roots = { LocalPlayer:FindFirstChild("Backpack"), LocalPlayer.Character }

	for _, root in ipairs(roots) do
		if root then
			for _, item in ipairs(root:GetChildren()) do
				if item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil then
					local rawUid = item:GetAttribute("Uid")
					local key = (rawUid ~= nil and tostring(rawUid) ~= "") and ("uid:" .. tostring(rawUid)) or ("dbg:" .. item:GetDebugId())
					if not seen[key] then
						seen[key] = true
						allTotal = allTotal + 1
						local matched = false
						local mut = trimLower(item:GetAttribute("Mutation"))
						if mut == "divine" then
							counts.Divine = counts.Divine + 1
							matched = true
						elseif mut == "astral" then
							counts.Astral = counts.Astral + 1
							matched = true
						elseif mut == "glitch" then
							counts.Glitch = counts.Glitch + 1
							matched = true
						elseif mut == "nebula" then
							counts.Nebula = counts.Nebula + 1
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

	return counts, matchedTotal, allTotal, seen
end

-- Scanner penuh semua mutasi buah untuk tombol SEND INV
local function countAllFruitsByMutation()
	local byMut = {}
	local giantCount = 0
	local seen = {}
	local allTotal = 0
	local roots = { LocalPlayer:FindFirstChild("Backpack"), LocalPlayer.Character }

	for _, root in ipairs(roots) do
		if root then
			for _, item in ipairs(root:GetChildren()) do
				if item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil then
					local rawUid = item:GetAttribute("Uid")
					local key = (rawUid ~= nil and tostring(rawUid) ~= "") and ("uid:" .. tostring(rawUid)) or ("dbg:" .. item:GetDebugId())
					if not seen[key] then
						seen[key] = true
						allTotal = allTotal + 1
						local rawMut = item:GetAttribute("Mutation")
						local mutLabel = formatTitleCase(rawMut)
						byMut[mutLabel] = (byMut[mutLabel] or 0) + 1
						if matchesGiantRuleFromName(item.Name) then
							giantCount = giantCount + 1
						end
					end
				end
			end
		end
	end

	return byMut, giantCount, allTotal
end

local function captureHoldingSnapshot()
	local counts, matchedTotal, allTotal, uids = countHoldingFruitsSummary()
	return {
		points = getHolding("TimePoints"),
		chocolate = getHolding("Chocolate"),
		counts = counts,
		matchedTotal = matchedTotal,
		allTotal = allTotal,
		uids = uids,
	}
end

local function countNewKeys(afterSet, beforeSet)
	local added = 0
	if type(afterSet) ~= "table" or type(beforeSet) ~= "table" then
		return 0
	end
	for k in pairs(afterSet) do
		if not beforeSet[k] then
			added = added + 1
		end
	end
	return added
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
	if statusText then setStatus(statusText) end
	if targetName ~= nil then currentTargetSender = tostring(targetName) end

	if BRIDGE_URL == "" or not requestFunc or not isAlive() then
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
		nebula = mutCounts.Nebula,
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

local function postReceiverStatusAsync(statusText, targetName)
	task.spawn(postReceiverStatus, statusText, targetName)
end

local function postLatestTrade(senderName, pts, choc, fruitsCount, fruitsBreakdown)
	if BRIDGE_URL == "" or not requestFunc or not isAlive() then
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
		nebula = tonumber(bd.Nebula) or 0,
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

local function pruneWebhookSigs(nowClock)
	for sig, exp in pairs(Runtime.recentWebhookSigs) do
		if nowClock >= exp then
			Runtime.recentWebhookSigs[sig] = nil
		end
	end
end

local function parseRetryAfterSeconds(res)
	if type(res) ~= "table" then
		return 5
	end
	if type(res.Headers) == "table" then
		for k, v in pairs(res.Headers) do
			if string.lower(tostring(k)) == "retry-after" then
				local n = tonumber(v)
				if n and n > 0 then
					return math.clamp(n, 1, 60)
				end
			end
		end
	end
	if type(res.Body) == "string" and res.Body ~= "" then
		local ok, parsed = pcall(function()
			return HttpService:JSONDecode(res.Body)
		end)
		if ok and type(parsed) == "table" then
			local n = tonumber(parsed.retry_after)
			if n and n > 0 then
				return math.clamp(n, 1, 60)
			end
		end
	end
	return 5
end

local function postDiscordPayload(payload)
	if WEBHOOK_URL == "" or not requestFunc or not isAlive() then
		return false
	end

	local waitStart = os.clock()
	while Runtime.webhookSending and (os.clock() - waitStart) < 5 and isAlive() do
		task.wait(0.1)
	end
	if not isAlive() then
		return false
	end
	Runtime.webhookSending = true

	local waitUntil = math.max(Runtime.lastWebhookAt + WEBHOOK_MIN_INTERVAL, Runtime.webhookBackoffUntil)
	local remaining = waitUntil - os.clock()
	if remaining > 0 then
		task.wait(math.min(remaining, 15))
	end
	if not isAlive() then
		Runtime.webhookSending = false
		return false
	end

	Runtime.lastWebhookAt = os.clock()
	local ok, res = pcall(function()
		return requestFunc({
			Url = WEBHOOK_URL,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = HttpService:JSONEncode(payload),
		})
	end)
	Runtime.webhookSending = false

	if not ok then
		warn("[Receiver] Webhook error:", tostring(res))
		return false
	end
	if type(res) == "table" and res.StatusCode then
		local code = tonumber(res.StatusCode) or 0
		if code == 429 then
			local backoff = parseRetryAfterSeconds(res)
			Runtime.webhookBackoffUntil = os.clock() + backoff
			warn(string.format("[Receiver] Webhook rate limit (429), backoff %.1fs.", backoff))
			return false
		elseif code >= 400 then
			warn(string.format("[Receiver] Webhook HTTP %d: %s", code, tostring(res.Body or "")))
			return false
		end
	end
	return true
end

-- ── Webhook Trade (Simpel & Jelas) ───────────────────────────────
local function sendCombinedWebhook(pts, choc, fruitsCount, fruitsBreakdown, senderName, afterSnapshot)
	if WEBHOOK_URL == "" or not requestFunc or not isAlive() then
		return false
	end

	local gotParts = {}
	if hasStat("TimePoints") and pts > 0 then
		table.insert(gotParts, "**+" .. formatNumber(pts) .. "** TP")
	end
	if hasStat("Chocolate") and choc > 0 then
		table.insert(gotParts, "**+" .. formatNumber(choc) .. "** Choc")
	end
	if hasStat("Fruits") and fruitsCount > 0 then
		local fText = "**+" .. formatNumber(fruitsCount) .. "** Fruits"
		local bdText = formatBreakdownShort(fruitsBreakdown)
		if bdText ~= "" then
			fText = fText .. " (" .. bdText .. ")"
		end
		table.insert(gotParts, fText)
	end

	if #gotParts == 0 then
		return false
	end

	local snap = afterSnapshot or captureHoldingSnapshot()
	local mutCounts = snap.counts
	local mutTotal = snap.matchedTotal
	local curPts = snap.points
	local curChoc = snap.chocolate

	local nowClock = os.clock()
	pruneWebhookSigs(nowClock)
	local sig = string.format(
		"%s|%d|%d|%d|%d|%d|%d",
		trimLower(senderName or "unknown"),
		math.floor(pts),
		math.floor(choc),
		math.floor(fruitsCount),
		math.floor(curPts),
		math.floor(curChoc),
		math.floor(mutTotal)
	)
	if Runtime.recentWebhookSigs[sig] then
		warn("[Receiver] Skip webhook duplikat:", sig)
		return false
	end
	Runtime.recentWebhookSigs[sig] = nowClock + WEBHOOK_DEDUP_SECONDS

	local mutSummary = formatBreakdownShort(mutCounts)
	if mutSummary == "" then
		mutSummary = "None"
	end

	local doneCnt = countMapKeys(Runtime.doneSenders)
	local leftCnt = Runtime.lastLeftCount or 0

	local payload = {
		["embeds"] = {{
			["title"] = "Trade Received",
			["description"] = string.format("`%s` → `%s`", tostring(senderName or "Unknown"), LocalPlayer.Name),
			["color"] = 14199636, -- Warm Antique Gold (#D8AF54)
			["fields"] = {
				{
					["name"] = "Received",
					["value"] = table.concat(gotParts, " | "),
					["inline"] = false,
				},
				{
					["name"] = "Now Holding",
					["value"] = string.format(
						"TP: **%s** | Choc: **%s** | Fruits: **%s**\n%s",
						formatNumber(curPts),
						formatNumber(curChoc),
						formatNumber(mutTotal),
						mutSummary
					),
					["inline"] = false,
				},
			},
			["footer"] = {
				["text"] = string.format("DONE %d SENDER • LEFT %d SENDER", doneCnt, leftCnt),
			},
			["timestamp"] = DateTime.now():ToIsoDate(),
		}},
	}

	return postDiscordPayload(payload)
end

-- ── Webhook Inventory Snapshot (tombol SEND INV) ─────────────────
local function sendInventoryWebhook()
	if WEBHOOK_URL == "" or not requestFunc or not isAlive() then
		return false, "No webhook"
	end

	local byMut, giantCount, allFruitsTotal = countAllFruitsByMutation()
	local curPts = getHolding("TimePoints")
	local curChoc = getHolding("Chocolate")

	local priority = { "Divine", "Astral", "Glitch", "Nebula" }
	local seenPriority = {}
	local fruitLines = {}

	for _, name in ipairs(priority) do
		seenPriority[name] = true
		local cnt = byMut[name] or 0
		if cnt > 0 then
			table.insert(fruitLines, string.format("%s: **%s**", name, formatNumber(cnt)))
		end
	end

	local extras = {}
	for mutName, cnt in pairs(byMut) do
		if not seenPriority[mutName] and cnt > 0 then
			table.insert(extras, mutName)
		end
	end
	table.sort(extras)
	for _, mutName in ipairs(extras) do
		table.insert(fruitLines, string.format("%s: **%s**", mutName, formatNumber(byMut[mutName])))
	end

	local mutText = (#fruitLines > 0) and table.concat(fruitLines, "\n") or "None"
	if giantCount > 0 then
		mutText = mutText .. string.format("\n\nGiant%s: **%s**", (GIANT_MIN > 0 and (" (≥" .. tostring(GIANT_MIN) .. "%)") or ""), formatNumber(giantCount))
	end

	local doneCnt = countMapKeys(Runtime.doneSenders)
	local leftCnt = Runtime.lastLeftCount or 0

	local payload = {
		["embeds"] = {{
			["title"] = "Inventory Snapshot",
			["description"] = string.format("`%s` • DONE **%d** | LEFT **%d**", LocalPlayer.Name, doneCnt, leftCnt),
			["color"] = 14199636, -- Warm Antique Gold (#D8AF54)
			["fields"] = {
				{
					["name"] = "Currency",
					["value"] = string.format("TP: **%s**\nChocolate: **%s**", formatNumber(curPts), formatNumber(curChoc)),
					["inline"] = false,
				},
				{
					["name"] = string.format("Fruits (%s Total • By Mutation)", formatNumber(allFruitsTotal)),
					["value"] = mutText,
					["inline"] = false,
				},
			},
			["footer"] = {
				["text"] = "Chop a Tree Auto Receiver",
			},
			["timestamp"] = DateTime.now():ToIsoDate(),
		}},
	}

	local ok = postDiscordPayload(payload)
	return ok, ok and "Sent" or "Failed"
end

local function classifyClosedEvent(data)
	if type(data) == "table" then
		if data.completed == false or data.success == false or data.ok == false
			or data.cancelled == true or data.canceled == true or data.declined == true
		then
			return "cancelled"
		end
		if data.completed == true or data.success == true then
			return "completed"
		end
		local fields = { data.reason, data.status, data.result, data.state, data.message, data.msg }
		for _, v in ipairs(fields) do
			local low = trimLower(v)
			if low ~= "" then
				if string.find(low, "cancel", 1, true)
					or string.find(low, "declin", 1, true)
					or string.find(low, "fail", 1, true)
					or string.find(low, "abort", 1, true)
					or string.find(low, "timeout", 1, true)
					or string.find(low, "error", 1, true)
					or string.find(low, "reject", 1, true)
					or string.find(low, "left", 1, true)
					or string.find(low, "disconnect", 1, true)
					or string.find(low, "busy", 1, true)
					or string.find(low, "invalid", 1, true)
				then
					return "cancelled"
				end
				if string.find(low, "complet", 1, true)
					or string.find(low, "success", 1, true)
					or string.find(low, "finish", 1, true)
					or string.find(low, "done", 1, true)
					or string.find(low, "confirm", 1, true)
				then
					return "completed"
				end
			end
		end
	elseif type(data) == "string" then
		local low = trimLower(data)
		if string.find(low, "cancel", 1, true)
			or string.find(low, "declin", 1, true)
			or string.find(low, "fail", 1, true)
			or string.find(low, "abort", 1, true)
			or string.find(low, "timeout", 1, true)
			or string.find(low, "reject", 1, true)
			or string.find(low, "left", 1, true)
		then
			return "cancelled"
		end
		if string.find(low, "complet", 1, true)
			or string.find(low, "success", 1, true)
			or string.find(low, "finish", 1, true)
			or string.find(low, "done", 1, true)
		then
			return "completed"
		end
	end
	return "unknown"
end

local function fetchEligibleSenders()
	if BRIDGE_URL == "" or not requestFunc then
		return {}, false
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
		return {}, false
	end

	local trimmed = res.Body:match("^%s*(.-)%s*$") or ""
	if trimmed:sub(1, 1) == "<" then
		warn("[Receiver] Respons bukan JSON (HTML terdeteksi)")
		return {}, false
	end

	local decodedOk, data = pcall(function()
		return HttpService:JSONDecode(trimmed)
	end)

	if not decodedOk or type(data) ~= "table" or data.ok ~= true or type(data.eligibleSenders) ~= "table" then
		return {}, false
	end

	local allEligibleKeys = {}
	local leftCount = 0
	local filtered = {}

	for _, entry in ipairs(data.eligibleSenders) do
		if type(entry) == "table" and isValidJobId(entry.jobId) then
			local uname = tostring(entry.username or "")
			local ukey = trimLower(uname)
			local tp = tonumber(entry.timePoints) or 0
			local choc = tonumber(entry.chocolate) or 0
			local fruitsCnt = tonumber(entry.fruitsCount) or 0
			local hasStock = (tp > MIN_POINTS) or (fruitsCnt > 0) or (hasStat("Chocolate") and choc > 0)
			if uname ~= "" and isTargetAllowed(uname) and hasStock then
				if not allEligibleKeys[ukey] then
					allEligibleKeys[ukey] = true
					leftCount = leftCount + 1
				end
				if not isSenderSkipped(uname) then
					entry.timePoints = tp
					entry.chocolate = choc
					entry.fruitsCount = fruitsCnt
					table.insert(filtered, entry)
				end
			end
		end
	end

	local changed = false
	for tradedKey, wasTraded in pairs(Runtime.tradedSenders) do
		if wasTraded and not allEligibleKeys[tradedKey] and not Runtime.doneSenders[tradedKey] then
			Runtime.doneSenders[tradedKey] = true
			changed = true
		end
	end
	if Runtime.lastLeftCount ~= leftCount then
		Runtime.lastLeftCount = leftCount
		changed = true
	end
	if changed then
		saveState()
	end
	if updateGuiFn then
		pcall(updateGuiFn)
	end

	return filtered, true
end

-- ── Movement + Anti-Stuck Pagar & Mount ──────────────────────────
local function getRoot(char)
	return char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChildWhichIsA("BasePart"))
end

local function flatDist(a, b)
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

local function isCharacterMounted(char, hum)
	if FORCE_MOUNT_PATH then
		return true
	end
	if not hum then
		return false
	end
	if hum.SeatPart ~= nil or hum.Sit then
		return true
	end
	if char then
		for _, child in ipairs(char:GetChildren()) do
			if child:IsA("Model") or child:IsA("Seat") or child:IsA("VehicleSeat") then
				local low = string.lower(child.Name)
				if string.find(low, "mount", 1, true)
					or string.find(low, "ride", 1, true)
					or string.find(low, "deer", 1, true)
					or string.find(low, "stag", 1, true)
					or string.find(low, "horse", 1, true)
					or string.find(low, "pet", 1, true)
				then
					return true
				end
			end
		end
	end
	return false
end

local function forceJump(hum, ignoreCooldown)
	if not hum or hum.Health <= 0 then
		return
	end
	local now = os.clock()
	if not ignoreCooldown and (now - lastJumpAt) < 0.35 then
		return
	end
	lastJumpAt = now

	hum.Jump = true
	local okState, state = pcall(function()
		return hum:GetState()
	end)
	if okState and state ~= Enum.HumanoidStateType.Jumping and state ~= Enum.HumanoidStateType.Freefall then
		pcall(function()
			hum:ChangeState(Enum.HumanoidStateType.Jumping)
		end)
	end

	if VirtualInputManager and not UserInputService:GetFocusedTextBox() then
		pcall(function()
			VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
			task.delay(0.09, function()
				pcall(function()
					VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
				end)
			end)
		end)
	end
end

local function nudgeUp(myRoot)
	if not myRoot then
		return
	end
	pcall(function()
		local physRoot = myRoot.AssemblyRootPart or myRoot
		local vel = physRoot.AssemblyLinearVelocity
		physRoot.AssemblyLinearVelocity = Vector3.new(vel.X, math.max(vel.Y, MOUNT_NUDGE_Y), vel.Z)
	end)
end

local function buildIgnoreList(myChar, myHum, myRoot, targetChar)
	local ignoreList = { myChar }
	if targetChar then
		table.insert(ignoreList, targetChar)
	end
	-- Abaikan model mount / part lain yang tersambung ke tubuh karakter agar raycast tidak menabrak mount sendiri
	if myHum and myHum.SeatPart then
		local seatModel = myHum.SeatPart:FindFirstAncestorOfClass("Model")
		if seatModel and seatModel ~= workspace then
			table.insert(ignoreList, seatModel)
		else
			table.insert(ignoreList, myHum.SeatPart)
		end
	end
	if myRoot then
		pcall(function()
			for _, part in ipairs(myRoot:GetConnectedParts(true)) do
				if not part:IsDescendantOf(myChar) then
					table.insert(ignoreList, part)
				end
			end
		end)
	end
	return ignoreList
end

local function hasFenceObstacleAhead(myChar, myHum, myRoot, targetChar, moveDir)
	if not myRoot or not moveDir then
		return false
	end
	local flatDir = Vector3.new(moveDir.X, 0, moveDir.Z)
	if flatDir.Magnitude < 0.05 then
		return false
	end
	flatDir = flatDir.Unit

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = buildIgnoreList(myChar, myHum, myRoot, targetChar)
	params.IgnoreWater = true

	for _, yOffset in ipairs({ -1.2, 0.2 }) do
		local origin = myRoot.Position + Vector3.new(0, yOffset, 0)
		local hit = workspace:Raycast(origin, flatDir * 4.8, params)
		if hit and hit.Instance and hit.Instance.CanCollide and math.abs(hit.Normal.Y) < 0.55 then
			return true
		end
	end
	return false
end

local function walkToPlayer(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent or not isAlive() or not autoTradeEnabled then
		return false
	end

	local initialChar = LocalPlayer.Character
	local initialHum = initialChar and initialChar:FindFirstChildOfClass("Humanoid")
	local mountedStart = isCharacterMounted(initialChar, initialHum)
	local stopDist = mountedStart and 7.5 or 6.0
	local arrivalTolerance = mountedStart and 10.5 or 9.5
	local deadline = os.clock() + 14

	local function canKeepWalking()
		if not isAlive() or not autoTradeEnabled or inTrade or not targetPlayer.Parent then
			return false
		end
		if os.clock() > deadline then
			return false
		end
		return true
	end

	local function moveSegmentWithWatchdog(destPos, segTimeout)
		segTimeout = segTimeout or 2.4
		local myChar = LocalPlayer.Character
		local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
		local myRoot = getRoot(myChar)
		if not myHum or not myRoot then
			return "abort"
		end

		myHum:MoveTo(destPos)
		local segStart = os.clock()
		local lastCheck = segStart
		local lastPos = myRoot.Position
		local stuckCount = 0

		while (os.clock() - segStart) < segTimeout do
			if not canKeepWalking() then
				if myHum and myRoot then
					pcall(function() myHum:MoveTo(myRoot.Position) end)
				end
				return "abort"
			end

			myChar = LocalPlayer.Character
			myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
			myRoot = getRoot(myChar)
			local tChar = targetPlayer.Character
			local tRoot = tChar and getRoot(tChar)
			if not myHum or not myRoot or not tRoot then
				return "abort"
			end

			if (myRoot.Position - tRoot.Position).Magnitude <= stopDist then
				return "arrived"
			end
			if flatDist(myRoot.Position, destPos) <= 2.6 then
				return "reached"
			end

			if hasFenceObstacleAhead(myChar, myHum, myRoot, tChar, destPos - myRoot.Position) then
				forceJump(myHum, false)
			end

			local now = os.clock()
			if (now - lastCheck) >= 0.42 then
				local moved = flatDist(myRoot.Position, lastPos)
				lastPos = myRoot.Position
				lastCheck = now

				if moved < 1.1 then
					stuckCount = stuckCount + 1
					forceJump(myHum, true)
					if stuckCount >= 2 then
						nudgeUp(myRoot)
					end
					myHum:MoveTo(destPos)

					if stuckCount >= 3 then
						local sideSign = (stuckCount % 2 == 0) and 6 or -6
						local dodgePos = myRoot.Position - (myRoot.CFrame.LookVector * 3.5) + (myRoot.CFrame.RightVector * sideSign)
						nudgeUp(myRoot)
						myHum:MoveTo(dodgePos)
						task.wait(0.26)
						if canKeepWalking() then
							forceJump(myHum, true)
							myHum:MoveTo(destPos)
						end
						if stuckCount >= 5 then
							return "repath"
						end
					end
				else
					stuckCount = 0
				end
			end

			task.wait(0.08)
		end

		return "timeout"
	end

	for _ = 1, 2 do
		if not canKeepWalking() then
			break
		end

		local myChar = LocalPlayer.Character
		local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
		local myRoot = getRoot(myChar)
		local targetChar = targetPlayer.Character
		local targetRoot = targetChar and getRoot(targetChar)
		if not myHum or not myRoot or not targetRoot then
			return false
		end
		if (myRoot.Position - targetRoot.Position).Magnitude <= stopDist then
			return true
		end

		local mounted = isCharacterMounted(myChar, myHum)
		local path = PathfindingService:CreatePath({
			AgentRadius = mounted and 3.5 or 3.0,
			AgentHeight = mounted and 7.0 or 6.0,
			AgentCanJump = true,
			AgentCanClimb = true,
			WaypointSpacing = 4,
		})

		local ok = pcall(function()
			path:ComputeAsync(myRoot.Position, targetRoot.Position)
		end)

		local needRepath = false
		if ok and path.Status == Enum.PathStatus.Success then
			local waypoints = path:GetWaypoints()
			for i = 2, #waypoints do
				if not canKeepWalking() then
					break
				end
				myChar = LocalPlayer.Character
				myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
				myRoot = getRoot(myChar)
				if not myHum or not myRoot then
					return false
				end

				local wp = waypoints[i]
				if wp.Action == Enum.PathWaypointAction.Jump or (wp.Position.Y - myRoot.Position.Y > 1.2) then
					forceJump(myHum, true)
				end

				local segRes = moveSegmentWithWatchdog(wp.Position, 2.3)
				if segRes == "arrived" then
					return true
				elseif segRes == "abort" then
					break
				elseif segRes == "repath" then
					needRepath = true
					break
				end
			end
		else
			local segRes = moveSegmentWithWatchdog(targetRoot.Position, 4.0)
			if segRes == "arrived" then
				return true
			elseif segRes == "repath" then
				needRepath = true
			end
		end

		if not needRepath then
			break
		end
		task.wait(0.15)
	end

	local myRoot = getRoot(LocalPlayer.Character)
	local targetRoot = getRoot(targetPlayer.Character)
	return (myRoot and targetRoot and (myRoot.Position - targetRoot.Position).Magnitude <= arrivalTolerance) or false
end

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local function sendTradeRequestTo(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent or not isAlive() or not autoTradeEnabled then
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

local tradeConn = tradeRemote.OnClientEvent:Connect(function(action, data)
	if not isAlive() then
		return
	end

	if action == "state" and type(data) == "table" then
		local enteringTrade = not inTrade
		if enteringTrade then
			tradeStartSnapshot = captureHoldingSnapshot()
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

		if enteringTrade or (os.clock() - lastTradingBridgeAt) >= 4.0 then
			lastTradingBridgeAt = os.clock()
			postReceiverStatusAsync("Trading w/ " .. tostring(activePartnerName or ""), activePartnerName or "")
		end

		local theirs = data.theirs or {}
		local pts = tonumber(theirs.points) or 0
		local choc = tonumber(theirs.chocolate) or 0
		local fruitsCnt = countTableEntries(theirs.fruits)

		if pts > 0 then lastPoints = pts end
		if choc > 0 then lastChocolate = choc end
		if fruitsCnt > 0 then
			lastFruitsCount = fruitsCnt
			local bd, readable = parseFruitBreakdown(theirs.fruits)
			if readable > 0 and breakdownTotal(bd) > 0 then
				lastFruitsBreakdown = bd
			end
		end

		if autoTradeEnabled and AUTO_ACCEPT and not data.readyMine and not sentReady then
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
		if not inTrade and not activePartner and not activePartnerName then
			return
		end

		local snapPartner = activePartner
		local snapPartnerName = activePartnerName
		local snapPts = lastPoints
		local snapChoc = lastChocolate
		local snapFruits = lastFruitsCount
		local snapBreakdown = lastFruitsBreakdown
		local snapStart = tradeStartSnapshot
		local closedStatus = classifyClosedEvent(data)

		resetTradeState()
		postTradeWaitUntil = os.clock() + 2.5

		if snapPartner or snapPartnerName then
			local partnerPlayer = resolvePlayer(snapPartner)
			local senderName = (partnerPlayer and partnerPlayer.Name) or snapPartnerName or tostring(snapPartner)
			if not partnerPlayer or isTargetAllowed(partnerPlayer) then
				local key = trimLower(senderName)
				local function registerFailedTrade(reasonMsg)
					if senderName ~= "" and senderName ~= "nil" then
						emptyTradeStreak[key] = (emptyTradeStreak[key] or 0) + 1
						if emptyTradeStreak[key] >= 2 then
							skipSenderUntil[key] = nowUnix() + 30
							if lockedSenderName and trimLower(lockedSenderName) == key then
								lockedSenderName = nil
							end
						end
					end
					if reasonMsg then
						warn(reasonMsg)
					end
				end

				if closedStatus == "cancelled" then
					registerFailedTrade("[Receiver] Skip webhook (trade cancelled/declined): " .. senderName)
					postReceiverStatusAsync(autoTradeEnabled and "Trade cancelled" or "Paused", lockedSenderName or "")
					return
				end

				task.spawn(function()
					local wantPts = hasStat("TimePoints") and snapPts > 0
					local wantChoc = hasStat("Chocolate") and snapChoc > 0
					local wantFruits = hasStat("Fruits") and snapFruits > 0

					if not wantPts and not wantChoc and not wantFruits then
						registerFailedTrade(nil)
						postReceiverStatusAsync(autoTradeEnabled and "Empty trade, syncing" or "Paused", lockedSenderName or "")
						return
					end

					local after = nil
					local ptsConfirmed = false
					local chocConfirmed = false
					local fruitsConfirmed = false
					local gainPts = 0
					local gainChoc = 0
					local gainFruits = 0

					for _ = 1, 5 do
						task.wait(0.4)
						if not isAlive() then
							return
						end
						after = captureHoldingSnapshot()
						if snapStart then
							gainPts = math.max(0, after.points - snapStart.points)
							gainChoc = math.max(0, after.chocolate - snapStart.chocolate)
							local newUids = countNewKeys(after.uids, snapStart.uids)
							local gainAll = math.max(0, after.allTotal - snapStart.allTotal)
							local gainMatched = math.max(0, after.matchedTotal - snapStart.matchedTotal)
							gainFruits = math.max(newUids, gainAll, gainMatched)

							ptsConfirmed = wantPts and (gainPts >= math.max(1, math.floor(snapPts * 0.5)))
							chocConfirmed = wantChoc and (gainChoc >= math.max(1, math.floor(snapChoc * 0.5)))
							fruitsConfirmed = wantFruits and (gainFruits > 0)
						end

						local fullPts = (not wantPts) or (gainPts >= snapPts)
						local fullChoc = (not wantChoc) or (gainChoc >= snapChoc)
						local fullFruits = (not wantFruits) or (gainFruits >= snapFruits)
						if fullPts and fullChoc and fullFruits then
							break
						end
					end

					if not isAlive() then
						return
					end

					local serverDone = (closedStatus == "completed")
					local anyConfirmed = ptsConfirmed or chocConfirmed or fruitsConfirmed

					if not anyConfirmed and not serverDone then
						registerFailedTrade(string.format(
							"[Receiver] Skip webhook (saldo/fruit tidak bertambah) | sender=%s offer=[%d TP | %d Choc | %d Fruits]",
							senderName,
							snapPts,
							snapChoc,
							snapFruits
						))
						postReceiverStatusAsync(autoTradeEnabled and "Trade unconfirmed" or "Paused", lockedSenderName or "")
						return
					end

					local actualPts = ptsConfirmed and math.min(snapPts, gainPts) or (serverDone and wantPts and snapPts or 0)
					local actualChoc = chocConfirmed and math.min(snapChoc, gainChoc) or (serverDone and wantChoc and snapChoc or 0)
					local actualFruits = fruitsConfirmed and math.min(snapFruits, gainFruits) or (serverDone and wantFruits and snapFruits or 0)

					if actualPts <= 0 and actualChoc <= 0 and actualFruits <= 0 then
						registerFailedTrade(nil)
						postReceiverStatusAsync(autoTradeEnabled and "Trade finished (0 gain)" or "Paused", lockedSenderName or "")
						return
					end

					if senderName ~= "" and senderName ~= "nil" then
						emptyTradeStreak[key] = 0
						skipSenderUntil[key] = nil
						Runtime.tradedSenders[key] = true
						saveState()
					end

					if actualFruits > 0 and (not snapBreakdown or breakdownTotal(snapBreakdown) == 0) and snapStart and after then
						snapBreakdown = {
							Divine = math.max(0, after.counts.Divine - snapStart.counts.Divine),
							Astral = math.max(0, after.counts.Astral - snapStart.counts.Astral),
							Glitch = math.max(0, after.counts.Glitch - snapStart.counts.Glitch),
							Nebula = math.max(0, after.counts.Nebula - snapStart.counts.Nebula),
							Giant = math.max(0, after.counts.Giant - snapStart.counts.Giant),
						}
					end

					postLatestTrade(senderName, actualPts, actualChoc, actualFruits, snapBreakdown)
					postReceiverStatus(autoTradeEnabled and "Trade finished, syncing" or "Paused", lockedSenderName or "")
					sendCombinedWebhook(actualPts, actualChoc, actualFruits, snapBreakdown, senderName, after)
				end)
			end
		end

		postReceiverStatusAsync(autoTradeEnabled and "Verifying trade" or "Paused", lockedSenderName or "")
	end
end)
table.insert(Runtime.connections, tradeConn)

local tpFailConn = TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if not isAlive() then
		return
	end
	if player == LocalPlayer then
		teleportBusy = false
		warn("[Receiver] Teleport ke JobId gagal:", tostring(teleportResult), tostring(errorMessage))
		postReceiverStatusAsync(autoTradeEnabled and "Teleport failed" or "Paused", "")
	end
end)
table.insert(Runtime.connections, tpFailConn)

local function joinSenderJob(senderEntry)
	if not autoTradeEnabled then
		return false
	end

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

	saveState()
	teleportBusy = true
	Runtime.lastTeleportUnix = nowUnix()
	markJobAttempted(targetJobId, HOP_COOLDOWN)
	postReceiverStatus("Joining " .. senderName, senderName)

	local ok = pcall(function()
		TeleportService:TeleportToPlaceInstance(targetPlaceId, targetJobId, LocalPlayer)
	end)

	task.delay(10, function()
		if isAlive() then
			teleportBusy = false
		end
	end)

	return ok
end

-- ── GUI: Warm Pearl White → Soft Champagne Gold ──────────────────
local GUI_NAME = "ChopATreeReceiverGUI"

local function getGuiParent()
	if type(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and h then
			return h
		end
	end
	local okCore = pcall(function()
		local _ = CoreGui.Name
	end)
	if okCore then
		return CoreGui
	end
	return LocalPlayer:WaitForChild("PlayerGui")
end

local function createReceiverGui()
	local parent = getGuiParent()
	local old = parent:FindFirstChild(GUI_NAME)
	if old then
		pcall(function() old:Destroy() end)
	end
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	if pGui then
		local oldP = pGui:FindFirstChild(GUI_NAME)
		if oldP then
			pcall(function() oldP:Destroy() end)
		end
	end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = GUI_NAME
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = true
	screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screenGui.Parent = parent

	local main = Instance.new("Frame")
	main.Name = "MainPanel"
	main.AnchorPoint = Vector2.new(0, 0)
	main.Size = UDim2.fromOffset(260, 206)
	if type(Runtime.guiPos) == "table" and tonumber(Runtime.guiPos.xs) then
		main.Position = UDim2.new(
			tonumber(Runtime.guiPos.xs) or 0,
			tonumber(Runtime.guiPos.xo) or 20,
			tonumber(Runtime.guiPos.ys) or 0,
			tonumber(Runtime.guiPos.yo) or 90
		)
	else
		main.Position = UDim2.fromOffset(20, 90)
	end
	main.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	main.BorderSizePixel = 0
	main.Active = true
	main.Parent = screenGui

	local uiScale = Instance.new("UIScale")
	uiScale.Scale = math.clamp(tonumber(Runtime.guiScale) or 1.0, 0.75, 1.85)
	uiScale.Parent = main

	local mainCorner = Instance.new("UICorner")
	mainCorner.CornerRadius = UDim.new(0, 12)
	mainCorner.Parent = main

	local mainGrad = Instance.new("UIGradient")
	mainGrad.Rotation = 135
	mainGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, Color3.fromRGB(242, 238, 229)),
		ColorSequenceKeypoint.new(0.55, Color3.fromRGB(236, 227, 208)),
		ColorSequenceKeypoint.new(1.0, Color3.fromRGB(220, 200, 158)),
	})
	mainGrad.Parent = main

	local mainStroke = Instance.new("UIStroke")
	mainStroke.Color = Color3.fromRGB(186, 156, 96)
	mainStroke.Thickness = 1.6
	mainStroke.Transparency = 0.15
	mainStroke.Parent = main

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 34)
	header.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	header.BorderSizePixel = 0
	header.Active = true
	header.Parent = main

	local headerCorner = Instance.new("UICorner")
	headerCorner.CornerRadius = UDim.new(0, 12)
	headerCorner.Parent = header

	local headerGrad = Instance.new("UIGradient")
	headerGrad.Rotation = 90
	headerGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, Color3.fromRGB(232, 223, 203)),
		ColorSequenceKeypoint.new(1.0, Color3.fromRGB(216, 196, 153)),
	})
	headerGrad.Parent = header

	local headerFix = Instance.new("Frame")
	headerFix.Size = UDim2.new(1, 0, 0, 12)
	headerFix.Position = UDim2.new(0, 0, 1, -12)
	headerFix.BackgroundColor3 = Color3.fromRGB(216, 196, 153)
	headerFix.BorderSizePixel = 0
	headerFix.Parent = header

	local headerDivider = Instance.new("Frame")
	headerDivider.Size = UDim2.new(1, 0, 0, 1)
	headerDivider.Position = UDim2.new(0, 0, 1, -1)
	headerDivider.BackgroundColor3 = Color3.fromRGB(186, 156, 96)
	headerDivider.BackgroundTransparency = 0.45
	headerDivider.BorderSizePixel = 0
	headerDivider.Parent = header

	local stateDot = Instance.new("Frame")
	stateDot.Size = UDim2.fromOffset(8, 8)
	stateDot.Position = UDim2.new(0, 11, 0.5, -4)
	stateDot.BackgroundColor3 = Color3.fromRGB(107, 142, 85)
	stateDot.BorderSizePixel = 0
	stateDot.Parent = header
	Instance.new("UICorner", stateDot).CornerRadius = UDim.new(1, 0)

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -108, 1, 0)
	titleLbl.Position = UDim2.fromOffset(25, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "AUTO RECEIVER"
	titleLbl.TextColor3 = Color3.fromRGB(56, 45, 28)
	titleLbl.TextSize = 11
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.Parent = header

	local function makeHeaderBtn(text, xOffset)
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(22, 20)
		b.Position = UDim2.new(1, xOffset, 0.5, -10)
		b.BackgroundColor3 = Color3.fromRGB(246, 241, 230)
		b.BackgroundTransparency = 0.15
		b.Font = Enum.Font.GothamBold
		b.Text = text
		b.TextSize = 12
		b.TextColor3 = Color3.fromRGB(64, 51, 31)
		b.AutoButtonColor = true
		b.Parent = header
		Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
		local st = Instance.new("UIStroke", b)
		st.Color = Color3.fromRGB(186, 156, 96)
		st.Thickness = 1
		st.Transparency = 0.45
		return b
	end

	local zoomOutBtn = makeHeaderBtn("-", -78)
	local zoomInBtn = makeHeaderBtn("+", -52)
	local minBtn = makeHeaderBtn("_", -26)

	local body = Instance.new("Frame")
	body.Name = "Body"
	body.Size = UDim2.new(1, -20, 1, -44)
	body.Position = UDim2.fromOffset(10, 40)
	body.BackgroundTransparency = 1
	body.Parent = main

	local statsRow = Instance.new("Frame")
	statsRow.Size = UDim2.new(1, 0, 0, 46)
	statsRow.BackgroundTransparency = 1
	statsRow.Parent = body

	local function makeStatCard(xScale, xOff, titleText)
		local card = Instance.new("Frame")
		card.Size = UDim2.new(0.5, -4, 1, 0)
		card.Position = UDim2.new(xScale, xOff, 0, 0)
		card.BackgroundColor3 = Color3.fromRGB(249, 245, 236)
		card.BackgroundTransparency = 0.12
		card.BorderSizePixel = 0
		card.Parent = statsRow
		Instance.new("UICorner", card).CornerRadius = UDim.new(0, 9)
		local st = Instance.new("UIStroke", card)
		st.Color = Color3.fromRGB(205, 180, 126)
		st.Thickness = 1
		st.Transparency = 0.35

		local topLbl = Instance.new("TextLabel")
		topLbl.Size = UDim2.new(1, -10, 0, 15)
		topLbl.Position = UDim2.fromOffset(5, 6)
		topLbl.BackgroundTransparency = 1
		topLbl.Font = Enum.Font.GothamBold
		topLbl.Text = titleText
		topLbl.TextColor3 = Color3.fromRGB(122, 102, 68)
		topLbl.TextSize = 10
		topLbl.Parent = card

		local valLbl = Instance.new("TextLabel")
		valLbl.Size = UDim2.new(1, -10, 0, 20)
		valLbl.Position = UDim2.fromOffset(5, 21)
		valLbl.BackgroundTransparency = 1
		valLbl.Font = Enum.Font.GothamBold
		valLbl.Text = "0 SENDER"
		valLbl.TextColor3 = Color3.fromRGB(48, 39, 24)
		valLbl.TextSize = 13
		valLbl.TextTruncate = Enum.TextTruncate.AtEnd
		valLbl.Parent = card

		return valLbl
	end

	local doneValLbl = makeStatCard(0, 0, "DONE")
	local leftValLbl = makeStatCard(0.5, 4, "LEFT")

	local statusBox = Instance.new("Frame")
	statusBox.Size = UDim2.new(1, 0, 0, 24)
	statusBox.Position = UDim2.fromOffset(0, 54)
	statusBox.BackgroundColor3 = Color3.fromRGB(246, 241, 230)
	statusBox.BackgroundTransparency = 0.2
	statusBox.BorderSizePixel = 0
	statusBox.Parent = body
	Instance.new("UICorner", statusBox).CornerRadius = UDim.new(0, 7)
	local sStroke = Instance.new("UIStroke", statusBox)
	sStroke.Color = Color3.fromRGB(205, 180, 126)
	sStroke.Thickness = 1
	sStroke.Transparency = 0.45

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -14, 1, 0)
	statusLbl.Position = UDim2.fromOffset(7, 0)
	statusLbl.BackgroundTransparency = 1
	statusLbl.Font = Enum.Font.GothamMedium
	statusLbl.Text = currentStatus
	statusLbl.TextColor3 = Color3.fromRGB(78, 64, 41)
	statusLbl.TextSize = 11
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statusLbl.Parent = statusBox

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Name = "ToggleTradeBtn"
	toggleBtn.Size = UDim2.new(1, 0, 0, 36)
	toggleBtn.Position = UDim2.fromOffset(0, 86)
	toggleBtn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.Text = autoTradeEnabled and "STOP AUTO TRADE" or "START AUTO TRADE"
	toggleBtn.TextColor3 = Color3.fromRGB(250, 246, 238)
	toggleBtn.TextSize = 12
	toggleBtn.AutoButtonColor = true
	toggleBtn.Parent = body
	Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 9)

	local toggleGrad = Instance.new("UIGradient")
	toggleGrad.Rotation = 90
	toggleGrad.Parent = toggleBtn

	local toggleStroke = Instance.new("UIStroke")
	toggleStroke.Thickness = 1.2
	toggleStroke.Transparency = 0.25
	toggleStroke.Parent = toggleBtn

	local sendInvBtn = Instance.new("TextButton")
	sendInvBtn.Name = "SendInvBtn"
	sendInvBtn.Size = UDim2.new(0.73, -3, 0, 30)
	sendInvBtn.Position = UDim2.fromOffset(0, 128)
	sendInvBtn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	sendInvBtn.BorderSizePixel = 0
	sendInvBtn.Font = Enum.Font.GothamBold
	sendInvBtn.Text = "SEND INV"
	sendInvBtn.TextColor3 = Color3.fromRGB(60, 48, 30)
	sendInvBtn.TextSize = 11
	sendInvBtn.AutoButtonColor = true
	sendInvBtn.Parent = body
	Instance.new("UICorner", sendInvBtn).CornerRadius = UDim.new(0, 8)

	local invGrad = Instance.new("UIGradient")
	invGrad.Rotation = 90
	invGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, Color3.fromRGB(244, 236, 217)),
		ColorSequenceKeypoint.new(1.0, Color3.fromRGB(224, 206, 165)),
	})
	invGrad.Parent = sendInvBtn

	local invStroke = Instance.new("UIStroke")
	invStroke.Color = Color3.fromRGB(186, 156, 96)
	invStroke.Thickness = 1.1
	invStroke.Transparency = 0.25
	invStroke.Parent = sendInvBtn

	local resetBtn = Instance.new("TextButton")
	resetBtn.Name = "ResetBtn"
	resetBtn.Size = UDim2.new(0.27, -3, 0, 30)
	resetBtn.Position = UDim2.new(0.73, 3, 0, 128)
	resetBtn.BackgroundColor3 = Color3.fromRGB(242, 236, 224)
	resetBtn.BorderSizePixel = 0
	resetBtn.Font = Enum.Font.GothamBold
	resetBtn.Text = "RESET"
	resetBtn.TextColor3 = Color3.fromRGB(115, 92, 58)
	resetBtn.TextSize = 10
	resetBtn.AutoButtonColor = true
	resetBtn.Parent = body
	Instance.new("UICorner", resetBtn).CornerRadius = UDim.new(0, 8)
	local rStroke = Instance.new("UIStroke", resetBtn)
	rStroke.Color = Color3.fromRGB(196, 172, 122)
	rStroke.Thickness = 1
	rStroke.Transparency = 0.35

	local resizeHandle = Instance.new("TextButton")
	resizeHandle.Name = "ResizeHandle"
	resizeHandle.Size = UDim2.fromOffset(22, 22)
	resizeHandle.Position = UDim2.new(1, -22, 1, -22)
	resizeHandle.BackgroundTransparency = 1
	resizeHandle.Font = Enum.Font.GothamBold
	resizeHandle.Text = "◢"
	resizeHandle.TextSize = 12
	resizeHandle.TextColor3 = Color3.fromRGB(158, 128, 72)
	resizeHandle.TextTransparency = 0.25
	resizeHandle.AutoButtonColor = false
	resizeHandle.Parent = main

	local function applyMinimized()
		local mini = (Runtime.guiMinimized == true)
		body.Visible = not mini
		resizeHandle.Visible = not mini
		headerFix.Visible = not mini
		headerDivider.Visible = not mini
		main.Size = mini and UDim2.fromOffset(260, 34) or UDim2.fromOffset(260, 206)
		minBtn.Text = mini and "□" or "_"
	end

	local function refreshVisuals()
		local doneCnt = countMapKeys(Runtime.doneSenders)
		local leftCnt = Runtime.lastLeftCount or 0
		doneValLbl.Text = string.format("%d SENDER", doneCnt)
		leftValLbl.Text = string.format("%d SENDER", leftCnt)
		statusLbl.Text = currentStatus
		if Runtime.guiMinimized then
			titleLbl.Text = string.format("D:%d  L:%d  •  RCV", doneCnt, leftCnt)
		else
			titleLbl.Text = "AUTO RECEIVER"
		end

		if autoTradeEnabled then
			toggleBtn.Text = "STOP AUTO TRADE"
			toggleGrad.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0.0, Color3.fromRGB(186, 92, 78)),
				ColorSequenceKeypoint.new(1.0, Color3.fromRGB(152, 66, 56)),
			})
			toggleStroke.Color = Color3.fromRGB(130, 52, 44)
			stateDot.BackgroundColor3 = inTrade and Color3.fromRGB(205, 146, 38) or Color3.fromRGB(102, 142, 76)
		else
			toggleBtn.Text = "START AUTO TRADE"
			toggleGrad.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0.0, Color3.fromRGB(204, 162, 74)),
				ColorSequenceKeypoint.new(1.0, Color3.fromRGB(168, 125, 43)),
			})
			toggleStroke.Color = Color3.fromRGB(142, 102, 30)
			stateDot.BackgroundColor3 = Color3.fromRGB(158, 144, 118)
		end
	end

	updateGuiFn = refreshVisuals
	applyMinimized()
	refreshVisuals()

	table.insert(Runtime.connections, toggleBtn.Activated:Connect(function()
		autoTradeEnabled = not autoTradeEnabled
		if not autoTradeEnabled then
			lockedSenderName = nil
			setStatus(inTrade and "Stopping after trade" or "Paused")
			postReceiverStatusAsync("Paused", "")
		else
			setStatus("Starting...")
			postReceiverStatusAsync("Resumed", "")
		end
		saveState()
		refreshVisuals()
	end))

	local invBusy = false
	table.insert(Runtime.connections, sendInvBtn.Activated:Connect(function()
		if invBusy then
			return
		end
		invBusy = true
		sendInvBtn.Text = "SENDING..."
		task.spawn(function()
			local ok, msg = sendInventoryWebhook()
			if isAlive() then
				sendInvBtn.Text = ok and "SENT!" or (msg == "No webhook" and "NO WEBHOOK" or "FAILED")
			end
			task.wait(2.0)
			if isAlive() then
				sendInvBtn.Text = "SEND INV"
			end
			invBusy = false
		end)
	end))

	local resetArmedUntil = 0
	table.insert(Runtime.connections, resetBtn.Activated:Connect(function()
		local now = os.clock()
		if now > resetArmedUntil then
			resetArmedUntil = now + 3.0
			resetBtn.Text = "SURE?"
			task.delay(3.1, function()
				if isAlive() and os.clock() >= resetArmedUntil then
					resetBtn.Text = "RESET"
				end
			end)
			return
		end
		resetArmedUntil = 0
		Runtime.doneSenders = {}
		Runtime.tradedSenders = {}
		saveState()
		resetBtn.Text = "OK!"
		refreshVisuals()
		task.delay(1.0, function()
			if isAlive() then
				resetBtn.Text = "RESET"
			end
		end)
	end))

	local function setScale(newScale)
		Runtime.guiScale = math.clamp(newScale, 0.75, 1.85)
		uiScale.Scale = Runtime.guiScale
		saveState()
	end

	table.insert(Runtime.connections, zoomOutBtn.Activated:Connect(function()
		setScale(Runtime.guiScale - 0.15)
	end))
	table.insert(Runtime.connections, zoomInBtn.Activated:Connect(function()
		setScale(Runtime.guiScale + 0.15)
	end))
	table.insert(Runtime.connections, minBtn.Activated:Connect(function()
		Runtime.guiMinimized = not Runtime.guiMinimized
		applyMinimized()
		refreshVisuals()
		saveState()
	end))

	local dragging = false
	local dragStart = nil
	local startPos = nil

	table.insert(Runtime.connections, header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
		end
	end))

	local resizing = false
	local resizeStart = nil
	local resizeStartScale = 1.0

	table.insert(Runtime.connections, resizeHandle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			resizing = true
			resizeStart = input.Position
			resizeStartScale = uiScale.Scale
		end
	end))

	table.insert(Runtime.connections, UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if dragging and dragStart and startPos then
			local delta = input.Position - dragStart
			main.Position = UDim2.new(
				startPos.X.Scale,
				startPos.X.Offset + delta.X,
				startPos.Y.Scale,
				startPos.Y.Offset + delta.Y
			)
		elseif resizing and resizeStart then
			local delta = input.Position - resizeStart
			local avgDelta = (delta.X + delta.Y) * 0.5
			local nextScale = math.clamp(resizeStartScale + (avgDelta / 180), 0.75, 1.85)
			uiScale.Scale = nextScale
			Runtime.guiScale = nextScale
		end
	end))

	table.insert(Runtime.connections, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if dragging then
			dragging = false
			Runtime.guiPos = {
				xs = main.Position.X.Scale,
				xo = main.Position.X.Offset,
				ys = main.Position.Y.Scale,
				yo = main.Position.Y.Offset,
			}
			saveState()
		end
		if resizing then
			resizing = false
			saveState()
		end
	end))
end

pcall(createReceiverGui)

warn(string.format(
	"[Receiver] Aktif (runId=%d) | AutoTrade=%s | DONE=%d LEFT=%d | Scale=%.2f",
	MY_RUN_ID,
	tostring(autoTradeEnabled),
	countMapKeys(Runtime.doneSenders),
	Runtime.lastLeftCount or 0,
	Runtime.guiScale or 1.0
))
postReceiverStatusAsync(autoTradeEnabled and "Auto-started" or "Paused", "")

-- ── Main Loop ────────────────────────────────────────────────────
while isAlive() do
	if not inTrade and not teleportBusy then
		local myJobId = tostring(game.JobId or "")
		local candidates = fetchEligibleSenders()
		if not isAlive() then
			break
		end

		if not autoTradeEnabled then
			if currentStatus ~= "Paused" then
				setStatus("Paused")
			end
			task.wait(math.max(POLL_INTERVAL, 4))
			continue
		end

		if os.clock() < postTradeWaitUntil then
			task.wait(0.25)
			continue
		end

		if #candidates == 0 then
			lockedSenderName = nil
			postReceiverStatus("Idle (no sender > " .. tostring(MIN_POINTS) .. " TP / Fruits)", "")
		else
			local localSender = nil
			local localEntry = nil

			if lockedSenderName then
				local lockKey = trimLower(lockedSenderName)
				for _, entry in ipairs(candidates) do
					local uname = tostring(entry.username or "")
					if trimLower(uname) == lockKey then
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

				postReceiverStatus("Walking to " .. senderName, senderName)
				if walkToPlayer(localSender) and not inTrade and isAlive() and autoTradeEnabled then
					postReceiverStatus("Requesting " .. senderName, senderName)
					sendTradeRequestTo(localSender)

					local waitStart = os.clock()
					while not inTrade and autoTradeEnabled and (os.clock() - waitStart) < 3 and isAlive() do
						task.wait(0.1)
					end

					local tradeStart = os.clock()
					while inTrade and (os.clock() - tradeStart) < 20 and isAlive() do
						task.wait(0.1)
					end

					if inTrade and (os.clock() - tradeStart) >= 20 then
						resetTradeState()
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
						postReceiverStatus("Waiting sender / cooldown", candidates[1] and tostring(candidates[1].username) or "")
					end
				else
					postReceiverStatus("Staying (hop cooldown)", candidates[1] and tostring(candidates[1].username) or "")
				end
			end
		end
	end

	task.wait(lockedSenderName and math.min(POLL_INTERVAL, 2) or POLL_INTERVAL)
end
