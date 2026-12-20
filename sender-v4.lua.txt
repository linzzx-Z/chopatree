-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER v4 (MAX 6 PLAYERS HOP + STAY + BRIDGE + WSRB)
-- UPDATE v4:
--   1. Fix sender gamau ready & auto-cancel saat offer buah sudah masuk di server
--      tapi state.mine lokal belum ter-update (mis. trade fruits-only):
--      - Kurangi spam offer (default 2x @ 1.5s) agar tidak menimpa/debounce server
--      - Force-ready otomatis setelah offer terkirim meski mine lokal masih kosong
--      - Tidak lagi auto-cancel saat mine lokal belum ter-echo (opt-in via CancelOnUnconfirmedOffer)
--      - Tambah retry timer untuk ready + simpan snapshot offer terakhir
--      - Diagnostic log kini menampilkan stateCount, readyMine, readyTheirs secara utuh
--   2. Semua fitur v3 (WSRB, Nebula, anti-dobel runId, AutoFinish) tetap utuh
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().TradeConfig or {}

local BRIDGE_URL = Config.BridgeUrl or ""
local PLACE_ID = tonumber(Config.PlaceId) or game.PlaceId
local rawOnlyAccept = Config.OnlyAccept
local ONLY_ACCEPT = {}
if type(rawOnlyAccept) == "table" then
	ONLY_ACCEPT = rawOnlyAccept
elseif type(rawOnlyAccept) == "string" and rawOnlyAccept ~= "" then
	ONLY_ACCEPT = { rawOnlyAccept }
elseif type(rawOnlyAccept) == "number" then
	ONLY_ACCEPT = { rawOnlyAccept }
end

local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocolate", "Fruits" }
local FRUIT_MUTATION_FILTER = Config.FruitMutationFilter or Config.MutationFilter or { "Astral", "Divine", "Glitch", "Nebula" }
local GIANT_MIN = tonumber(Config.GiantMin) or 0
local MAX_FRUITS_PER_TRADE = math.max(1, tonumber(Config.MaxFruitsPerTrade) or 8)
local MAX_PLAYERS = tonumber(Config.MaxPlayers) or 6
local RESERVED_SLOTS = tonumber(Config.ReservedSlots) or 0
local HOP_CONFIRM_DELAY = tonumber(Config.HopConfirmDelay) or 2.5
local SYNC_INTERVAL = tonumber(Config.SyncInterval) or 8
local FPS_CAP = tonumber(Config.FpsCap) or 5

-- Pengaturan WSRB / Auto Finish
local WSRB_SYNC_INTERVAL = math.max(10, tonumber(Config.WsrbSyncInterval) or 12)
local AUTO_FINISH = (Config.AutoFinish ~= false)
local FINISH_MIN_TP = (Config.FinishMinPoints ~= nil) and tonumber(Config.FinishMinPoints) or 100
local FINISH_MIN_CHOC = (Config.FinishMinChocolate ~= nil) and tonumber(Config.FinishMinChocolate) or 0
local FINISH_GRACE_SECONDS = math.max(10, tonumber(Config.FinishGraceSeconds) or 20)
local FINISH_CONFIRM_CHECKS = math.max(2, tonumber(Config.FinishConfirmChecks) or 3)
local FINISH_ONLY_AFTER_TRADE = (Config.FinishOnlyAfterTrade == true)

local MAX_OFFER_RETRIES = math.max(1, tonumber(Config.MaxOfferRetries) or 2)
local OFFER_RETRY_INTERVAL = math.max(0.8, tonumber(Config.OfferRetryInterval) or 1.5)
local MAX_READY_RETRIES = math.max(1, tonumber(Config.MaxReadyRetries) or 5)
local READY_RETRY_INTERVAL = math.max(0.7, tonumber(Config.ReadyRetryInterval) or 1.0)
local FORCE_READY_IF_UNCONFIRMED = (Config.ForceReadyIfUnconfirmed ~= false)
local CANCEL_ON_UNCONFIRMED_OFFER = (Config.CancelOnUnconfirmedOffer == true)
local TRADING_BRIDGE_COOLDOWN = 4.0
local ACCEPT_COOLDOWN = 0.7
local POPUP_CLICK_COOLDOWN = 0.8
local LOG_COOLDOWN = 2.0

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

-- ── Anti-dobel eksekusi ──────────────────────────────────────────
getgenv()._SenderRuntime = getgenv()._SenderRuntime or { runId = 0, connections = {} }
local Runtime = getgenv()._SenderRuntime
Runtime.connections = Runtime.connections or {}
for _, conn in ipairs(Runtime.connections) do
	pcall(function() conn:Disconnect() end)
end
Runtime.connections = {}
Runtime.runId = (Runtime.runId or 0) + 1
local MY_RUN_ID = Runtime.runId

local function isAlive()
	return Runtime.runId == MY_RUN_ID
end

-- ── Helper WSRB (WService) ───────────────────────────────────────
local function getWService()
	local okG, g = pcall(function()
		return (type(getgenv) == "function") and getgenv() or nil
	end)
	if okG and g and type(g.WService) == "table" then
		return g.WService
	end
	if type(WService) == "table" then
		return WService
	end
	if type(_G) == "table" and type(_G.WService) == "table" then
		return _G.WService
	end
	return nil
