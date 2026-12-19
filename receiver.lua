-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER (ONLY JOIN SENDER JOBID)
-- LOCK BY BRIDGE FRUITSCOUNT | SINGLE ORANGE WEBHOOK + LIVE CONSOLE SYNC
-- UPDATE: TAMBAH MUTASI NEBULA + FIX WEBHOOK SPAM:
--   1. Anti-dobel instance (runId + disconnect koneksi lama + guard queue_on_teleport)
--   2. Cek status "closed" + verifikasi delta saldo/fruit sebelum kirim webhook
--   3. Dedup signature webhook + jeda minimal + deteksi HTTP 429 (rate limit)
--   4. Reset state bersih saat trade timeout / close + fallback diff mutasi (termasuk Nebula)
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
local WEBHOOK_MIN_INTERVAL = math.max(0.5, tonumber(Config.WebhookMinInterval) or 2.0)
local WEBHOOK_DEDUP_SECONDS = math.max(2, tonumber(Config.WebhookDedupSeconds) or 15)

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
}
local Runtime = getgenv()._ReceiverRuntime
Runtime.attemptedJobs = Runtime.attemptedJobs or {}
Runtime.lastTeleportUnix = Runtime.lastTeleportUnix or 0
Runtime.connections = Runtime.connections or {}
Runtime.recentWebhookSigs = Runtime.recentWebhookSigs or {}
Runtime.lastWebhookAt = Runtime.lastWebhookAt or 0
Runtime.webhookBackoffUntil = Runtime.webhookBackoffUntil or 0
Runtime.webhookSending = false

-- Matikan koneksi & loop dari eksekusi receiver sebelumnya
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

-- Guard agar queue_on_teleport tidak menumpuk berkali-kali di server yang sama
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
	PollInterval = %s,
	FpsCap = %s,
	HopCooldown = %s,
	GiantMin = %s,
	MaxFruitsPerTrade = %s,
	WebhookMinInterval = %s,
	WebhookDedupSeconds = %s,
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
		tostring(MAX_FRUITS_PER_TRADE),
		tostring(WEBHOOK_MIN_INTERVAL),
		tostring(WEBHOOK_DEDUP_SECONDS)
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
local tradeStartSnapshot = nil
local sentReady = false
local teleportBusy = false

local lockedSenderName = nil
local postTradeWaitUntil = 0
local emptyTradeStreak = {}
local skipSenderUntil = {}
local lastTradingBridgeAt = -999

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