end

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local scriptStartedAt = os.clock()
local currentStatus = "Booting"
local currentWsrbStatus = "Booting"
local teleportBusy = false
local inTrade = false
local activePartnerName = ""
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
local offerSnap = {
	pts = 0,
	choc = 0,
	fruits = {},
	stateCount = 0,
	readyRetryPending = false,
	forceReadyLogged = false,
}
local lastTradingBridgeAt = -999
local lastAcceptAt = {}
local lastPopupClickAt = -999
local lastLogAt = {}

local lastWsrbPushAt = -999
local postTradeWaitUntil = 0
local completedAnyTrade = false
local emptyStockStreak = 0
local finishedCalled = false

local function logThrottled(key, ...)
	local now = os.clock()
	if (now - (lastLogAt[key] or -999)) >= LOG_COOLDOWN then
		lastLogAt[key] = now
		warn(...)
	end
end

local function trimStr(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trimLower(s)
	return string.lower(trimStr(s))
end

local function formatCompact(n)
	local num = tonumber(n) or 0
	local sign = num < 0 and "-" or ""
	local a = math.abs(num)
	local units = {
		{ 1e21, "Sx" },
		{ 1e18, "Qi" },
		{ 1e15, "Qa" },
		{ 1e12, "T" },
		{ 1e9, "B" },
		{ 1e6, "M" },
		{ 1e3, "K" },
	}
	for _, u in ipairs(units) do
		if a >= u[1] then
			local v = a / u[1]
			local fmt = (v >= 100) and "%.0f%s" or "%.2f%s"
			local out = string.format(fmt, v, u[2])
			out = out:gsub("(%..-)0+([A-Za-z]+)$", "%1%2"):gsub("%.([A-Za-z]+)$", "%1%2")
			return sign .. out
		end
	end
	return sign .. tostring(math.floor(a))
end

local function safeEncode(value)
	if value == nil then
		return "nil"
	end
	if typeof(value) == "Instance" then
		return value:GetFullName()
	end
	if type(value) ~= "table" then
		return tostring(value)
	end
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(value)
	end)
	if ok and type(encoded) == "string" then
		return encoded
	end
	local parts = {}
	for k, v in pairs(value) do
		table.insert(parts, tostring(k) .. "=" .. tostring(v))
	end
	return "{" .. table.concat(parts, ", ") .. "}"
end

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
	offerSnap.pts = 0
	offerSnap.choc = 0
	offerSnap.fruits = {}
	offerSnap.stateCount = 0
	offerSnap.readyRetryPending = false
	offerSnap.forceReadyLogged = false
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
	local target = trimLower(value)
	if target == "" then
		return false
	end
	for _, entry in ipairs(list) do
		if trimLower(entry) == target then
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

local function setStatus(txt, wsrbTxt)
	currentStatus = tostring(txt)
	if wsrbTxt then
		currentWsrbStatus = tostring(wsrbTxt)
	end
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

local function scanFilteredFruitsSummary()
	local bd = { Divine = 0, Astral = 0, Glitch = 0, Nebula = 0, Giant = 0 }
	local seen = {}
	local totalMatched = 0
	local roots = { LocalPlayer:FindFirstChild("Backpack"), LocalPlayer.Character }

	if not hasStat("Fruits") then
		return bd, 0
	end

	for _, root in ipairs(roots) do
		if root then
			for _, item in ipairs(root:GetChildren()) do
				if matchesFruitFilter(item) then
					local rawUid = item:GetAttribute("Uid")
					local key = (rawUid ~= nil and tostring(rawUid) ~= "") and ("uid:" .. tostring(rawUid)) or ("dbg:" .. item:GetDebugId())
					if not seen[key] then
						seen[key] = true
						totalMatched = totalMatched + 1
						local mut = trimLower(item:GetAttribute("Mutation"))
						if mut == "divine" then
							bd.Divine = bd.Divine + 1
						elseif mut == "astral" then
							bd.Astral = bd.Astral + 1
						elseif mut == "glitch" then
							bd.Glitch = bd.Glitch + 1
						elseif mut == "nebula" then
							bd.Nebula = bd.Nebula + 1
						end
						if GIANT_MIN > 0 and getGiantPercent(item) >= GIANT_MIN then
							bd.Giant = bd.Giant + 1
						end
					end
				end
			end
		end
	end

	return bd, totalMatched
end

local function isStockEmptyForFinish()
	local tp = getAttrNum("TimePoints")
	local choc = getAttrNum("Chocolate")
	local _, fruitsAll = scanFilteredFruitsSummary()

	local hasTpLeft = hasStat("TimePoints") and (tp > FINISH_MIN_TP)
	local hasChocLeft = hasStat("Chocolate") and (choc > FINISH_MIN_CHOC)
	local hasFruitsLeft = hasStat("Fruits") and (fruitsAll > 0)

	return (not hasTpLeft and not hasChocLeft and not hasFruitsLeft), tp, choc, fruitsAll
end

-- ── Sync WSRB (Status + Tabel TP/Chocolate/Fruits + Inventory) ───
local function buildWsrbStatus(tp, choc, fruitsCnt, customText)
	if customText and customText ~= "" then
		return customText
	end
	if finishedCalled then
		return "Done: stock empty"
	end
	if teleportBusy then
		return string.format("Hop %d/%d • %s Fr", #Players:GetPlayers(), MAX_PLAYERS, formatCompact(fruitsCnt))
	end
	if inTrade then
		local pName = (activePartnerName ~= "" and activePartnerName:sub(1, 10)) or "rcv"
		return string.format("Trading w/ %s • %s TP", pName, formatCompact(tp))
	end
	local hasAny = (hasStat("TimePoints") and tp > FINISH_MIN_TP)
		or (hasStat("Chocolate") and choc > FINISH_MIN_CHOC)
		or (hasStat("Fruits") and fruitsCnt > 0)
	if hasAny then
		return string.format(
			"Stock %s TP • %s Ch • %d Fr",
			formatCompact(tp),
			formatCompact(choc),
			math.floor(fruitsCnt)
		)
	end
	return string.format("Empty check %d/%d", emptyStockStreak, FINISH_CONFIRM_CHECKS)
end

local function pushWsrb(force, customStatus)
	local ws = getWService()
	if not ws or not isAlive() then
		return
	end
	local now = os.clock()
	if not force and (now - lastWsrbPushAt) < WSRB_SYNC_INTERVAL then
		return
	end
	lastWsrbPushAt = now

	local tp = getAttrNum("TimePoints")
	local choc = getAttrNum("Chocolate")
	local bd, fruitsCnt = scanFilteredFruitsSummary()
	local statusLine = buildWsrbStatus(tp, choc, fruitsCnt, customStatus)
	currentWsrbStatus = statusLine

	if type(ws.track) == "function" then
		pcall(function()
			ws.track({
				Status = statusLine,
				TP = math.floor(tp),
				Chocolate = math.floor(choc),
				Fruits = math.floor(fruitsCnt),
				Divine = bd.Divine,
				Astral = bd.Astral,
				Glitch = bd.Glitch,
				Nebula = bd.Nebula,
				Giant = bd.Giant,
				Done = finishedCalled and 1 or 0,
			})
		end)
	end

	if type(ws.inventory) == "function" then
		local invItems = {}
		local defs = {
			{ key = "Nebula", rarity = "Nebula", rank = 5 },
			{ key = "Glitch", rarity = "Glitch", rank = 4 },
			{ key = "Divine", rarity = "Divine", rank = 3 },
			{ key = "Astral", rarity = "Astral", rank = 2 },
			{ key = "Giant", rarity = "Giant", rank = 1 },
		}
		for _, d in ipairs(defs) do
			local cnt = bd[d.key] or 0
			if cnt > 0 then
				table.insert(invItems, {
					id = "fruit:" .. d.key,
					name = d.key .. " Fruit",
					kind = "Fruit",
					rarity = d.rarity,
					rank = d.rank,
					count = cnt,
				})
			end
		end
		pcall(function()
			ws.inventory(invItems)
		end)
	end
end

local function pushWsrbAsync(force, customStatus)
	task.spawn(pushWsrb, force, customStatus)
end

-- ── Sync Bridge (Google Apps Script) ─────────────────────────────
local function postBridge(extraStatus)
	if BRIDGE_URL == "" or not requestFunc or not isAlive() then
		return
	end

	local tp = getAttrNum("TimePoints")
	local choc = getAttrNum("Chocolate")
	local bd, fruitsCount = scanFilteredFruitsSummary()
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
		divine = bd.Divine,
		astral = bd.Astral,
		glitch = bd.Glitch,
		nebula = bd.Nebula,
		giant = bd.Giant,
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

local function triggerFinishAccount(tp, choc, fruitsCnt)
	if finishedCalled or not AUTO_FINISH then
		return
	end
	finishedCalled = true
	local reason = string.format(
		"Trade stock empty (TP=%s, Choc=%s, Fruits=%d)",
		formatCompact(tp),
		formatCompact(choc),
		math.floor(fruitsCnt)
	)
	setStatus("Finished: " .. reason, "Done: stock empty")
	warn("[Sender] " .. reason .. " -> memanggil WService.finish()...")

	postBridge("Finished (Empty)")
	pushWsrb(true, "Done: stock empty")

	local ws = getWService()
	if ws and type(ws.finish) == "function" then
		local ok, err = pcall(function()
			ws.finish(reason)
		end)
		if not ok then
			warn("[Sender] WService.finish error:", tostring(err))
		end
	else
		warn("[Sender] WService.finish tidak tersedia di environment ini (pastikan folder WSRB & pool 'Finished accounts go to' sudah diset).")
	end
end

local tpFailConn = TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if not isAlive() then
		return
	end
	if player == LocalPlayer then
		teleportBusy = false
		setStatus("Hop failed: " .. tostring(teleportResult), "Hop failed")
		warn("[Sender] Teleport gagal:", tostring(teleportResult), tostring(errorMessage))
		pushWsrbAsync(true, "Hop failed")
	end
end)
table.insert(Runtime.connections, tpFailConn)