local function trimLower(v)
	return string.lower((tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", "")))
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
	if statusText then currentStatus = tostring(statusText) end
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

local function sendCombinedWebhook(pts, choc, fruitsCount, fruitsBreakdown, senderName, afterSnapshot)
	if WEBHOOK_URL == "" or not requestFunc or not isAlive() then
		return false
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
			if (fruitsBreakdown.Nebula or 0) > 0 then table.insert(parts, "Nebula: " .. fruitsBreakdown.Nebula) end
			if (fruitsBreakdown.Giant or 0) > 0 then table.insert(parts, "Giant: " .. fruitsBreakdown.Giant) end
			if #parts > 0 then
				line = line .. " _(" .. table.concat(parts, " • ") .. ")_"
			end
		end
		table.insert(receivedLines, line)
	end

	if #receivedLines == 0 then
		return false
	end

	local snap = afterSnapshot or captureHoldingSnapshot()
	local mutCounts = snap.counts
	local mutTotal = snap.matchedTotal
	local curPts = snap.points
	local curChoc = snap.chocolate

	-- Dedup signature agar event ganda tidak mengirim webhook duplikat
	local nowClock = os.clock()
	pruneWebhookSigs(nowClock)
	local sig = string.format(
		"%s|%d|%d|%d|%d|%d|%d",
		string.lower(tostring(senderName or "unknown")),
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

	-- Jaga jarak antar webhook & hormati backoff jika sempat kena 429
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

	local holdingFruitsText = string.format(
		"**Total: %s**\n✨ Divine: **%s** • 🌌 Astral: **%s** • ⚡ Glitch: **%s** • 🌠 Nebula: **%s** • 🗿 Giant: **%s**",
		formatNumber(mutTotal),
		formatNumber(mutCounts.Divine),
		formatNumber(mutCounts.Astral),
		formatNumber(mutCounts.Glitch),
		formatNumber(mutCounts.Nebula),
		formatNumber(mutCounts.Giant)
	)
	local balanceText = string.format(
		"⏱️ TimePoints: **%s** • 🍫 Chocolate: **%s**",
		formatNumber(curPts),
		formatNumber(curChoc)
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
	if not targetPlayer or not targetPlayer.Parent or not isAlive() then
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
			if not isAlive() or inTrade or not targetPlayer.Parent or os.clock() > deadline then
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
			while not moved and (os.clock() - stepStart) < 2.5 and not inTrade and isAlive() do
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
		while not moved and (os.clock() - stepStart) < 3 and not inTrade and isAlive() do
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
	if not targetPlayer or not targetPlayer.Parent or not isAlive() then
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
			postReceiverStatusAsync("Trading", activePartnerName or "")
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
		-- Abaikan event closed nyasar/duplikat kalau sedang tidak dalam sesi trade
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
				local key = string.lower(senderName)
				local function registerFailedTrade(reasonMsg)
					if senderName ~= "" and senderName ~= "nil" then
						emptyTradeStreak[key] = (emptyTradeStreak[key] or 0) + 1
						if emptyTradeStreak[key] >= 2 then
							skipSenderUntil[key] = nowUnix() + 30
							if lockedSenderName and string.lower(lockedSenderName) == key then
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
					postReceiverStatusAsync("Trade cancelled, waiting", lockedSenderName or "")
					return
				end

				task.spawn(function()
					local wantPts = hasStat("TimePoints") and snapPts > 0
					local wantChoc = hasStat("Chocolate") and snapChoc > 0
					local wantFruits = hasStat("Fruits") and snapFruits > 0

					if not wantPts and not wantChoc and not wantFruits then
						registerFailedTrade(nil)
						postReceiverStatusAsync("Trade finished (empty), syncing", lockedSenderName or "")
						return
					end

					local after = nil
					local ptsConfirmed = false
					local chocConfirmed = false
					local fruitsConfirmed = false
					local gainPts = 0
					local gainChoc = 0
					local gainFruits = 0

					-- Poll sampai 2.0 detik supaya atribut & Backpack selesai replikasi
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

							-- Threshold 50% untuk memfilter tick pasif (+1/min TP) saat trade batal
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
							"[Receiver] Skip webhook (saldo/fruit tidak bertambah — kemungkinan cancel/gagal) | sender=%s offer=[%d TP | %d Choc | %d Fruits]",
							senderName,
							snapPts,
							snapChoc,
							snapFruits
						))
						postReceiverStatusAsync("Trade unconfirmed, syncing", lockedSenderName or "")
						return
					end

					local actualPts = ptsConfirmed and math.min(snapPts, gainPts) or (serverDone and wantPts and snapPts or 0)
					local actualChoc = chocConfirmed and math.min(snapChoc, gainChoc) or (serverDone and wantChoc and snapChoc or 0)
					local actualFruits = fruitsConfirmed and math.min(snapFruits, gainFruits) or (serverDone and wantFruits and snapFruits or 0)

					if actualPts <= 0 and actualChoc <= 0 and actualFruits <= 0 then
						registerFailedTrade(nil)
						postReceiverStatusAsync("Trade finished (0 gain), syncing", lockedSenderName or "")
						return
					end

					if senderName ~= "" and senderName ~= "nil" then
						emptyTradeStreak[key] = 0
						skipSenderUntil[key] = nil
					end

					-- Jika breakdown dari event state kosong/tidak terbaca, hitung selisih Backpack+Character (termasuk Nebula)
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
					postReceiverStatus("Trade finished, syncing bridge", lockedSenderName or "")
					sendCombinedWebhook(actualPts, actualChoc, actualFruits, snapBreakdown, senderName, after)
				end)
			end
		end

		postReceiverStatusAsync("Verifying trade result", lockedSenderName or "")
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
		postReceiverStatusAsync("Teleport failed, staying put", "")
	end
end)
table.insert(Runtime.connections, tpFailConn)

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
		if isAlive() then
			teleportBusy = false
		end
	end)

	return ok
end

warn(string.format(
	"[Receiver] Aktif (runId=%d) | Mutations=[Divine, Astral, Glitch, Nebula, Giant] | WebhookMinInterval=%.1fs | Dedup=%ds",
	MY_RUN_ID,
	WEBHOOK_MIN_INTERVAL,
	WEBHOOK_DEDUP_SECONDS
))
postReceiverStatusAsync("Auto-started", "")

while isAlive() do
	if not inTrade and not teleportBusy then
		if os.clock() < postTradeWaitUntil then
			task.wait(0.25)
			continue
		end

		local myJobId = tostring(game.JobId or "")
		local candidates = fetchEligibleSenders()
		if not isAlive() then
			break
		end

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
				if walkToPlayer(localSender) and not inTrade and isAlive() then
					postReceiverStatus("Sending trade request", senderName)
					sendTradeRequestTo(localSender)

					local waitStart = os.clock()
					while not inTrade and (os.clock() - waitStart) < 3 and isAlive() do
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