local function hopServer(reason)
	if teleportBusy or finishedCalled then
		return
	end
	teleportBusy = true
	setStatus("Hopping (" .. tostring(reason) .. ")", "Hop server (" .. tostring(#Players:GetPlayers()) .. "/" .. tostring(MAX_PLAYERS) .. ")")
	postBridgeAsync()
	pushWsrbAsync(true)

	pcall(function()
		TeleportService:Teleport(PLACE_ID, LocalPlayer)
	end)

	task.delay(8, function()
		if isAlive() then
			teleportBusy = false
		end
	end)
end

local function formatOnlyAccept()
	if #ONLY_ACCEPT == 0 then
		return "(semua)"
	end
	local out = {}
	for _, entry in ipairs(ONLY_ACCEPT) do
		table.insert(out, tostring(entry))
	end
	return table.concat(out, ", ")
end

local function resolvePlayer(ref)
	if typeof(ref) == "Instance" then
		if ref:IsA("Player") then
			return ref
		end
		return nil
	end
	if type(ref) == "table" then
		return nil
	end
	local num = tonumber(ref)
	if num then
		return Players:GetPlayerByUserId(num)
	end
	if type(ref) == "string" then
		local clean = trimStr(ref):gsub("^@", "")
		if clean == "" then
			return nil
		end
		local exact = Players:FindFirstChild(clean)
		if exact and exact:IsA("Player") then
			return exact
		end
		local low = string.lower(clean)
		for _, plr in ipairs(Players:GetPlayers()) do
			if string.lower(plr.Name) == low then
				return plr
			end
		end
		for _, plr in ipairs(Players:GetPlayers()) do
			if string.lower(plr.DisplayName) == low then
				return plr
			end
		end
	end
	return nil
end

local function isSelfPlayer(ref)
	if typeof(ref) == "Instance" then
		return ref == LocalPlayer
	end
	if type(ref) == "table" then
		return false
	end
	local num = tonumber(ref)
	if num and num == LocalPlayer.UserId then
		return true
	end
	if type(ref) == "string" then
		local low = string.lower(trimStr(ref):gsub("^@", ""))
		if low ~= "" and low == string.lower(LocalPlayer.Name) then
			return true
		end
	end
	return false
end

local function matchesOnlyAcceptEntry(ref)
	if #ONLY_ACCEPT == 0 then
		return true
	end
	if ref == nil or type(ref) == "table" or type(ref) == "boolean" then
		return false
	end

	local p = resolvePlayer(ref)
	local pId = p and p.UserId or tonumber(ref)
	local pName = p and string.lower(p.Name) or string.lower(trimStr(ref):gsub("^@", ""))

	for _, entry in ipairs(ONLY_ACCEPT) do
		local entryStr = trimStr(entry):gsub("^@", "")
		local entryLow = string.lower(entryStr)
		local entryNum = tonumber(entryStr)
		local targetPlr = resolvePlayer(entryStr)

		if p then
			if (entryNum and entryNum == p.UserId)
				or (entryLow ~= "" and entryLow == string.lower(p.Name))
				or (targetPlr and targetPlr.UserId == p.UserId)
			then
				return true
			end
		else
			if (pId and entryNum and pId == entryNum)
				or (pName ~= "" and entryLow ~= "" and pName == entryLow)
				or (pName ~= "" and targetPlr and (pName == string.lower(targetPlr.Name) or pName == string.lower(targetPlr.DisplayName)))
			then
				return true
			end
		end
	end
	return false
end

local function isOnlyAcceptAllowed(ref)
	return matchesOnlyAcceptEntry(ref)
end

local INVITER_KEYS = {
	"sender", "from", "inviter", "requester", "partner", "player", "user", "other", "target",
	"fromPlayer", "senderPlayer", "inviterPlayer", "requesterPlayer",
	"fromId", "senderId", "inviterId", "requesterId", "partnerId", "fromUserId", "senderUserId", "userId",
	"fromName", "senderName", "inviterName", "requesterName", "partnerName", "username", "name", "displayName",
}

local NON_INVITE_ACTIONS = {
	toast = true, notify = true, notification = true, error = true, err = true,
	warn = true, warning = true, info = true, cooldown = true, busy = true,
	declined = true, decline = true, cancelled = true, canceled = true, cancel = true,
	accepted = true, accept = true, ready = true, complete = true, completed = true,
	done = true, success = true, fail = true, failed = true, message = true, msg = true,
	chat = true, system = true, status = true, update = true, sync = true, refresh = true,
	inventory = true, result = true,
}

local function extractInviterFromTable(tbl)
	if type(tbl) ~= "table" then
		return nil, nil
	end
	for _, key in ipairs(INVITER_KEYS) do
		local val = tbl[key]
		if val ~= nil and type(val) ~= "boolean" and type(val) ~= "table" then
			if not isSelfPlayer(val) then
				local plr = resolvePlayer(val)
				if plr then
					return val, plr
				end
				if matchesOnlyAcceptEntry(val) then
					return val, nil
				end
			end
		end
	end
	if tbl.id ~= nil and tonumber(tbl.id) then
		local plr = Players:GetPlayerByUserId(tonumber(tbl.id))
		if plr and plr ~= LocalPlayer then
			return tbl.id, plr
		end
	end
	for _, val in pairs(tbl) do
		if val ~= nil and type(val) ~= "boolean" and type(val) ~= "table" and not isSelfPlayer(val) then
			if typeof(val) == "Instance" and val:IsA("Player") then
				return val, val
			end
			local plr = resolvePlayer(val)
			if plr and plr ~= LocalPlayer then
				return val, plr
			end
		end
	end
	return nil, nil
end

local function extractInviterRef(action, data, extra1, extra2)
	local candidates = { data, extra1, extra2 }
	for _, cand in ipairs(candidates) do
		if cand ~= nil then
			if type(cand) == "table" then
				local ref, plr = extractInviterFromTable(cand)
				if ref ~= nil then
					return ref, plr
				end
			elseif typeof(cand) == "Instance" and cand:IsA("Player") then
				if cand ~= LocalPlayer then
					return cand, cand
				end
			elseif type(cand) == "number" then
				local plr = Players:GetPlayerByUserId(cand)
				if plr and plr ~= LocalPlayer then
					return cand, plr
				end
			elseif type(cand) == "string" then
				if not isSelfPlayer(cand) then
					local plr = resolvePlayer(cand)
					if plr and plr ~= LocalPlayer then
						return cand, plr
					end
				end
			end
		end
	end
	if typeof(action) == "Instance" and action:IsA("Player") and action ~= LocalPlayer then
		return action, action
	end
	return nil, nil
end

local function isReceiverPlayer(plr)
	if not plr or plr == LocalPlayer then
		return false
	end
	if #ONLY_ACCEPT > 0 then
		return isOnlyAcceptAllowed(plr)
	end
	return false
end

local function hasReceiverInServer()
	for _, plr in ipairs(Players:GetPlayers()) do
		if isReceiverPlayer(plr) then
			return true, plr.Name
		end
	end
	return false, ""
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

local function getButtonText(btn)
	local txt = btn:IsA("TextButton") and btn.Text or ""
	if txt == "" then
		local subLbl = btn:FindFirstChildWhichIsA("TextLabel")
		if subLbl then
			txt = subLbl.Text
		end
	end
	return tostring(txt or "")
end

local function findPopupContainer(label)
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	local cur = label.Parent
	for _ = 1, 5 do
		if not cur or cur == pGui then
			break
		end
		if cur:IsA("GuiObject") then
			for _, d in ipairs(cur:GetDescendants()) do
				if (d:IsA("TextButton") or d:IsA("ImageButton")) and isTrulyVisible(d) then
					local combined = string.lower(d.Name .. " " .. getButtonText(d))
					if string.find(combined, "accept", 1, true) or string.find(combined, "decline", 1, true) then
						return cur
					end
				end
			end
		end
		cur = cur.Parent
	end
	return nil
end

local function popupTextMatchesOnlyAccept(lowText)
	if #ONLY_ACCEPT == 0 then
		return true
	end
	local prefix = string.match(lowText, "^(.-)%s*wants to trade") or ""
	local cleanPrefix = trimStr(prefix):gsub("^@", ""):gsub("[%p%s]+$", "")

	for _, entry in ipairs(ONLY_ACCEPT) do
		local entryClean = trimStr(entry):gsub("^@", "")
		local entryLow = string.lower(entryClean)
		local targetPlr = resolvePlayer(entryClean)

		local namesToCheck = {}
		if entryLow ~= "" then
			table.insert(namesToCheck, entryLow)
		end
		if targetPlr then
			table.insert(namesToCheck, string.lower(targetPlr.Name))
			local dispLow = string.lower(trimStr(targetPlr.DisplayName))
			if dispLow ~= "" then
				table.insert(namesToCheck, dispLow)
			end
		end

		for _, candidate in ipairs(namesToCheck) do
			if candidate ~= "" then
				if cleanPrefix ~= "" and cleanPrefix == candidate then
					return true
				end
				if string.find(lowText, candidate, 1, true) then
					return true
				end
			end
		end
	end
	return false
end

local function scanAndHandlePopup()
	if inTrade or finishedCalled or not isAlive() then
		return false
	end
	if (os.clock() - lastPopupClickAt) < POPUP_CLICK_COOLDOWN then
		return false
	end
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not pGui then return false end

	for _, obj in ipairs(pGui:GetDescendants()) do
		if obj:IsA("TextLabel") and isTrulyVisible(obj) then
			local low = string.lower(tostring(obj.Text or ""))
			if string.find(low, "wants to trade", 1, true) then
				local container = findPopupContainer(obj)
				if container then
					local promptAllowed = popupTextMatchesOnlyAccept(low)
					for _, btn in ipairs(container:GetDescendants()) do
						if (btn:IsA("TextButton") or btn:IsA("ImageButton")) and isTrulyVisible(btn) then
							local labelText = getButtonText(btn)
							local combined = string.lower(btn.Name .. " " .. labelText)
							if promptAllowed then
								if string.find(combined, "accept", 1, true) and not string.find(combined, "decline", 1, true) then
									lastPopupClickAt = os.clock()
									logThrottled("popup_accept", "[Sender] Popup Accept diklik:", tostring(obj.Text))
									clickButtonAllSignals(btn)
									return true
								end
							else
								if string.find(combined, "decline", 1, true) or string.lower(trimStr(labelText)) == "decline" then
									lastPopupClickAt = os.clock()
									logThrottled("popup_decline", "[Sender] Popup Decline diklik (tidak cocok OnlyAccept [" .. formatOnlyAccept() .. "]):", tostring(obj.Text))
									clickButtonAllSignals(btn)
									return true
								end
							end
						end
					end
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
	local m = type(stateData) == "table" and (stateData.mine or stateData.yours or stateData.ours) or nil
	local mPts = type(m) == "table" and (tonumber(m.points) or 0) or -1
	local mChoc = type(m) == "table" and (tonumber(m.chocolate) or 0) or -1
	local mFr = type(m) == "table" and countTableEntries(m.fruits) or -1
	local sample = fruitsList[1]
	warn(string.format(
		"[Sender] Offer #%d belum terbaca di state lokal | pts=%d choc=%d fruits=%d | stateCount=%d readyMine=%s readyTheirs=%s mine=[pts=%d choc=%d fr=%d] | dataKeys=%s | sample=%s | uid=%s | mut=%s",
		attempt,
		ptsVal,
		chocVal,
		#fruitsList,
		offerSnap.stateCount,
		tostring(type(stateData) == "table" and stateData.readyMine),
		tostring(type(stateData) == "table" and stateData.readyTheirs),
		mPts,
		mChoc,
		mFr,
		table.concat(keys, ","),
		sample and sample.Name or "nil",
		sample and tostring(sample:GetAttribute("Uid")) or "nil",
		sample and tostring(sample:GetAttribute("Mutation")) or "nil"
	))
end

local function pushOfferAndReady(stateData)
	if not inTrade or not isAlive() then
		return
	end
	local sid = tradeSessionId
	local activeState = (type(stateData) == "table" and stateData) or lastStateData

	local ptsVal = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
	local chocVal = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
	local fruitsList = collectFilteredFruits(MAX_FRUITS_PER_TRADE)

	local hasLiveItems = (ptsVal > 0 or chocVal > 0 or #fruitsList > 0)
	local hasSnapItems = (offerSnap.pts > 0 or offerSnap.choc > 0 or #offerSnap.fruits > 0)

	if not hasLiveItems and not (offeredInSession and hasSnapItems) then
		local equippedCount = countEquippedMatchingFruits()
		if equippedCount > 0 then
			logThrottled("equipped_fruit", string.format("[Sender] %d fruit cocok ada di Character (equipped), bukan Backpack.", equippedCount))
		end
		if not emptyCheckPending then
			emptyCheckPending = true
			task.delay(1.0, function()
				emptyCheckPending = false
				if inTrade and sid == tradeSessionId and isAlive() then
					local p = hasStat("TimePoints") and getAttrNum("TimePoints") or 0
					local c = hasStat("Chocolate") and getAttrNum("Chocolate") or 0
					local f = collectFilteredFruits(MAX_FRUITS_PER_TRADE)
					if p <= 0 and c <= 0 and #f == 0 and not offeredInSession then
						warn("[Sender] Auto-cancel karena TP, Chocolate, dan Fruits cocok sama-sama 0.")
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

	local readyPts = hasLiveItems and ptsVal or offerSnap.pts
	local readyChoc = hasLiveItems and chocVal or offerSnap.choc
	local readyFruits = hasLiveItems and fruitsList or offerSnap.fruits

	local payload = {
		pets = {},
		chocolate = readyChoc,
		fruits = readyFruits,
		points = readyPts,
		eggs = {},
	}

	local mine = type(activeState) == "table" and (activeState.mine or activeState.yours or activeState.ours) or nil
	if type(mine) == "table" then
		local minePts = tonumber(mine.points) or 0
		local mineChoc = tonumber(mine.chocolate) or 0
		local mineFruits = countTableEntries(mine.fruits)
		local mineHasItems = (minePts > 0 or mineChoc > 0 or mineFruits > 0)
		local usingForceReady = false

		if not mineHasItems then
			if offerAttempts < MAX_OFFER_RETRIES then
				if (os.clock() - lastOfferAt) >= OFFER_RETRY_INTERVAL then
					offerAttempts = offerAttempts + 1
					lastOfferAt = os.clock()
					offeredInSession = true
					offerSnap.pts = readyPts
					offerSnap.choc = readyChoc
					offerSnap.fruits = readyFruits

					local ok, err = pcall(function()
						tradeRemote:FireServer("offer", payload)
					end)
					if not ok then
						warn("[Sender] FireServer offer error:", tostring(err))
					end

					if offerAttempts >= 2 then
						logOfferDiagnostic(offerAttempts, activeState, readyPts, readyChoc, readyFruits)
					end
				end

				if not retryPending then
					retryPending = true
					task.delay(OFFER_RETRY_INTERVAL + 0.1, function()
						retryPending = false
						if inTrade and sid == tradeSessionId and isAlive() then
							pushOfferAndReady(lastStateData)
						end
					end)
				end
				return
			end

			if not FORCE_READY_IF_UNCONFIRMED then
				if CANCEL_ON_UNCONFIRMED_OFFER and not cancelAfterFailPending then
					cancelAfterFailPending = true
					logOfferDiagnostic(offerAttempts, activeState, readyPts, readyChoc, readyFruits)
					warn("[Sender] Auto-cancel karena offer tetap kosong di server setelah " .. tostring(MAX_OFFER_RETRIES) .. "x percobaan.")
					task.delay(1.5, function()
						if inTrade and sid == tradeSessionId and isAlive() then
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

			usingForceReady = true
			if not offerSnap.forceReadyLogged then
				offerSnap.forceReadyLogged = true
				warn(string.format(
					"[Sender] mine masih kosong di state lokal (stateCount=%d) setelah %dx offer -> lanjut force-ready (tidak auto-cancel).",
					offerSnap.stateCount,
					offerAttempts
				))
			end
		end

		if activeState.readyMine == true then
			return
		end

		if readyAttempts < MAX_READY_RETRIES then
			if (os.clock() - lastReadyAt) >= READY_RETRY_INTERVAL then
				readyAttempts = readyAttempts + 1
				lastReadyAt = os.clock()
				sentReadyInSession = true
				if usingForceReady then
					logThrottled("force_ready_" .. tostring(readyAttempts), string.format(
						"[Sender] Force-ready #%d dikirim | pts=%d choc=%d fruits=%d",
						readyAttempts,
						readyPts,
						readyChoc,
						#readyFruits
					))
				end
				local ok, err = pcall(function()
					tradeRemote:FireServer("ready", true, {
						chocolate = readyChoc,
						points = readyPts,
						fruits = readyFruits,
						pets = {},
					})
				end)
				if not ok then
					warn("[Sender] FireServer ready error:", tostring(err))
				end
			end

			if readyAttempts < MAX_READY_RETRIES and not offerSnap.readyRetryPending then
				offerSnap.readyRetryPending = true
				task.delay(READY_RETRY_INTERVAL + 0.15, function()
					offerSnap.readyRetryPending = false
					if inTrade and sid == tradeSessionId and isAlive() then
						pushOfferAndReady(lastStateData)
					end
				end)
			end
		elseif usingForceReady and CANCEL_ON_UNCONFIRMED_OFFER and not cancelAfterFailPending then
			cancelAfterFailPending = true
			warn("[Sender] Auto-cancel karena force-ready " .. tostring(MAX_READY_RETRIES) .. "x tetap tidak terkonfirmasi.")
			pcall(function()
				tradeRemote:FireServer("cancel")
			end)
		end
		return
	end

	if not offeredInSession then
		offeredInSession = true
		offerSnap.pts = readyPts
		offerSnap.choc = readyChoc
		offerSnap.fruits = readyFruits
		local ok, err = pcall(function()
			tradeRemote:FireServer("offer", payload)
		end)
		if not ok then
			warn("[Sender] FireServer offer error:", tostring(err))
		end
	end

	task.wait(0.15)
	if not inTrade or sid ~= tradeSessionId or not isAlive() then
		return
	end

	if not sentReadyInSession then
		sentReadyInSession = true
		local ok, err = pcall(function()
			tradeRemote:FireServer("ready", true, {
				chocolate = readyChoc,
				points = readyPts,
				fruits = readyFruits,
				pets = {},
			})
		end)
		if not ok then
			warn("[Sender] FireServer ready error:", tostring(err))
		end
	end
end

local pGui = LocalPlayer:WaitForChild("PlayerGui")
table.insert(Runtime.connections, pGui.DescendantAdded:Connect(function(desc)
	if desc:IsA("GuiObject") and isAlive() then
		task.defer(scanAndHandlePopup)
	end
end))

task.spawn(function()
	while isAlive() do
		scanAndHandlePopup()
		task.wait(0.25)
	end
end)

table.insert(Runtime.connections, tradeRemote.OnClientEvent:Connect(function(action, data, extra1, extra2)
	if not isAlive() then
		return
	end

	if action == "state" and type(data) == "table" then
		local partnerRef, partnerPlr = extractInviterRef(nil, data.partner, data.partnerName, extra1)
		if partnerPlr and not isOnlyAcceptAllowed(partnerPlr) then
			warn(string.format("[Sender] State partner %s (%d) tidak ada di OnlyAccept [%s], cancel.", partnerPlr.Name, partnerPlr.UserId, formatOnlyAccept()))
			pcall(function()
				tradeRemote:FireServer("cancel")
			end)
			return
		elseif partnerRef ~= nil and not partnerPlr and not isOnlyAcceptAllowed(partnerRef) then
			warn(string.format("[Sender] State partner %s tidak dikenali/tidak di OnlyAccept [%s], log saja.", tostring(partnerRef), formatOnlyAccept()))
		end

		local enteringTrade = not inTrade
		if enteringTrade then
			tradeSessionId = tradeSessionId + 1
			resetTradeSessionState()
		end
		inTrade = true
		overLimitSince = nil
		lastStateData = data
		offerSnap.stateCount = offerSnap.stateCount + 1
		activePartnerName = (partnerPlr and partnerPlr.Name) or (type(data.partnerName) == "string" and data.partnerName) or tostring(partnerRef or "")
		setStatus("Trading", "Trading w/ " .. (activePartnerName:sub(1, 10) ~= "" and activePartnerName:sub(1, 10) or "rcv"))

		if enteringTrade or (os.clock() - lastTradingBridgeAt) >= TRADING_BRIDGE_COOLDOWN then
			lastTradingBridgeAt = os.clock()
			postBridgeAsync("Trading")
		end
		if enteringTrade then
			pushWsrbAsync(true)
		end

		pushOfferAndReady(data)
		return
	elseif action == "closed" then
		if offeredInSession or sentReadyInSession then
			completedAnyTrade = true
		end
		tradeSessionId = tradeSessionId + 1
		inTrade = false
		activePartnerName = ""
		postTradeWaitUntil = os.clock() + 3.5
		resetTradeSessionState()
		setStatus("Idle / Waiting")
		task.delay(1.0, function()
			if isAlive() then
				postBridgeAsync()
				pushWsrbAsync(true)
			end
		end)
		return
	end

	if inTrade then
		logThrottled("evt_intrade_" .. tostring(action), "[Sender] Event trade saat inTrade:", tostring(action), safeEncode(data))
		return
	end

	local actionLow = string.lower(tostring(action or ""))
	if NON_INVITE_ACTIONS[actionLow] then
		logThrottled("evt_noninvite_" .. actionLow, "[Sender] Event non-invite diabaikan:", tostring(action), safeEncode(data))
		return
	end

	local inviterRef, inviterPlayer = extractInviterRef(action, data, extra1, extra2)
	if inviterRef == nil then
		logThrottled("evt_unknown_" .. actionLow, "[Sender] Event trade tidak dikenali:", tostring(action), safeEncode(data), safeEncode(extra1))
		scanAndHandlePopup()
		return
	end

	if isOnlyAcceptAllowed(inviterPlayer or inviterRef) then
		local acceptKey = inviterPlayer and tostring(inviterPlayer.UserId) or tostring(inviterRef)
		if (os.clock() - (lastAcceptAt[acceptKey] or -999)) < ACCEPT_COOLDOWN then
			return
		end
		lastAcceptAt[acceptKey] = os.clock()
		logThrottled("evt_accept_" .. acceptKey, "[Sender] Accept trade request dari:", inviterPlayer and inviterPlayer.Name or tostring(inviterRef))
		scanAndHandlePopup()
		pcall(function()
			if inviterPlayer then
				tradeRemote:FireServer("accept", inviterPlayer)
				tradeRemote:FireServer("accept", inviterPlayer.UserId)
			elseif type(data) == "table" then
				tradeRemote:FireServer("accept", data)
			end
			tradeRemote:FireServer("accept")
		end)
		return
	end

	if inviterPlayer then
		logThrottled(
			"evt_decline_" .. tostring(inviterPlayer.UserId),
			string.format("[Sender] Decline request dari %s (%d) karena tidak ada di OnlyAccept [%s]", inviterPlayer.Name, inviterPlayer.UserId, formatOnlyAccept())
		)
		scanAndHandlePopup()
		pcall(function()
			tradeRemote:FireServer("decline", inviterPlayer)
			tradeRemote:FireServer("decline", inviterPlayer.UserId)
		end)
	else
		logThrottled("evt_unconfirmed_" .. tostring(inviterRef), "[Sender] Ref tidak terkonfirmasi player:", tostring(action), safeEncode(data))
	end
end))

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
			if isAlive() and not teleportBusy and not finishedCalled then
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

table.insert(Runtime.connections, Players.PlayerAdded:Connect(function(plr)
	if not isAlive() then
		return
	end
	if isReceiverPlayer(plr) then
		overLimitSince = nil
		return
	end
	task.wait(0.5)
	if isAlive() then
		checkPlayerCap()
	end
end))

warn(string.format(
	"[Sender v4] Aktif (runId=%d) | OnlyAccept=[%s] | GiantMin=%s | MaxFruits=%d | Mutations=[%s] | AutoFinish=%s | MinTP=%d MinChoc=%d | ForceReady=%s",
	MY_RUN_ID,
	formatOnlyAccept(),
	tostring(GIANT_MIN),
	MAX_FRUITS_PER_TRADE,
	table.concat(FRUIT_MUTATION_FILTER, ", "),
	tostring(AUTO_FINISH),
	FINISH_MIN_TP,
	FINISH_MIN_CHOC,
	tostring(FORCE_READY_IF_UNCONFIRMED)
))

if not checkPlayerCap() then
	setStatus("Idle / Waiting")
	postBridgeAsync()
	pushWsrbAsync(true)
end

task.spawn(function()
	while isAlive() do
		task.wait(SYNC_INTERVAL)
		if not isAlive() then
			break
		end

		local readyForFinishCheck = AUTO_FINISH
			and not finishedCalled
			and not inTrade
			and not teleportBusy
			and game:IsLoaded()
			and LocalPlayer.Character ~= nil
			and LocalPlayer:FindFirstChild("Backpack") ~= nil
			and os.clock() >= postTradeWaitUntil
			and (os.clock() - scriptStartedAt) >= FINISH_GRACE_SECONDS
			and ((not FINISH_ONLY_AFTER_TRADE) or completedAnyTrade)

		local isEmpty, tp, choc, fruitsCnt = isStockEmptyForFinish()

		if readyForFinishCheck and isEmpty then
			emptyStockStreak = emptyStockStreak + 1
			setStatus(string.format("Stock empty (%d/%d)", emptyStockStreak, FINISH_CONFIRM_CHECKS))
			if emptyStockStreak >= FINISH_CONFIRM_CHECKS then
				triggerFinishAccount(tp, choc, fruitsCnt)
			end
		else
			if not isEmpty then
				emptyStockStreak = 0
			end
			if not finishedCalled and not checkPlayerCap() and not inTrade then
				local hasRcv, rcvName = hasReceiverInServer()
				if hasRcv then
					setStatus(
						"Receiver in server",
						string.format("Matched %s • %d Fr", rcvName:sub(1, 10), math.floor(fruitsCnt))
					)
				else
					local hasAny = (hasStat("TimePoints") and tp > FINISH_MIN_TP)
						or (hasStat("Chocolate") and choc > FINISH_MIN_CHOC)
						or (hasStat("Fruits") and fruitsCnt > 0)
					if hasAny then
						setStatus(string.format("Ready (%s TP | %s Choc | %d Fruits)", formatCompact(tp), formatCompact(choc), math.floor(fruitsCnt)))
					else
						setStatus("Farming / Waiting")
					end
				end
			end
		end

		if not finishedCalled then
			postBridge()
			pushWsrb(false)
		end
	end
end)
