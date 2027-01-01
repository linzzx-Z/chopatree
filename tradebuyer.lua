-- ═══════════════════════════════════════════════════
-- LINZZX AUTO TRADE BUYER — EXACT LOGIC EDITION
-- Core engine: 100% menggunakan logika verified dari auto-trade-buyer.lua_2
--   - Lock player berdasarkan UserId (anti salah player)
--   - Multi-batch otomatis + verifikasi delta & UID (anti over-offer, anti double-send, fix force-ready)
--   - Glassmorphism UI (White / Dark mode), font bersih Gotham, tanpa simbol warna pada item
--   - Tab navigasi: TRADE | WEBHOOK | HISTORY
--   - Multi-mutasi sekaligus + jumlah exact per mutasi + filter Giant (%)
--   - Tombol CLEAR (reset item tanpa menghapus webhook/history)
--   - Discord Webhook oranye (#FF7F00) + Copy link Discord
--   - Penyimpanan persisten: LINZZX_Trade/config.json & LINZZX_Trade/history.json
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

-- Urutan join pemain di server untuk prioritas antrian (yang lebih dulu join didahulukan).
local joinSeq = 0
local joinRank = {}
local function rememberJoin(plr)
	if not plr then return end
	local ok, uid = pcall(function()
		return plr.UserId
	end)
	if not ok or uid == nil then return end
	if joinRank[uid] == nil then
		joinSeq = joinSeq + 1
		joinRank[uid] = joinSeq
	end
end
for _, plr in ipairs(Players:GetPlayers()) do rememberJoin(plr) end
Players.PlayerAdded:Connect(rememberJoin)
Players.PlayerRemoving:Connect(function(plr)
	local ok, uid = pcall(function()
		return plr and plr.UserId
	end)
	if ok and uid ~= nil then joinRank[uid] = nil end
end)

-- ═══════════════════════════════════════════════════
-- CONFIG BOT TOKO — edit 2 baris di bawah ini
-- Cloud phone: pakai URL https dari cloudflared (JANGAN IP lokal)
-- Bisa juga diisi dari loader lewat getgenv().TOKO_URL / getgenv().TOKO_KEY
-- ═══════════════════════════════════════════════════
local ENV = (type(getgenv) == "function" and getgenv()) or _G
local TOKO_URL = ENV.TOKO_URL or "http://192.168.1.10:8081"
local TOKO_KEY = ENV.TOKO_KEY or "isi_sama_dengan_API_KEY"
local AUTO_ORDER_DEFAULT = true

local STORE_URL = tostring(TOKO_URL or ""):gsub("%s+", ""):gsub("/+$", "")
local STORE_KEY = tostring(TOKO_KEY or ""):gsub("%s+", "")
local send = request or http_request or (syn and syn.request) or (fluxus and fluxus.request) or (http and http.request)

local function storeConfigError()
	if type(send) ~= "function" then
		return "Executor tidak mendukung HTTP request"
	end
	if STORE_URL == "" or STORE_URL == "..." then
		return "Isi TOKO_URL di config atas"
	end
	if STORE_KEY == "" or STORE_KEY == "isi_sama_dengan_API_KEY" then
		return "Isi TOKO_KEY di config atas"
	end
	return nil
end

local function storeCall(action, data)
	data = data or {}
	data.account = LocalPlayer.Name
	local ok, res = pcall(send, {
		Url = STORE_URL .. "/api/" .. action,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json", ["X-Key"] = STORE_KEY },
		Body = HttpService:JSONEncode(data),
	})
	if not ok or not res then
		warn("[BuyerTrade] Toko gagal:", action, ok and "no response" or res)
		return nil
	end
	local httpCode = res.StatusCode or res.statusCode or res.status or 0
	if httpCode ~= 200 then
		warn("[BuyerTrade] Toko gagal:", action, httpCode)
		return nil
	end
	local okDecode, body = pcall(function()
		return HttpService:JSONDecode(res.Body or res.body or "")
	end)
	if not okDecode or type(body) ~= "table" then return nil end
	return body
end

local Service = {}
-- Daftar username yang sedang di server, diurutkan dari yang paling duluan join.
local function serverPlayerNames()
	local names = {}
	local ok, list = pcall(function()
		return Players:GetPlayers()
	end)
	if not ok or type(list) ~= "table" then return names end
	local ranked = {}
	for i, plr in ipairs(list) do
		local okName, n = pcall(function()
			return plr.Name
		end)
		if okName and type(n) == "string" and n ~= "" then
			local rank = i
			local okUid, uid = pcall(function()
				return plr.UserId
			end)
			if okUid and uid ~= nil and joinRank[uid] ~= nil then
				rank = joinRank[uid]
			end
			ranked[#ranked + 1] = { name = n, rank = rank, order = i }
		end
	end
	table.sort(ranked, function(a, b)
		if a.rank ~= b.rank then return a.rank < b.rank end
		return a.order < b.order
	end)
	for i, entry in ipairs(ranked) do names[i] = entry.name end
	return names
end
function Service.getOrder(current)
	local res = storeCall("order", {
		players = serverPlayerNames(),
		current = current and tostring(current) or "",
	})
	if res == nil then return nil, false end
	if type(res.order) == "table" then return res.order, true end
	return nil, true
end
function Service.orderInfo(code)
	local res = storeCall("order_info", { code = code })
	if res == nil then return nil, false end
	if type(res.order) == "table" then return res.order, true end
	return nil, true
end
function Service.track(stats) return storeCall("track", { stats = stats }) end
function Service.inventory(items) return storeCall("inventory", { items = items }) end
function Service.status(code, state, note)
	return storeCall("status", { code = code, state = state, reason = note or "" })
end
function Service.progress(code, items, inv)
	return storeCall("progress", { code = code, items = items or {}, inv = inv })
end
function Service.done(code, items, inv)
	for _ = 1, 5 do
		local res = storeCall("done", { code = code, items = items or {}, inv = inv })
		if res then return res end
		task.wait(3)
	end
	return nil
end
function Service.fail(code, reason, fatal) return storeCall("fail", { code = code, reason = reason, fatal = fatal == true }) end
function Service.finish(reason) return storeCall("finish", { reason = reason }) end
local collectInventoryItems

-- ── Konstanta (sama persis dengan versi verified) ────────────────
local GUI_NAME = "AutoTradeBuyerGlassGUI"
local FOLDER_NAME = "LINZZX_Trade"
local CONFIG_PATH = FOLDER_NAME .. "/config.json"
local HISTORY_PATH = FOLDER_NAME .. "/history.json"
local DISCORD_INVITE = "https://discord.gg/htSNZtjHd"
local WEBHOOK_COLOR_ORANGE = 0xFF7F00 -- #FF7F00 (16744192)
local MAX_HISTORY_ITEMS = 100

local MAX_FRUITS_PER_TRADE = 8 -- sesuai logika verified; ubah ke 25 jika server mengizinkan 25 slot
local MAX_OFFER_RETRIES = 2
local OFFER_RETRY_INTERVAL = 1.5
local MAX_READY_RETRIES = 5
local READY_RETRY_INTERVAL = 1.0
local MAX_BATCH_RETRIES = 4
local TRADE_REQUEST_WAIT = 4.0
local TRADE_TIMEOUT = 28.0
local POST_TRADE_COOLDOWN = 2.2
local VERIFY_POLL_INTERVAL = 0.2
local VERIFY_MAX_SECONDS = 4.4
local MOUNT_NUDGE_Y = 24
local POPUP_CLICK_COOLDOWN = 0.8
local ACCEPT_COOLDOWN = 0.7
-- Debug log trade (set getgenv().TRADE_DEBUG = true di loader untuk log detail tiap batch/state)
local TRADE_DEBUG = ENV.TRADE_DEBUG == true
local PET_OFFER_PROBE_INTERVAL = 0.55 -- jeda antar percobaan format payload pets

-- ── Anti-dobel eksekusi ──────────────────────────────────────────
getgenv()._BuyerTradeRuntime = getgenv()._BuyerTradeRuntime or {
	runId = 0,
	connections = {},
	uiConnections = {},
	guiPos = nil,
	guiScale = 1.0,
	minimized = false,
	activeTab = "trade",
}
local Runtime = getgenv()._BuyerTradeRuntime
if type(Runtime.connections) == "table" then
	for _, conn in ipairs(Runtime.connections) do
		pcall(function() conn:Disconnect() end)
	end
end
if type(Runtime.uiConnections) == "table" then
	for _, conn in ipairs(Runtime.uiConnections) do
		pcall(function() conn:Disconnect() end)
	end
end
Runtime.connections = {}
Runtime.uiConnections = {}
Runtime.runId = (Runtime.runId or 0) + 1
local MY_RUN_ID = Runtime.runId

local function isAlive()
	return Runtime.runId == MY_RUN_ID
end

-- ── Helper umum ──────────────────────────────────────────────────
local function trimStr(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trimLower(s)
	return string.lower(trimStr(s))
end

local function formatTitleCase(str)
	local s = trimStr(str)
	if s == "" then
		return "Normal"
	end
	return (s:gsub("(%a)([%w_']*)", function(a, b)
		return string.upper(a) .. string.lower(b)
	end))
end

local function formatInt(n)
	local v = math.floor(tonumber(n) or 0)
	local sign = v < 0 and "-" or ""
	local s = tostring(math.abs(v))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	if out:sub(1, 1) == "," then
		out = out:sub(2)
	end
	return sign .. out
end

-- Parse ketat: hanya terima integer murni atau grup ribuan valid (10.000 / 10,000 / 10_000).
-- Tolak desimal (1.5), huruf (10k), atau angka negatif agar tidak pernah salah kirim.
local function parseExactInteger(raw)
	local s = trimStr(raw)
	if s == "" then
		return 0, true, ""
	end
	s = s:gsub("[%s_]", "")
	if s:match("^%d+$") then
		local n = tonumber(s)
		if n and n >= 0 and n == math.floor(n) then
			return n, true, ""
		end
		return nil, false, "Angka tidak valid"
	end
	if s:match("^%d%d?%d?%.%d%d%d(%.%d%d%d)*$") then
		local clean = s:gsub("%.", "")
		local n = tonumber(clean)
		if n and n >= 0 and n == math.floor(n) then
			return n, true, ""
		end
	end
	if s:match("^%d%d?%d?,%d%d%d(,%d%d%d)*$") then
		local clean = s:gsub(",", "")
		local n = tonumber(clean)
		if n and n >= 0 and n == math.floor(n) then
			return n, true, ""
		end
	end
	return nil, false, "Gunakan angka bulat penuh (mis. 10000)"
end

local function getAttrNum(attrName)
	local val = LocalPlayer:GetAttribute(attrName)
	local n = tonumber(val) or 0
	if n < 0 then
		return 0
	end
	return math.floor(n)
end

local function countTableEntries(tbl)
	if type(tbl) ~= "table" then
		return 0
	end
	local n = #tbl
	if n > 0 then
		return n
	end
	local c = 0
	for _ in pairs(tbl) do
		c = c + 1
	end
	return c
end

local function hasAnyKey(tbl)
	if type(tbl) ~= "table" then
		return false
	end
	return next(tbl) ~= nil
end

local function getFruitKey(item)
	local rawUid = item:GetAttribute("Uid")
	if rawUid ~= nil and trimStr(rawUid) ~= "" then
		return "uid:" .. trimStr(rawUid)
	end
	return "dbg:" .. item:GetDebugId()
end

local function getFruitMutInfo(item)
	local raw = item:GetAttribute("Mutation")
	local clean = trimStr(raw)
	if clean == "" then
		return "normal", "Normal"
	end
	return string.lower(clean), formatTitleCase(clean)
end

local function getFruitGiantPercent(item)
	if not item then
		return nil
	end
	local nameLow = string.lower(tostring(item.Name or ""))
	local pctStr = string.match(nameLow, "giant%s*%+?%s*(%d+%.?%d*)%%")
	if pctStr then
		local namePct = tonumber(pctStr)
		if namePct and namePct > 0 then
			return namePct
		end
	end
	for _, attrName in ipairs({ "Giant", "GiantPercent", "GiantPct", "Size", "Scale", "Weight", "SizePercent", "ScalePercent" }) do
		local v = item:GetAttribute(attrName)
		if type(v) == "number" and v > 0 then
			return v
		elseif type(v) == "boolean" and v == true then
			return 100
		elseif type(v) == "string" then
			local num = tonumber((string.match(v, "(%d+%.?%d*)")))
			if num and num > 0 then
				return num
			end
		end
	end
	local mutLow = string.lower(trimStr(item:GetAttribute("Mutation")))
	local mutPct = string.match(mutLow, "giant%s*%+?%s*(%d+%.?%d*)%%")
	if mutPct then
		return tonumber(mutPct)
	end
	if string.find(nameLow, "giant", 1, true) then
		return 0
	end
	return nil
end

local function isFruitTool(item)
	return typeof(item) == "Instance" and item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil
end

local PET_PRODUCT_LIST = { "Crystal Fox", "Crystal Golem", "Baby Magma Titan", "Penguin", "Snowman", "Cookie Golem" }
local PET_CANONICAL = {}
for _, petName in ipairs(PET_PRODUCT_LIST) do
	PET_CANONICAL[string.lower((string.gsub(petName, "[%s_%-]", "")))] = petName
end

local function compactProductKey(raw)
	return (string.lower(trimStr(raw)):gsub("[%s_%-%+%%]", ""))
end

local function getPetCanonicalName(raw)
	if raw == nil then return nil end
	local key = compactProductKey(tostring(raw))
	if key == "" then return nil end
	if PET_CANONICAL[key] then return PET_CANONICAL[key] end
	for compactKey, canon in pairs(PET_CANONICAL) do
		if #compactKey >= 4 and string.find(key, compactKey, 1, true) then
			return canon
		end
	end
	return nil
end

local PET_ATTR_NAMES = { "Species", "Pet", "PetName", "PetType", "PetSpecies", "PetId", "Type", "DisplayName", "Name" }

local function isNonFruitTool(item)
	return typeof(item) == "Instance" and item:IsA("Tool") and not isFruitTool(item) and item:GetAttribute("Fruit") == nil
end

local function getPetName(item)
	if not isNonFruitTool(item) then return nil end
	local canon = getPetCanonicalName(item.Name)
	if canon then return canon end
	for _, attrName in ipairs(PET_ATTR_NAMES) do
		local val = item:GetAttribute(attrName)
		if val ~= nil then
			canon = getPetCanonicalName(val)
			if canon then return canon end
		end
	end
	return nil
end

-- Cocokkan tool non-fruit di Backpack dengan nama pet yang diminta order.
-- Toleran terhadap nama tool yang ada tambahan (mis. "Giant Crystal Fox") atau nama di atribut.
local function petMatchesSpec(item, specName)
	if not isNonFruitTool(item) then return false end
	local needKey = compactProductKey(tostring(specName or ""))
	if needKey == "" then return false end
	local candidates = { item.Name, item.ToolTip }
	for _, attrName in ipairs(PET_ATTR_NAMES) do
		local val = item:GetAttribute(attrName)
		if type(val) == "string" or type(val) == "number" then
			candidates[#candidates + 1] = tostring(val)
		end
	end
	for _, cand in ipairs(candidates) do
		if cand ~= nil and tostring(cand) ~= "" then
			local ck = compactProductKey(tostring(cand))
			if ck == needKey or string.find(ck, needKey, 1, true) then
				return true
			end
		end
	end
	return false
end

-- Debug logger: detail instance/attribute dan state trade untuk diagnosis pet.
local function describeInstShort(inst, maxAttrs)
	if typeof(inst) ~= "Instance" then return tostring(inst) end
	local parts = {}
	local ok, attrs = pcall(function() return inst:GetAttributes() end)
	if ok and type(attrs) == "table" then
		for k, v in pairs(attrs) do
			local val
			if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then
				val = tostring(v)
			else
				val = "<" .. typeof(v) .. ">"
			end
			parts[#parts + 1] = tostring(k) .. "=" .. val
			if maxAttrs and #parts >= maxAttrs then break end
		end
	end
	table.sort(parts)
	local tip = ""
	if inst:IsA("Tool") then tip = " tip=" .. tostring(inst.ToolTip) end
	return string.format("%s[%s]%s attrs={%s}", tostring(inst.Name), tostring(inst.ClassName), tip, table.concat(parts, ","))
end

local function logBackpackPets(tag)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if not bp then
		warn("[BuyerTrade][PET] " .. tostring(tag) .. " Backpack=nil")
		return
	end
	local n, lines = 0, {}
	for _, item in ipairs(bp:GetChildren()) do
		if isNonFruitTool(item) then
			n = n + 1
			if #lines < 25 then
				lines[#lines + 1] = describeInstShort(item, 12)
			end
		end
	end
	warn(string.format("[BuyerTrade][PET] %s Backpack non-fruit=%d: %s", tostring(tag), n, table.concat(lines, " | ")))
end

local function summarizeTradeState(data)
	if type(data) ~= "table" then return tostring(data) end
	local out = {}
	for k, v in pairs(data) do
		if type(v) == "table" then
			local inner = {}
			for kk, vv in pairs(v) do
				if type(vv) == "table" then
					local items = {}
					for k3, v3 in pairs(vv) do
						if #items < 8 then
							local label = typeof(v3) == "Instance" and tostring(v3.Name) or tostring(v3)
							items[#items + 1] = tostring(k3) .. ":" .. label
						end
					end
					inner[#inner + 1] = tostring(kk) .. "=[" .. table.concat(items, ",") .. "; n=" .. tostring(countTableEntries(vv)) .. "]"
				elseif typeof(vv) == "Instance" then
					inner[#inner + 1] = tostring(kk) .. "=" .. tostring(vv.Name)
				else
					inner[#inner + 1] = tostring(kk) .. "=" .. tostring(vv)
				end
			end
			table.sort(inner)
			out[#out + 1] = tostring(k) .. "{" .. table.concat(inner, ",") .. "}"
		elseif typeof(v) == "Instance" then
			out[#out + 1] = tostring(k) .. "=" .. tostring(v.Name)
		else
			out[#out + 1] = tostring(k) .. "=" .. tostring(v)
		end
	end
	table.sort(out)
	return table.concat(out, " ; ")
end

local function isToolStillHeld(key)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if typeof(item) == "Instance" and item:IsA("Tool") and getFruitKey(item) == key then
				return true, "backpack"
			end
		end
	end
	local ch = LocalPlayer.Character
	if ch then
		for _, item in ipairs(ch:GetChildren()) do
			if typeof(item) == "Instance" and item:IsA("Tool") and getFruitKey(item) == key then
				return true, "character"
			end
		end
	end
	return false, nil
end

local function matchesGiantFilter(item, giantOnly, minGiantPct)
	if not giantOnly then
		return true
	end
	local pct = getFruitGiantPercent(item)
	if pct == nil then
		return false
	end
	local req = tonumber(minGiantPct) or 0
	if req > 0 and pct < req then
		return false
	end
	return true
end

local function scanFruitSet(root)
	local found = {}
	if not root then
		return found
	end
	for _, item in ipairs(root:GetChildren()) do
		if isFruitTool(item) then
			found[getFruitKey(item)] = item
		end
	end
	return found
end

local function isFruitStillHeld(key)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isFruitTool(item) and getFruitKey(item) == key then
				return true, "backpack"
			end
		end
	end
	local ch = LocalPlayer.Character
	if ch then
		for _, item in ipairs(ch:GetChildren()) do
			if isFruitTool(item) and getFruitKey(item) == key then
				return true, "character"
			end
		end
	end
	return false, nil
end

local function countAllBackpackFruits()
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if not bp then return 0 end
	local seen = {}
	local c = 0
	for _, item in ipairs(bp:GetChildren()) do
		if isFruitTool(item) then
			local k = getFruitKey(item)
			if not seen[k] then
				seen[k] = true
				c = c + 1
			end
		end
	end
	return c
end

-- ── Config & History Persistence (LINZZX_Trade/) ─────────────────
local Config = {
	webhookUrl = "",
	webhookEnabled = false,
	webhookMode = "order", -- "order" | "batch"
	accountLabel = "",
	theme = "white", -- "white" | "dark"
	guiScale = 1.0,
	autoOrder = AUTO_ORDER_DEFAULT, -- auto ambil order dari bot toko (config atas)
}

local History = {} -- array of records (index 1 = newest)

local function ensureFolder()
	if type(isfolder) == "function" and type(makefolder) == "function" then
		pcall(function()
			if not isfolder(FOLDER_NAME) then
				makefolder(FOLDER_NAME)
			end
		end)
	end
end

local function saveConfig()
	if type(writefile) ~= "function" then return false end
	ensureFolder()
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(Config)
	end)
	if not ok or not encoded then return false end
	local okW = pcall(function()
		writefile(CONFIG_PATH, encoded)
	end)
	return okW
end

local function loadConfig()
	if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
	local exists = false
	pcall(function() exists = isfile(CONFIG_PATH) end)
	if not exists then return end
	local okR, raw = pcall(function() return readfile(CONFIG_PATH) end)
	if not okR or type(raw) ~= "string" or raw == "" then return end
	local okD, data = pcall(function() return HttpService:JSONDecode(raw) end)
	if not okD or type(data) ~= "table" then return end
	if type(data.webhookUrl) == "string" then Config.webhookUrl = data.webhookUrl end
	if type(data.webhookEnabled) == "boolean" then Config.webhookEnabled = data.webhookEnabled end
	if data.webhookMode == "batch" or data.webhookMode == "order" then Config.webhookMode = data.webhookMode end
	if type(data.accountLabel) == "string" then Config.accountLabel = data.accountLabel end
	if data.theme == "dark" or data.theme == "white" then Config.theme = data.theme end
	if type(data.autoOrder) == "boolean" then Config.autoOrder = data.autoOrder end
	if tonumber(data.guiScale) then
		Config.guiScale = math.clamp(tonumber(data.guiScale), 0.72, 1.75)
		Runtime.guiScale = Config.guiScale
	end
end

local function saveHistory()
	if type(writefile) ~= "function" then return false end
	ensureFolder()
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(History)
	end)
	if not ok or not encoded then return false end
	local okW = pcall(function()
		writefile(HISTORY_PATH, encoded)
	end)
	return okW
end

local function loadHistory()
	if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
	local exists = false
	pcall(function() exists = isfile(HISTORY_PATH) end)
	if not exists then return end
	local okR, raw = pcall(function() return readfile(HISTORY_PATH) end)
	if not okR or type(raw) ~= "string" or raw == "" then return end
	local okD, data = pcall(function() return HttpService:JSONDecode(raw) end)
	if okD and type(data) == "table" then
		History = data
	end
end

local function addHistoryRecord(rec)
	table.insert(History, 1, rec)
	while #History > MAX_HISTORY_ITEMS do
		table.remove(History)
	end
	saveHistory()
end

-- ── State terstruktur (hemat register local) ─────────────────────
local App = {
	selectedBuyerId = nil,
	selectedBuyerName = "",
	useTP = false,
	useChoc = false,
	tpText = "",
	chocText = "",
	giantOnly = false,
	giantMinText = "",
	selectedMuts = {}, -- [mutKeyLow] = true
	mutQtyText = {},   -- [mutKeyLow] = "5"
	scan = {
		tp = 0,
		choc = 0,
		totalFruits = 0,
		totalGiantCount = 0,
		mutList = {},      -- array of { key, label, count, giantCount }
		mutMap = {},       -- [mutKeyLow] = count
		mutLabelMap = {},  -- [mutKeyLow] = label
		equippedCount = 0,
		players = {},      -- array of Player
	},
	running = false,
	order = nil,
	inTrade = false,
	verifying = false,
	sessionId = 0,
	batch = nil,
	lastAcceptAt = {},
	lastPopupAt = -999,
	statusText = "Siap — pilih player & isi jumlah",
	statusKind = "idle", -- idle | active | warn | error | done
	webhookStatus = "Belum dites",
	webhookStatusKind = "idle",
	autoStatusText = "Menunggu order...",
	autoStatusKind = "idle",
}

local UI = {
	mutRowControls = {}, -- [mutKey] = { chk, box }
}

loadConfig()
loadHistory()

-- ── Helper Clipboard & Discord Webhook (#FF7F00) ─────────────────
local function copyToClipboard(str)
	local fn = setclipboard or toclipboard or (syn and syn.write_clipboard)
	if type(fn) == "function" then
		local ok = pcall(fn, tostring(str))
		return ok
	end
	return false
end

local function getHttpRequestFn()
	if type(http_request) == "function" then return http_request end
	if type(request) == "function" then return request end
	if syn and type(syn.request) == "function" then return syn.request end
	if fluxus and type(fluxus.request) == "function" then return fluxus.request end
	if http and type(http.request) == "function" then return http.request end
	return nil
end

local function formatBreakdownFromMap(countsMap, labelMap)
	local parts = {}
	local keys = {}
	for k, v in pairs(countsMap or {}) do
		if v and v > 0 then
			table.insert(keys, k)
		end
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		local lbl = (labelMap and labelMap[k]) or formatTitleCase(k)
		table.insert(parts, string.format("%s x%d", lbl, countsMap[k]))
	end
	return table.concat(parts, ", ")
end

local function setWebhookStatus(text, kind)
	App.webhookStatus = tostring(text or "")
	App.webhookStatusKind = kind or "idle"
	if UI.whStatusLbl then
		UI.whStatusLbl.Text = App.webhookStatus
		if kind == "error" then
			UI.whStatusLbl.TextColor3 = Color3.fromRGB(202, 72, 66)
		elseif kind == "done" then
			UI.whStatusLbl.TextColor3 = Color3.fromRGB(56, 152, 92)
		elseif kind == "active" then
			UI.whStatusLbl.TextColor3 = Color3.fromRGB(48, 134, 206)
		else
			UI.whStatusLbl.TextColor3 = (Config.theme == "dark") and Color3.fromRGB(162, 174, 194) or Color3.fromRGB(92, 102, 120)
		end
	end
end

local function sendDiscordWebhook(titleStr, partnerName, tpSent, chocSent, frSent, frBreakdown, beforeTP, afterTP, beforeChoc, afterChoc, forceSend, petSent)
	if not forceSend and not Config.webhookEnabled then
		return false, "Webhook nonaktif"
	end
	local url = trimStr(Config.webhookUrl)
	if url == "" or not (string.find(url, "^https://") or string.find(url, "^http://")) then
		return false, "URL webhook tidak valid"
	end
	local reqFn = getHttpRequestFn()
	if not reqFn then
		return false, "Executor tidak mendukung HTTP request"
	end

	local acct = trimStr(Config.accountLabel)
	if acct == "" then acct = LocalPlayer.Name end
	local nowTP = afterTP ~= nil and afterTP or getAttrNum("TimePoints")
	local nowChoc = afterChoc ~= nil and afterChoc or getAttrNum("Chocolate")
	local nowFruits = countAllBackpackFruits()

	local sentLines = {}
	if tpSent and tpSent > 0 then
		table.insert(sentLines, string.format("TimePoints: %s", formatInt(tpSent)))
	end
	if chocSent and chocSent > 0 then
		table.insert(sentLines, string.format("Chocolate: %s", formatInt(chocSent)))
	end
	if frSent and frSent > 0 then
		local bd = (frBreakdown and frBreakdown ~= "") and (" (" .. frBreakdown .. ")") or ""
		table.insert(sentLines, string.format("Fruits: %d%s", frSent, bd))
	end
	if petSent and petSent > 0 then
		table.insert(sentLines, string.format("Pets: %d", petSent))
	end
	if #sentLines == 0 then
		table.insert(sentLines, "Test notification (no items sent)")
	end

	local deltaLines = {}
	if beforeTP and afterTP and tpSent and tpSent > 0 then
		table.insert(deltaLines, string.format("TP: %s -> %s", formatInt(beforeTP), formatInt(afterTP)))
	end
	if beforeChoc and afterChoc and chocSent and chocSent > 0 then
		table.insert(deltaLines, string.format("Choc: %s -> %s", formatInt(beforeChoc), formatInt(afterChoc)))
	end

	local fields = {
		{ name = "Account", value = acct, inline = true },
		{ name = "Player", value = tostring(partnerName or "-"), inline = true },
		{ name = "Items", value = table.concat(sentLines, "\n"), inline = false },
	}
	if #deltaLines > 0 then
		table.insert(fields, { name = "Saldo Berubah", value = table.concat(deltaLines, "\n"), inline = false })
	end
	table.insert(fields, {
		name = "Now Holding",
		value = string.format("TP: %s | Choc: %s | Fruits: %d", formatInt(nowTP), formatInt(nowChoc), nowFruits),
		inline = false,
	})

	local bodyTbl = {
		embeds = {
			{
				title = tostring(titleStr or "LINZZX Trade"),
				color = WEBHOOK_COLOR_ORANGE,
				fields = fields,
				footer = { text = "LINZZX Trade Buyer • " .. os.date("%Y-%m-%d %H:%M:%S") },
			}
		}
	}

	local okEnc, jsonBody = pcall(function()
		return HttpService:JSONEncode(bodyTbl)
	end)
	if not okEnc then
		return false, "Gagal encode JSON"
	end

	local okReq, res = pcall(function()
		return reqFn({
			Url = url,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = jsonBody,
		})
	end)
	if not okReq then
		return false, "Request gagal: " .. tostring(res)
	end
	local code = type(res) == "table" and (res.StatusCode or res.statusCode or res.status) or 0
	if code == 200 or code == 204 or code == 0 then
		return true, "Webhook terkirim (" .. tostring(code) .. ")"
	end
	return false, "HTTP " .. tostring(code)
end

-- ── Scanner Player & Backpack (Multi-Mutasi + Giant) ─────────────
local function getMinGiantNum()
	local n, ok = parseExactInteger(App.giantMinText)
	if ok and n then return n end
	local f = tonumber((string.gsub(trimStr(App.giantMinText), "%%", "")))
	if f and f > 0 then return f end
	return 0
end

local function getEquippedMatchingCount()
	local ch = LocalPlayer.Character
	if not ch then return 0 end
	local seen = {}
	local c = 0
	local anyMutSelected = hasAnyKey(App.selectedMuts)
	local minG = getMinGiantNum()
	for _, item in ipairs(ch:GetChildren()) do
		if isFruitTool(item) then
			local key = getFruitKey(item)
			if not seen[key] then
				seen[key] = true
				local mutKey = getFruitMutInfo(item)
				if ((not anyMutSelected) or App.selectedMuts[mutKey]) and matchesGiantFilter(item, App.giantOnly, minG) then
					c = c + 1
				end
			end
		end
	end
	return c
end

local function getSelectedFruitPlanTotals()
	local totalReq = 0
	local totalStockSel = 0
	for mKey, on in pairs(App.selectedMuts) do
		if on then
			totalStockSel = totalStockSel + (App.scan.mutMap[mKey] or 0)
			local q, ok = parseExactInteger(App.mutQtyText[mKey] or "")
			if ok and q and q > 0 then
				totalReq = totalReq + q
			end
		end
	end
	return totalReq, totalStockSel
end

local function collectBackpackCandidatesByMut(mutQtyMap, giantOnly, minGiantPct)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	local byMut = {}
	local seen = {}
	if not bp then return {} end

	for _, item in ipairs(bp:GetChildren()) do
		if isFruitTool(item) then
			local key = getFruitKey(item)
			if not seen[key] then
				local mutKey, mutLabel = getFruitMutInfo(item)
				local want = mutQtyMap[mutKey] or 0
				if want > 0 and matchesGiantFilter(item, giantOnly, minGiantPct) then
					seen[key] = true
					byMut[mutKey] = byMut[mutKey] or {}
					table.insert(byMut[mutKey], {
						key = key,
						inst = item,
						mutKey = mutKey,
						mutLabel = mutLabel,
						name = tostring(item.Name or ""),
					})
				end
			end
		end
	end

	local mutKeys = {}
	for mKey, want in pairs(mutQtyMap) do
		if want and want > 0 then
			table.insert(mutKeys, mKey)
		end
	end
	table.sort(mutKeys)

	local finalQueue = {}
	local keyToMutKey = {}
	local keyToMutLabel = {}
	local missingErr = nil

	for _, mKey in ipairs(mutKeys) do
		local want = mutQtyMap[mKey]
		local bucket = byMut[mKey] or {}
		table.sort(bucket, function(a, b)
			if a.name ~= b.name then return a.name < b.name end
			return a.key < b.key
		end)
		if #bucket < want then
			local lbl = App.scan.mutLabelMap[mKey] or formatTitleCase(mKey)
			missingErr = string.format("Stok %s kurang (%d < %d)", lbl, #bucket, want)
			return nil, nil, nil, missingErr
		end
		for i = 1, want do
			local c = bucket[i]
			table.insert(finalQueue, c.key)
			keyToMutKey[c.key] = c.mutKey
			keyToMutLabel[c.key] = c.mutLabel
		end
	end

	return finalQueue, keyToMutKey, keyToMutLabel, nil
end

local function refreshData()
	App.scan.tp = getAttrNum("TimePoints")
	App.scan.choc = getAttrNum("Chocolate")

	local players = {}
	local buyerStillHere = false
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer then
			table.insert(players, plr)
			if App.selectedBuyerId and plr.UserId == App.selectedBuyerId then
				buyerStillHere = true
				App.selectedBuyerName = plr.Name
			end
		end
	end
	table.sort(players, function(a, b)
		return string.lower(a.Name) < string.lower(b.Name)
	end)
	App.scan.players = players
	if not buyerStillHere then
		App.selectedBuyerId = nil
		App.selectedBuyerName = ""
	end

	local bp = LocalPlayer:FindFirstChild("Backpack")
	local seen = {}
	local mutCounts = {}
	local mutGiantCounts = {}
	local mutLabels = {}
	local totalFruits = 0
	local totalGiant = 0
	local minG = getMinGiantNum()

	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isFruitTool(item) then
				local key = getFruitKey(item)
				if not seen[key] then
					seen[key] = true
					totalFruits = totalFruits + 1
					local gPct = getFruitGiantPercent(item)
					if gPct ~= nil then
						totalGiant = totalGiant + 1
					end
					if matchesGiantFilter(item, App.giantOnly, minG) then
						local mKey, mLabel = getFruitMutInfo(item)
						mutCounts[mKey] = (mutCounts[mKey] or 0) + 1
						mutLabels[mKey] = mLabel
						if gPct ~= nil then
							mutGiantCounts[mKey] = (mutGiantCounts[mKey] or 0) + 1
						end
					end
				end
			end
		end
	end

	local mutList = {}
	for mKey, cnt in pairs(mutCounts) do
		table.insert(mutList, {
			key = mKey,
			label = mutLabels[mKey] or formatTitleCase(mKey),
			count = cnt,
			giantCount = mutGiantCounts[mKey] or 0,
		})
	end
	table.sort(mutList, function(a, b)
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.label < b.label
	end)
	App.scan.totalFruits = totalFruits
	App.scan.totalGiantCount = totalGiant
	App.scan.mutList = mutList
	App.scan.mutMap = mutCounts
	App.scan.mutLabelMap = mutLabels

	-- Pertahankan pilihan mutasi yang masih ada stoknya di Backpack
	for mKey in pairs(App.selectedMuts) do
		if not mutCounts[mKey] or mutCounts[mKey] <= 0 then
			App.selectedMuts[mKey] = nil
		end
	end

	App.scan.equippedCount = getEquippedMatchingCount()
end

-- ── Validasi Plan Order ──────────────────────────────────────────
local function evaluateInputs()
	local res = {
		ok = false,
		err = "",
		tp = 0,
		choc = 0,
		fruits = 0,
		mutQtyMap = {},
		batches = 0,
		buyerPlr = nil,
	}

	if App.selectedBuyerId then
		local plr = Players:GetPlayerByUserId(App.selectedBuyerId)
		if plr and plr ~= LocalPlayer and plr.Parent then
			res.buyerPlr = plr
		end
	end

	if App.useTP then
		local n, ok, err = parseExactInteger(App.tpText)
		if not ok then
			res.err = "TimePoints: " .. err
			return res
		end
		res.tp = n
	end

	if App.useChoc then
		local n, ok, err = parseExactInteger(App.chocText)
		if not ok then
			res.err = "Chocolate: " .. err
			return res
		end
		res.choc = n
	end

	-- Multi-mutasi: validasi setiap mutasi yang dicentang
	local sortedSel = {}
	for mKey, on in pairs(App.selectedMuts) do
		if on then table.insert(sortedSel, mKey) end
	end
	table.sort(sortedSel)

	for _, mKey in ipairs(sortedSel) do
		local raw = App.mutQtyText[mKey] or ""
		local n, ok, err = parseExactInteger(raw)
		local lbl = App.scan.mutLabelMap[mKey] or formatTitleCase(mKey)
		if not ok then
			res.err = lbl .. ": " .. err
			return res
		end
		if n > 0 then
			local stock = App.scan.mutMap[mKey] or 0
			if n > stock then
				res.err = string.format("Stok %s kurang (%d < %d)", lbl, stock, n)
				return res
			end
			res.mutQtyMap[mKey] = n
			res.fruits = res.fruits + n
		end
	end

	local fruitBatches = (res.fruits > 0) and math.ceil(res.fruits / MAX_FRUITS_PER_TRADE) or 0
	if fruitBatches > 0 then
		res.batches = fruitBatches
	elseif res.tp > 0 or res.choc > 0 then
		res.batches = 1
	end

	if not res.buyerPlr then
		res.err = "Pilih player di server dulu"
		return res
	end
	if res.tp <= 0 and res.choc <= 0 and res.fruits <= 0 then
		res.err = "Centang item & tulis jumlah > 0"
		return res
	end
	if App.useTP and res.tp > App.scan.tp then
		res.err = string.format("Stok TP kurang (%s < %s)", formatInt(App.scan.tp), formatInt(res.tp))
		return res
	end
	if App.useChoc and res.choc > App.scan.choc then
		res.err = string.format("Stok Choc kurang (%s < %s)", formatInt(App.scan.choc), formatInt(res.choc))
		return res
	end

	res.ok = true
	return res
end

-- ── Helper Player / Popup / Walk (exact dari auto-trade-buyer.lua_2) ──
local function resolvePlayer(ref)
	if typeof(ref) == "Instance" then
		if ref:IsA("Player") then return ref end
		return nil
	end
	if type(ref) == "table" or type(ref) == "boolean" then
		return nil
	end
	local num = tonumber(ref)
	if num then
		return Players:GetPlayerByUserId(num)
	end
	if type(ref) == "string" then
		local clean = trimStr(ref):gsub("^@", "")
		if clean == "" then return nil end
		local exact = Players:FindFirstChild(clean)
		if exact and exact:IsA("Player") then return exact end
		local low = string.lower(clean)
		for _, plr in ipairs(Players:GetPlayers()) do
			if string.lower(plr.Name) == low then return plr end
		end
		for _, plr in ipairs(Players:GetPlayers()) do
			if string.lower(plr.DisplayName) == low then return plr end
		end
	end
	return nil
end

local function isSelfRef(ref)
	if typeof(ref) == "Instance" then
		return ref == LocalPlayer
	end
	if type(ref) == "table" or type(ref) == "boolean" then
		return false
	end
	local num = tonumber(ref)
	if num and num == LocalPlayer.UserId then return true end
	if type(ref) == "string" then
		local low = string.lower(trimStr(ref):gsub("^@", ""))
		if low ~= "" and low == string.lower(LocalPlayer.Name) then return true end
	end
	return false
end

local function isTargetBuyerRef(ref)
	if not App.order then return false end
	if ref == nil or type(ref) == "table" or type(ref) == "boolean" then return false end
	local p = resolvePlayer(ref)
	if p then return p.UserId == App.order.buyerUserId end
	local num = tonumber(ref)
	if num then return num == App.order.buyerUserId end
	if type(ref) == "string" then
		local clean = string.lower(trimStr(ref):gsub("^@", ""))
		if clean ~= "" and clean == string.lower(App.order.buyerName) then return true end
	end
	return false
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

local function extractInviterRef(action, data, extra1, extra2)
	local candidates = { data, extra1, extra2 }
	for _, cand in ipairs(candidates) do
		if cand ~= nil then
			if type(cand) == "table" then
				for _, key in ipairs(INVITER_KEYS) do
					local val = cand[key]
					if val ~= nil and type(val) ~= "boolean" and type(val) ~= "table" and not isSelfRef(val) then
						local plr = resolvePlayer(val)
						if plr then return val, plr end
						if isTargetBuyerRef(val) then return val, nil end
					end
				end
				for _, val in pairs(cand) do
					if val ~= nil and type(val) ~= "boolean" and type(val) ~= "table" and not isSelfRef(val) then
						local plr = resolvePlayer(val)
						if plr and plr ~= LocalPlayer then return val, plr end
					end
				end
			elseif typeof(cand) == "Instance" and cand:IsA("Player") then
				if cand ~= LocalPlayer then return cand, cand end
			elseif type(cand) == "number" then
				local plr = Players:GetPlayerByUserId(cand)
				if plr and plr ~= LocalPlayer then return cand, plr end
			elseif type(cand) == "string" and not isSelfRef(cand) then
				local plr = resolvePlayer(cand)
				if plr and plr ~= LocalPlayer then return cand, plr end
			end
		end
	end
	if typeof(action) == "Instance" and action:IsA("Player") and action ~= LocalPlayer then
		return action, action
	end
	return nil, nil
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

local function clickButtonAllSignals(btn)
	if type(getconnections) ~= "function" then return end
	local signals = { "Activated", "MouseButton1Click", "MouseButton1Up", "MouseButton1Down", "TouchTap" }
	for _, sigName in ipairs(signals) do
		local ok, sig = pcall(function() return btn[sigName] end)
		if ok and sig then
			for _, conn in ipairs(getconnections(sig)) do
				pcall(function() conn:Fire() end)
			end
		end
	end
end

local function isTrulyVisible(guiObj)
	local cur = guiObj
	while cur and cur:IsA("GuiObject") do
		if not cur.Visible then return false end
		cur = cur.Parent
	end
	return true
end

local function getButtonText(btn)
	local txt = btn:IsA("TextButton") and btn.Text or ""
	if txt == "" then
		local sub = btn:FindFirstChildWhichIsA("TextLabel")
		if sub then txt = sub.Text end
	end
	return tostring(txt or "")
end

local function findPopupContainer(label)
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	local cur = label.Parent
	for _ = 1, 5 do
		if not cur or cur == pGui then break end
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

local function popupMatchesBuyer(lowText)
	local ord = App.order
	if not ord then return false end
	local prefix = string.match(lowText, "^(.-)%s*wants to trade") or ""
	local cleanPrefix = trimStr(prefix):gsub("^@", ""):gsub("[%p%s]+$", "")
	local targetPlr = Players:GetPlayerByUserId(ord.buyerUserId)
	local buyerLow = string.lower(ord.buyerName)
	local dispLow = targetPlr and string.lower(trimStr(targetPlr.DisplayName)) or ""

	if cleanPrefix ~= "" then
		if cleanPrefix == buyerLow then return true end
		if dispLow ~= "" and cleanPrefix == dispLow then
			local clash = false
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr ~= targetPlr and string.lower(trimStr(plr.DisplayName)) == dispLow then
					clash = true
					break
				end
			end
			if not clash then return true end
		end
		return false
	end
	return string.find(lowText, buyerLow, 1, true) ~= nil
end

local function scanAndHandlePopup()
	if not App.running or not App.order or App.inTrade or App.verifying or not isAlive() then
		return
	end
	if (os.clock() - App.lastPopupAt) < POPUP_CLICK_COOLDOWN then
		return
	end
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not pGui then return end
	for _, obj in ipairs(pGui:GetDescendants()) do
		if obj:IsA("TextLabel") and isTrulyVisible(obj) then
			local low = string.lower(tostring(obj.Text or ""))
			if string.find(low, "wants to trade", 1, true) then
				local container = findPopupContainer(obj)
				if container then
					local allowed = popupMatchesBuyer(low)
					for _, btn in ipairs(container:GetDescendants()) do
						if (btn:IsA("TextButton") or btn:IsA("ImageButton")) and isTrulyVisible(btn) then
							local labelText = getButtonText(btn)
							local combined = string.lower(btn.Name .. " " .. labelText)
							if allowed then
								if string.find(combined, "accept", 1, true) and not string.find(combined, "decline", 1, true) then
									App.lastPopupAt = os.clock()
									clickButtonAllSignals(btn)
									return
								end
							else
								if string.find(combined, "decline", 1, true) or trimLower(labelText) == "decline" then
									App.lastPopupAt = os.clock()
									clickButtonAllSignals(btn)
									return
								end
							end
						end
					end
				end
			end
		end
	end
end

-- ── Movement ke Player ───────────────────────────────────────────
local function getRoot(char)
	if not char then return nil end
	return char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Torso") or char:FindFirstChild("UpperTorso")
end

local function flatDist(a, b)
	local dx = a.X - b.X
	local dz = a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function isMounted(char, hum)
	return (hum and (hum.SeatPart ~= nil or hum.Sit)) or false
end

local function forceJump(hum, nudge)
	if not hum then return end
	pcall(function()
		hum.Jump = true
		hum:ChangeState(Enum.HumanoidStateType.Jumping)
	end)
	if nudge then
		local myRoot = getRoot(LocalPlayer.Character)
		if myRoot then
			pcall(function()
				local phys = myRoot.AssemblyRootPart or myRoot
				local vel = phys.AssemblyLinearVelocity
				phys.AssemblyLinearVelocity = Vector3.new(vel.X, math.max(vel.Y, MOUNT_NUDGE_Y), vel.Z)
			end)
		end
	end
end

local function walkToPlayer(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent or not isAlive() or not App.running then
		return false
	end

	local initialChar = LocalPlayer.Character
	local initialHum = initialChar and initialChar:FindFirstChildOfClass("Humanoid")
	local stopDist = isMounted(initialChar, initialHum) and 7.5 or 6.0
	local arrivalTol = isMounted(initialChar, initialHum) and 10.5 or 9.5
	local deadline = os.clock() + 14

	local function canWalk()
		return isAlive() and App.running and not App.inTrade and targetPlayer.Parent ~= nil and os.clock() <= deadline
	end

	local function moveSeg(destPos, segTimeout)
		local myChar = LocalPlayer.Character
		local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
		local myRoot = getRoot(myChar)
		if not myHum or not myRoot then return "abort" end
		myHum:MoveTo(destPos)

		local t0 = os.clock()
		local lastCheck = t0
		local lastPos = myRoot.Position
		local stuck = 0

		while (os.clock() - t0) < segTimeout do
			if not canWalk() then
				pcall(function() myHum:MoveTo(myRoot.Position) end)
				return "abort"
			end
			myChar = LocalPlayer.Character
			myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
			myRoot = getRoot(myChar)
			local tRoot = targetPlayer.Character and getRoot(targetPlayer.Character)
			if not myHum or not myRoot or not tRoot then return "abort" end

			if (myRoot.Position - tRoot.Position).Magnitude <= stopDist then
				return "arrived"
			end
			if flatDist(myRoot.Position, destPos) <= 2.6 then
				return "reached"
			end

			local now = os.clock()
			if (now - lastCheck) >= 0.45 then
				local moved = flatDist(myRoot.Position, lastPos)
				lastPos = myRoot.Position
				lastCheck = now
				if moved < 1.1 then
					stuck = stuck + 1
					forceJump(myHum, stuck >= 2)
					myHum:MoveTo(destPos)
					if stuck >= 3 then
						local side = (stuck % 2 == 0) and 6 or -6
						local dodge = myRoot.Position - (myRoot.CFrame.LookVector * 3.5) + (myRoot.CFrame.RightVector * side)
						myHum:MoveTo(dodge)
						task.wait(0.25)
						if canWalk() then
							forceJump(myHum, true)
							myHum:MoveTo(destPos)
						end
						if stuck >= 5 then
							return "repath"
						end
					end
				else
					stuck = 0
				end
			end
			task.wait(0.08)
		end
		return "timeout"
	end

	for _ = 1, 2 do
		if not canWalk() then break end
		local myChar = LocalPlayer.Character
		local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
		local myRoot = getRoot(myChar)
		local tRoot = targetPlayer.Character and getRoot(targetPlayer.Character)
		if not myHum or not myRoot or not tRoot then return false end
		if (myRoot.Position - tRoot.Position).Magnitude <= stopDist then
			return true
		end

		local mounted = isMounted(myChar, myHum)
		local path = PathfindingService:CreatePath({
			AgentRadius = mounted and 3.5 or 3.0,
			AgentHeight = mounted and 7.0 or 6.0,
			AgentCanJump = true,
			AgentCanClimb = true,
			WaypointSpacing = 4,
		})
		local ok = pcall(function()
			path:ComputeAsync(myRoot.Position, tRoot.Position)
		end)
		local needRepath = false
		if ok and path.Status == Enum.PathStatus.Success then
			local wps = path:GetWaypoints()
			for i = 2, #wps do
				if not canWalk() then break end
				myRoot = getRoot(LocalPlayer.Character)
				myHum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
				if not myHum or not myRoot then return false end
				local wp = wps[i]
				if wp.Action == Enum.PathWaypointAction.Jump or (wp.Position.Y - myRoot.Position.Y > 1.2) then
					forceJump(myHum, true)
				end
				local res = moveSeg(wp.Position, 2.3)
				if res == "arrived" then
					return true
				elseif res == "abort" then
					break
				elseif res == "repath" then
					needRepath = true
					break
				end
			end
		else
			local res = moveSeg(tRoot.Position, 4.0)
			if res == "arrived" then
				return true
			elseif res == "repath" then
				needRepath = true
			end
		end
		if not needRepath then break end
		task.wait(0.15)
	end

	local myRoot = getRoot(LocalPlayer.Character)
	local tRoot = targetPlayer.Character and getRoot(targetPlayer.Character)
	return (myRoot and tRoot and (myRoot.Position - tRoot.Position).Magnitude <= arrivalTol) or false
end

local function sendTradeRequest(targetPlayer)
	if not targetPlayer or not targetPlayer.Parent or not App.running or not isAlive() then
		return
	end
	local triggeredPrompt = false
	if typeof(fireproximityprompt) == "function" and targetPlayer.Character then
		for _, desc in ipairs(targetPlayer.Character:GetDescendants()) do
			if desc:IsA("ProximityPrompt") then
				pcall(function() fireproximityprompt(desc) end)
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

-- ── UI Theme Palettes (Glassmorphism White / Dark) ───────────────
local Palettes = {
	white = {
		bgTop = Color3.fromRGB(246, 249, 255),
		bgMid = Color3.fromRGB(234, 240, 250),
		bgBot = Color3.fromRGB(220, 231, 248),
		panelBg = Color3.fromRGB(255, 255, 255),
		panelTrans = 0.24,
		cardBg = Color3.fromRGB(255, 255, 255),
		cardTrans = 0.30,
		cardStroke = Color3.fromRGB(200, 214, 235),
		mainStroke = Color3.fromRGB(255, 255, 255),
		mainStrokeTrans = 0.12,
		headerTop = Color3.fromRGB(252, 253, 255),
		headerBot = Color3.fromRGB(232, 240, 252),
		divider = Color3.fromRGB(190, 206, 230),
		textMain = Color3.fromRGB(28, 36, 52),
		textMuted = Color3.fromRGB(98, 112, 134),
		textHint = Color3.fromRGB(132, 145, 166),
		inputBg = Color3.fromRGB(244, 247, 253),
		inputStroke = Color3.fromRGB(192, 206, 228),
		scrollBar = Color3.fromRGB(108, 174, 232),
		tabActiveBg = Color3.fromRGB(82, 168, 240),
		tabIdleBg = Color3.fromRGB(238, 244, 252),
		tabIdleText = Color3.fromRGB(62, 76, 98),
		neutralBtnTop = Color3.fromRGB(252, 253, 255),
		neutralBtnBot = Color3.fromRGB(231, 238, 248),
		neutralStroke = Color3.fromRGB(190, 206, 228),
		neutralText = Color3.fromRGB(36, 46, 66),
		softBtnTop = Color3.fromRGB(220, 241, 255),
		softBtnMid = Color3.fromRGB(182, 222, 252),
		softBtnBot = Color3.fromRGB(148, 202, 246),
		softStroke = Color3.fromRGB(122, 180, 230),
		softText = Color3.fromRGB(18, 62, 102),
		statusIdle = Color3.fromRGB(62, 76, 98),
		statusActive = Color3.fromRGB(22, 104, 176),
		statusWarn = Color3.fromRGB(186, 112, 18),
		statusError = Color3.fromRGB(192, 54, 48),
		statusDone = Color3.fromRGB(36, 134, 78),
	},
	dark = {
		bgTop = Color3.fromRGB(22, 27, 38),
		bgMid = Color3.fromRGB(17, 21, 30),
		bgBot = Color3.fromRGB(12, 16, 24),
		panelBg = Color3.fromRGB(20, 26, 38),
		panelTrans = 0.14,
		cardBg = Color3.fromRGB(30, 38, 54),
		cardTrans = 0.28,
		cardStroke = Color3.fromRGB(72, 88, 116),
		mainStroke = Color3.fromRGB(140, 168, 210),
		mainStrokeTrans = 0.58,
		headerTop = Color3.fromRGB(34, 42, 58),
		headerBot = Color3.fromRGB(22, 28, 40),
		divider = Color3.fromRGB(64, 78, 104),
		textMain = Color3.fromRGB(238, 244, 252),
		textMuted = Color3.fromRGB(154, 168, 192),
		textHint = Color3.fromRGB(116, 130, 154),
		inputBg = Color3.fromRGB(18, 23, 33),
		inputStroke = Color3.fromRGB(76, 94, 124),
		scrollBar = Color3.fromRGB(92, 172, 240),
		tabActiveBg = Color3.fromRGB(68, 158, 234),
		tabIdleBg = Color3.fromRGB(34, 43, 60),
		tabIdleText = Color3.fromRGB(178, 192, 214),
		neutralBtnTop = Color3.fromRGB(44, 54, 74),
		neutralBtnBot = Color3.fromRGB(30, 38, 54),
		neutralStroke = Color3.fromRGB(78, 96, 126),
		neutralText = Color3.fromRGB(226, 234, 246),
		softBtnTop = Color3.fromRGB(44, 86, 126),
		softBtnMid = Color3.fromRGB(34, 72, 110),
		softBtnBot = Color3.fromRGB(24, 56, 92),
		softStroke = Color3.fromRGB(98, 162, 224),
		softText = Color3.fromRGB(220, 240, 255),
		statusIdle = Color3.fromRGB(186, 198, 218),
		statusActive = Color3.fromRGB(116, 198, 255),
		statusWarn = Color3.fromRGB(242, 182, 76),
		statusError = Color3.fromRGB(246, 116, 108),
		statusDone = Color3.fromRGB(110, 214, 148),
	},
}

local function pal()
	return Palettes[Config.theme] or Palettes.white
end

local function getGuiParent()
	if type(gethui) == "function" then
		local ok, h = pcall(gethui)
		if ok and h then return h end
	end
	local okCore = pcall(function()
		local _ = CoreGui.Name
	end)
	if okCore then return CoreGui end
	return LocalPlayer:WaitForChild("PlayerGui")
end

local function makeCorner(inst, r)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
	return c
end

local function styleGlassButton(btn, styleName, textStr, textSize)
	for _, ch in ipairs(btn:GetChildren()) do
		if ch.Name == "_GlassGrad" or ch.Name == "_GlassStroke" or ch.Name == "_GlassSheen" or ch.Name == "_GlassRim" or ch.Name == "_GlassText" then
			ch:Destroy()
		end
	end

	local P = pal()
	btn.AutoButtonColor = true
	btn.BorderSizePixel = 0
	btn.ClipsDescendants = true
	btn.Text = ""

	local grad = Instance.new("UIGradient")
	grad.Name = "_GlassGrad"
	grad.Rotation = 90

	local stroke = Instance.new("UIStroke")
	stroke.Name = "_GlassStroke"
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border

	local lbl = Instance.new("TextLabel")
	lbl.Name = "_GlassText"
	lbl.BackgroundTransparency = 1
	lbl.Size = UDim2.new(1, -6, 1, 0)
	lbl.Position = UDim2.fromOffset(3, 0)
	lbl.Font = Enum.Font.GothamBold
	lbl.Text = textStr or ""
	lbl.TextSize = textSize or 11
	lbl.TextTruncate = Enum.TextTruncate.AtEnd
	lbl.Active = false
	lbl.ZIndex = btn.ZIndex + 3

	if styleName == "stop" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.08
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(246, 134, 128)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(218, 86, 80)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(184, 58, 54)),
		})
		stroke.Color = Color3.fromRGB(255, 212, 208)
		stroke.Thickness = 1.15
		stroke.Transparency = 0.25
		lbl.TextColor3 = Color3.fromRGB(255, 252, 252)
	elseif styleName == "orange" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.08
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(255, 168, 76)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 127, 0)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(216, 98, 0)),
		})
		stroke.Color = Color3.fromRGB(255, 224, 186)
		stroke.Thickness = 1.1
		stroke.Transparency = 0.28
		lbl.TextColor3 = Color3.fromRGB(255, 253, 250)
	elseif styleName == "blueSoft" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.14
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, P.softBtnTop),
			ColorSequenceKeypoint.new(0.5, P.softBtnMid),
			ColorSequenceKeypoint.new(1.0, P.softBtnBot),
		})
		stroke.Color = P.softStroke
		stroke.Thickness = 1.0
		stroke.Transparency = 0.22
		lbl.TextColor3 = P.softText
	elseif styleName == "neutral" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.12
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, P.neutralBtnTop),
			ColorSequenceKeypoint.new(1.0, P.neutralBtnBot),
		})
		stroke.Color = P.neutralStroke
		stroke.Thickness = 1.0
		stroke.Transparency = 0.24
		lbl.TextColor3 = P.neutralText
	else -- "blue"
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.08
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(150, 220, 255)),
			ColorSequenceKeypoint.new(0.45, Color3.fromRGB(84, 178, 246)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(48, 144, 220)),
		})
		stroke.Color = Color3.fromRGB(214, 242, 255)
		stroke.Thickness = 1.2
		stroke.Transparency = 0.2
		lbl.TextColor3 = Color3.fromRGB(252, 254, 255)
	end

	grad.Parent = btn
	stroke.Parent = btn

	if styleName ~= "neutral" then
		local sheen = Instance.new("Frame")
		sheen.Name = "_GlassSheen"
		sheen.Active = false
		sheen.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		sheen.BorderSizePixel = 0
		sheen.Position = UDim2.fromOffset(2, 1)
		sheen.Size = UDim2.new(1, -4, 0.46, 0)
		sheen.ZIndex = btn.ZIndex + 1
		makeCorner(sheen, 5)
		local sg = Instance.new("UIGradient")
		sg.Rotation = 90
		sg.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0.0, 0.46),
			NumberSequenceKeypoint.new(0.6, 0.80),
			NumberSequenceKeypoint.new(1.0, 1.0),
		})
		sg.Parent = sheen
		sheen.Parent = btn

		local rim = Instance.new("Frame")
		rim.Name = "_GlassRim"
		rim.Active = false
		rim.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		rim.BackgroundTransparency = 0.36
		rim.BorderSizePixel = 0
		rim.Position = UDim2.fromOffset(6, 1)
		rim.Size = UDim2.new(1, -12, 0, 1)
		rim.ZIndex = btn.ZIndex + 2
		rim.Parent = btn
	end

	lbl.Parent = btn
	return lbl
end

local function setStatus(text, kind)
	local P = pal()
	App.statusText = tostring(text or "")
	App.statusKind = kind or "idle"
	if UI.statusLbl then
		UI.statusLbl.Text = App.statusText
		if App.statusKind == "error" then
			UI.statusLbl.TextColor3 = P.statusError
		elseif App.statusKind == "warn" then
			UI.statusLbl.TextColor3 = P.statusWarn
		elseif App.statusKind == "done" then
			UI.statusLbl.TextColor3 = P.statusDone
		elseif App.statusKind == "active" then
			UI.statusLbl.TextColor3 = P.statusActive
		else
			UI.statusLbl.TextColor3 = P.statusIdle
		end
	end
	if UI.stateDot then
		if App.statusKind == "error" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(218, 76, 68)
		elseif App.statusKind == "active" or App.inTrade then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(72, 172, 242)
		elseif App.statusKind == "warn" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(230, 158, 38)
		elseif App.statusKind == "done" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(68, 186, 114)
		else
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(116, 168, 124)
		end
	end
end

local function updatePreviewAndControls()
	if not UI.previewLbl then return end
	local P = pal()

	local locked = App.running
	for _, box in ipairs({ UI.tpBox, UI.chocBox, UI.giantMinBox }) do
		if box then
			box.TextEditable = not locked
			box.BackgroundTransparency = locked and 0.48 or 0.08
		end
	end
	for _, row in pairs(UI.mutRowControls) do
		if row.box then
			row.box.TextEditable = not locked
			row.box.BackgroundTransparency = locked and 0.48 or 0.08
		end
	end

	if UI.tpStockLbl then
		UI.tpStockLbl.Text = "Stok: " .. formatInt(App.scan.tp)
	end
	if UI.chocStockLbl then
		UI.chocStockLbl.Text = "Stok: " .. formatInt(App.scan.choc)
	end

	local totalReqFr, totalSelStock = getSelectedFruitPlanTotals()
	if UI.fruitSummaryLbl then
		local eqTxt = App.scan.equippedCount > 0 and (" | " .. tostring(App.scan.equippedCount) .. " equip") or ""
		UI.fruitSummaryLbl.Text = string.format("Dipilih: %d Fr | Stok terpilih: %d (Total BP: %d)%s", totalReqFr, totalSelStock, App.scan.totalFruits, eqTxt)
	end

	if UI.tpCheck then
		styleGlassButton(UI.tpCheck, App.useTP and "blue" or "neutral", App.useTP and "✓" or "", 11)
	end
	if UI.chocCheck then
		styleGlassButton(UI.chocCheck, App.useChoc and "blue" or "neutral", App.useChoc and "✓" or "", 11)
	end
	if UI.giantToggleBtn then
		local gTxt = App.giantOnly and ("GIANT: ON (" .. tostring(App.scan.totalGiantCount) .. ")") or ("GIANT: OFF (" .. tostring(App.scan.totalGiantCount) .. ")")
		styleGlassButton(UI.giantToggleBtn, App.giantOnly and "blue" or "neutral", gTxt, 9)
	end

	if UI.startBtn then
		if App.running then
			styleGlassButton(UI.startBtn, "stop", "STOP TRADE", 11)
		else
			styleGlassButton(UI.startBtn, "blue", "START TRADE", 11)
		end
	end

	if App.running and App.order then
		local o = App.order
		local parts = {}
		if o.targetTP > 0 then
			table.insert(parts, string.format("%s/%s TP", formatInt(o.deliveredTP), formatInt(o.targetTP)))
		end
		if o.targetChoc > 0 then
			table.insert(parts, string.format("%s/%s Ch", formatInt(o.deliveredChoc), formatInt(o.targetChoc)))
		end
		if o.targetFruits > 0 then
			table.insert(parts, string.format("%d/%d Fr", o.deliveredFruits, o.targetFruits))
		end
		if (o.targetPets or 0) > 0 then
			table.insert(parts, string.format("%d/%d Pet", o.deliveredPets or 0, o.targetPets))
		end
		UI.previewLbl.Text = "Progress: " .. table.concat(parts, " | ")
		UI.previewLbl.TextColor3 = P.statusActive
	else
		local eval = evaluateInputs()
		local parts = {}
		if eval.tp > 0 then table.insert(parts, formatInt(eval.tp) .. " TP") end
		if eval.choc > 0 then table.insert(parts, formatInt(eval.choc) .. " Ch") end
		if eval.fruits > 0 then table.insert(parts, tostring(eval.fruits) .. " Fr") end
		if #parts > 0 then
			local bTxt = eval.batches > 1 and (" (" .. tostring(eval.batches) .. " batch)") or ""
			UI.previewLbl.Text = "Plan: " .. table.concat(parts, " | ") .. bTxt
			UI.previewLbl.TextColor3 = eval.ok and P.textMain or P.statusError
		else
			UI.previewLbl.Text = "Plan: belum diisi"
			UI.previewLbl.TextColor3 = P.textMuted
		end
	end
end

local function rebuildPlayerListUI()
	local scroll = UI.playerScroll
	if not scroll then return end
	local P = pal()
	for _, ch in ipairs(scroll:GetChildren()) do
		if ch:IsA("TextButton") or ch:IsA("TextLabel") then
			ch:Destroy()
		end
	end

	if UI.playerCountLbl then
		UI.playerCountLbl.Text = tostring(#App.scan.players) .. " player"
	end

	if #App.scan.players == 0 then
		local empty = Instance.new("TextLabel")
		empty.Size = UDim2.new(1, -6, 0, 26)
		empty.BackgroundTransparency = 1
		empty.Font = Enum.Font.GothamMedium
		empty.Text = "Tidak ada player lain di server"
		empty.TextSize = 10
		empty.TextColor3 = P.textMuted
		empty.Parent = scroll
		scroll.CanvasSize = UDim2.fromOffset(0, 28)
		return
	end

	local y = 0
	for _, plr in ipairs(App.scan.players) do
		local selected = (App.selectedBuyerId == plr.UserId)
		local display = plr.Name
		if plr.DisplayName and plr.DisplayName ~= "" and plr.DisplayName ~= plr.Name then
			display = plr.Name .. " (" .. plr.DisplayName .. ")"
		end
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, -6, 0, 22)
		b.Position = UDim2.fromOffset(2, y)
		b.ZIndex = 4
		makeCorner(b, 6)
		local lbl = styleGlassButton(b, selected and "blue" or "neutral", display, 10)
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Position = UDim2.fromOffset(9, 0)
		lbl.Size = UDim2.new(1, -14, 1, 0)
		b.Parent = scroll

		b.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ganti player", "warn")
				return
			end
			App.selectedBuyerId = plr.UserId
			App.selectedBuyerName = plr.Name
			rebuildPlayerListUI()
			updatePreviewAndControls()
			setStatus("Player dipilih: " .. plr.Name, "idle")
		end)
		y = y + 25
	end
	scroll.CanvasSize = UDim2.fromOffset(0, math.max(0, y))
end

local function rebuildMutationListUI()
	local scroll = UI.mutScroll
	if not scroll then return end
	local P = pal()
	UI.mutRowControls = {}
	for _, ch in ipairs(scroll:GetChildren()) do
		if ch:IsA("Frame") or ch:IsA("TextButton") or ch:IsA("TextLabel") then
			ch:Destroy()
		end
	end

	if #App.scan.mutList == 0 then
		local empty = Instance.new("TextLabel")
		empty.Size = UDim2.new(1, -6, 0, 32)
		empty.BackgroundTransparency = 1
		empty.Font = Enum.Font.GothamMedium
		empty.Text = App.giantOnly and "Tidak ada Fruit Giant yang cocok" or "Tidak ada Fruit di Backpack"
		empty.TextSize = 10
		empty.TextColor3 = P.textMuted
		empty.Parent = scroll
		scroll.CanvasSize = UDim2.fromOffset(0, 34)
		return
	end

	local y = 1
	for _, entry in ipairs(App.scan.mutList) do
		local mKey = entry.key
		local selected = (App.selectedMuts[mKey] == true)

		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -6, 0, 26)
		row.Position = UDim2.fromOffset(2, y)
		row.BackgroundColor3 = P.cardBg
		row.BackgroundTransparency = P.cardTrans
		row.BorderSizePixel = 0
		row.ZIndex = 3
		row.Parent = scroll
		makeCorner(row, 6)
		local rs = Instance.new("UIStroke", row)
		rs.Color = P.cardStroke
		rs.Thickness = 0.8

		local chk = Instance.new("TextButton")
		chk.Size = UDim2.fromOffset(20, 20)
		chk.Position = UDim2.new(0, 4, 0.5, -10)
		chk.ZIndex = 4
		makeCorner(chk, 5)
		styleGlassButton(chk, selected and "blue" or "neutral", selected and "✓" or "", 10)
		chk.Parent = row

		local infoTxt = entry.label .. " (" .. tostring(entry.count) .. ")"
		if entry.giantCount and entry.giantCount > 0 and not App.giantOnly then
			infoTxt = infoTxt .. " [" .. tostring(entry.giantCount) .. "G]"
		end
		local nameLbl = Instance.new("TextLabel")
		nameLbl.Size = UDim2.new(1, -138, 1, 0)
		nameLbl.Position = UDim2.fromOffset(29, 0)
		nameLbl.BackgroundTransparency = 1
		nameLbl.Font = Enum.Font.GothamMedium
		nameLbl.Text = infoTxt
		nameLbl.TextColor3 = P.textMain
		nameLbl.TextSize = 10
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
		nameLbl.ZIndex = 4
		nameLbl.Parent = row

		local qtyBox = Instance.new("TextBox")
		qtyBox.Size = UDim2.fromOffset(62, 20)
		qtyBox.Position = UDim2.new(1, -104, 0.5, -10)
		qtyBox.BackgroundColor3 = P.inputBg
		qtyBox.BackgroundTransparency = App.running and 0.48 or 0.08
		qtyBox.BorderSizePixel = 0
		qtyBox.Font = Enum.Font.GothamBold
		qtyBox.PlaceholderText = "Qty"
		qtyBox.PlaceholderColor3 = P.textHint
		qtyBox.Text = App.mutQtyText[mKey] or ""
		qtyBox.TextColor3 = P.textMain
		qtyBox.TextSize = 10
		qtyBox.TextEditable = not App.running
		qtyBox.ClearTextOnFocus = false
		qtyBox.ZIndex = 4
		qtyBox.Parent = row
		makeCorner(qtyBox, 5)
		local qbs = Instance.new("UIStroke", qtyBox)
		qbs.Color = P.inputStroke
		qbs.Thickness = 0.8

		local maxBtn = Instance.new("TextButton")
		maxBtn.Size = UDim2.fromOffset(36, 20)
		maxBtn.Position = UDim2.new(1, -39, 0.5, -10)
		maxBtn.ZIndex = 4
		makeCorner(maxBtn, 5)
		styleGlassButton(maxBtn, "blueSoft", "MAX", 9)
		maxBtn.Parent = row

		UI.mutRowControls[mKey] = { chk = chk, box = qtyBox }

		chk.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ubah mutasi", "warn")
				return
			end
			if App.selectedMuts[mKey] then
				App.selectedMuts[mKey] = nil
			else
				App.selectedMuts[mKey] = true
				local curQ, curOk = parseExactInteger(App.mutQtyText[mKey] or "")
				if (not curOk) or (curQ <= 0) then
					App.mutQtyText[mKey] = tostring(entry.count)
					qtyBox.Text = tostring(entry.count)
				end
			end
			styleGlassButton(chk, App.selectedMuts[mKey] and "blue" or "neutral", App.selectedMuts[mKey] and "✓" or "", 10)
			App.scan.equippedCount = getEquippedMatchingCount()
			updatePreviewAndControls()
		end)

		maxBtn.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ubah jumlah", "warn")
				return
			end
			App.selectedMuts[mKey] = entry.count > 0
			App.mutQtyText[mKey] = tostring(entry.count)
			qtyBox.Text = tostring(entry.count)
			styleGlassButton(chk, App.selectedMuts[mKey] and "blue" or "neutral", App.selectedMuts[mKey] and "✓" or "", 10)
			App.scan.equippedCount = getEquippedMatchingCount()
			updatePreviewAndControls()
		end)

		qtyBox:GetPropertyChangedSignal("Text"):Connect(function()
			if App.running then return end
			App.mutQtyText[mKey] = qtyBox.Text
			local n, ok = parseExactInteger(qtyBox.Text)
			if ok and n and n > 0 then
				App.selectedMuts[mKey] = true
			elseif trimStr(qtyBox.Text) == "" then
				App.selectedMuts[mKey] = nil
			end
			styleGlassButton(chk, App.selectedMuts[mKey] and "blue" or "neutral", App.selectedMuts[mKey] and "✓" or "", 10)
			App.scan.equippedCount = getEquippedMatchingCount()
			updatePreviewAndControls()
		end)

		y = y + 29
	end
	scroll.CanvasSize = UDim2.fromOffset(0, math.max(0, y + 2))
end

local function rebuildHistoryUI()
	local scroll = UI.historyScroll
	if not scroll then return end
	local P = pal()
	for _, ch in ipairs(scroll:GetChildren()) do
		if ch:IsA("Frame") or ch:IsA("TextLabel") then
			ch:Destroy()
		end
	end

	local sumTP, sumChoc, sumFr, sumPet = 0, 0, 0, 0
	for _, r in ipairs(History) do
		sumTP = sumTP + (tonumber(r.tp) or 0)
		sumChoc = sumChoc + (tonumber(r.choc) or 0)
		sumFr = sumFr + (tonumber(r.fruits) or 0)
		sumPet = sumPet + (tonumber(r.pets) or 0)
	end
	if UI.historySummaryLbl then
		UI.historySummaryLbl.Text = string.format("%d log | %s TP | %s Ch | %d Fr | %d Pet", #History, formatInt(sumTP), formatInt(sumChoc), sumFr, sumPet)
	end

	if #History == 0 then
		local empty = Instance.new("TextLabel")
		empty.Size = UDim2.new(1, -6, 0, 40)
		empty.BackgroundTransparency = 1
		empty.Font = Enum.Font.GothamMedium
		empty.Text = "Belum ada riwayat trade tersimpan."
		empty.TextSize = 10
		empty.TextColor3 = P.textMuted
		empty.Parent = scroll
		scroll.CanvasSize = UDim2.fromOffset(0, 42)
		return
	end

	local y = 2
	for _, rec in ipairs(History) do
		local hasBd = type(rec.fruitBreakdown) == "string" and rec.fruitBreakdown ~= ""
		local cardH = hasBd and 52 or 38

		local card = Instance.new("Frame")
		card.Size = UDim2.new(1, -6, 0, cardH)
		card.Position = UDim2.fromOffset(2, y)
		card.BackgroundColor3 = P.cardBg
		card.BackgroundTransparency = P.cardTrans
		card.BorderSizePixel = 0
		card.ZIndex = 3
		card.Parent = scroll
		makeCorner(card, 7)
		local cs = Instance.new("UIStroke", card)
		cs.Color = P.cardStroke
		cs.Thickness = 0.8

		local topLbl = Instance.new("TextLabel")
		topLbl.Size = UDim2.new(1, -68, 0, 15)
		topLbl.Position = UDim2.fromOffset(8, 3)
		topLbl.BackgroundTransparency = 1
		topLbl.Font = Enum.Font.GothamBold
		topLbl.Text = tostring(rec.buyer or "-") .. "  (" .. tostring(rec.time or "") .. ")"
		topLbl.TextColor3 = P.textMain
		topLbl.TextSize = 9
		topLbl.TextXAlignment = Enum.TextXAlignment.Left
		topLbl.TextTruncate = Enum.TextTruncate.AtEnd
		topLbl.ZIndex = 4
		topLbl.Parent = card

		local badgeLbl = Instance.new("TextLabel")
		badgeLbl.Size = UDim2.fromOffset(56, 15)
		badgeLbl.Position = UDim2.new(1, -62, 0, 3)
		badgeLbl.BackgroundTransparency = 1
		badgeLbl.Font = Enum.Font.GothamBold
		badgeLbl.Text = tostring(rec.status or "OK")
		badgeLbl.TextColor3 = (rec.status == "ERROR") and P.statusError or P.statusDone
		badgeLbl.TextSize = 9
		badgeLbl.TextXAlignment = Enum.TextXAlignment.Right
		badgeLbl.ZIndex = 4
		badgeLbl.Parent = card

		local parts = {}
		if (tonumber(rec.tp) or 0) > 0 then table.insert(parts, formatInt(rec.tp) .. " TP") end
		if (tonumber(rec.choc) or 0) > 0 then table.insert(parts, formatInt(rec.choc) .. " Ch") end
		if (tonumber(rec.fruits) or 0) > 0 then table.insert(parts, tostring(rec.fruits) .. " Fr") end
		if (tonumber(rec.pets) or 0) > 0 then table.insert(parts, tostring(rec.pets) .. " Pet") end
		local itemLbl = Instance.new("TextLabel")
		itemLbl.Size = UDim2.new(1, -16, 0, 14)
		itemLbl.Position = UDim2.fromOffset(8, 19)
		itemLbl.BackgroundTransparency = 1
		itemLbl.Font = Enum.Font.GothamMedium
		itemLbl.Text = (#parts > 0) and table.concat(parts, " | ") or "-"
		itemLbl.TextColor3 = P.textMuted
		itemLbl.TextSize = 9
		itemLbl.TextXAlignment = Enum.TextXAlignment.Left
		itemLbl.TextTruncate = Enum.TextTruncate.AtEnd
		itemLbl.ZIndex = 4
		itemLbl.Parent = card

		if hasBd then
			local bdLbl = Instance.new("TextLabel")
			bdLbl.Size = UDim2.new(1, -16, 0, 13)
			bdLbl.Position = UDim2.fromOffset(8, 34)
			bdLbl.BackgroundTransparency = 1
			bdLbl.Font = Enum.Font.Gotham
			bdLbl.Text = rec.fruitBreakdown
			bdLbl.TextColor3 = P.textHint
			bdLbl.TextSize = 9
			bdLbl.TextXAlignment = Enum.TextXAlignment.Left
			bdLbl.TextTruncate = Enum.TextTruncate.AtEnd
			bdLbl.ZIndex = 4
			bdLbl.Parent = card
		end

		y = y + cardH + 4
	end
	scroll.CanvasSize = UDim2.fromOffset(0, math.max(0, y + 2))
end

local function fullRefreshUI(showMsg)
	refreshData()
	rebuildPlayerListUI()
	rebuildMutationListUI()
	rebuildHistoryUI()
	updatePreviewAndControls()
	if showMsg then
		setStatus(string.format("Refreshed: %d player | %d mutasi", #App.scan.players, #App.scan.mutList), "idle")
	end
end

local function clearTradeSelections()
	if App.running then
		setStatus("Stop trade dulu untuk clear pilihan", "warn")
		return
	end
	App.useTP = false
	App.useChoc = false
	App.tpText = ""
	App.chocText = ""
	App.giantOnly = false
	App.giantMinText = ""
	App.selectedMuts = {}
	App.mutQtyText = {}
	if UI.tpBox then UI.tpBox.Text = "" end
	if UI.chocBox then UI.chocBox.Text = "" end
	if UI.giantMinBox then UI.giantMinBox.Text = "" end
	refreshData()
	rebuildMutationListUI()
	updatePreviewAndControls()
	setStatus("Pilihan trade di-reset (webhook & history aman)", "idle")
end

-- ── Engine Trade Batch (EXACT dari auto-trade-buyer.lua_2) ───────
local function stopOrder(msg, kind)
	local prevInTrade = App.inTrade
	App.running = false
	if prevInTrade and App.batch and not App.batch.sentReady then
		pcall(function() tradeRemote:FireServer("cancel") end)
	end
	if not App.inTrade and not App.verifying then
		App.order = nil
		App.batch = nil
	end
	fullRefreshUI(false)
	setStatus(msg or "Dihentikan", kind or "warn")
end

local function briefPetPayload(v)
	if type(v) ~= "table" then return tostring(v) end
	local parts = {}
	for k, val in pairs(v) do
		if #parts >= 8 then
			parts[#parts + 1] = "..."
			break
		end
		if type(val) == "boolean" then
			parts[#parts + 1] = tostring(k)
		elseif typeof(val) == "Instance" then
			parts[#parts + 1] = tostring(k) .. "=" .. tostring(val.Name)
		elseif type(val) == "table" then
			parts[#parts + 1] = tostring(k) .. "={...}"
		else
			parts[#parts + 1] = tostring(k) .. "=" .. tostring(val)
		end
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function buildPetFormats(insts)
	local formats = {}
	local idNums, idStrs, idMapNum, idMapStr, instMap = {}, {}, {}, {}, {}
	local idSpeciesMap, idInstanceMap = {}, {}
	local petTablesFull, petTablesUpperId, petTablesLowerId = {}, {}, {}
	local speciesList, speciesMap = {}, {}
	local allNumeric = true
	for _, inst in ipairs(insts or {}) do
		local id = inst:GetAttribute("PetId")
		if id == nil then id = inst:GetAttribute("Id") end
		local num = tonumber(id)
		if num then
			idNums[#idNums + 1] = num
			idMapNum[num] = true
		else
			allNumeric = false
		end
		local idStr = tostring(id or "")
		idStrs[#idStrs + 1] = idStr
		idMapStr[idStr] = true
		instMap[inst] = true
		local species = tostring(inst:GetAttribute("PetSpecies") or inst:GetAttribute("Species") or inst.Name or "")
		idSpeciesMap[id or idStr] = species
		idInstanceMap[id or idStr] = inst
		speciesList[#speciesList + 1] = species
		speciesMap[species] = (speciesMap[species] or 0) + 1
		petTablesFull[#petTablesFull + 1] = {
			PetId = id,
			PetSpecies = species,
			Name = species,
			Species = species,
			PetMutation = inst:GetAttribute("PetMutation"),
			PetGiant = inst:GetAttribute("PetGiant"),
			PetTier = inst:GetAttribute("PetTier"),
			PetIncome = inst:GetAttribute("PetIncome"),
		}
		petTablesUpperId[#petTablesUpperId + 1] = { Id = id, PetId = id, Species = species, PetSpecies = species }
		petTablesLowerId[#petTablesLowerId + 1] = { id = id, petId = id, species = species, petSpecies = species }
	end
	local instArr = {}
	for _, inst in ipairs(insts or {}) do instArr[#instArr + 1] = inst end
	formats[#formats + 1] = { name = "instances", value = instArr }
	if allNumeric and #idNums > 0 then
		formats[#formats + 1] = { name = "id_array_num", value = idNums }
		formats[#formats + 1] = { name = "id_map_num", value = idMapNum }
	end
	formats[#formats + 1] = { name = "id_array_str", value = idStrs }
	formats[#formats + 1] = { name = "id_map_str", value = idMapStr }
	formats[#formats + 1] = { name = "pet_tables_full", value = petTablesFull }
	formats[#formats + 1] = { name = "id_species_map", value = idSpeciesMap }
	formats[#formats + 1] = { name = "id_instance_map", value = idInstanceMap }
	formats[#formats + 1] = { name = "pet_tables_upper_id", value = petTablesUpperId }
	formats[#formats + 1] = { name = "pet_tables_lower_id", value = petTablesLowerId }
	formats[#formats + 1] = { name = "species_array", value = speciesList }
	formats[#formats + 1] = { name = "species_count_map", value = speciesMap }
	formats[#formats + 1] = { name = "instance_map", value = instMap }
	return formats
end

local function selectPetPayload(b, attempt)
	local formats = b.petFormats
	if type(formats) == "table" and #formats > 0 then
		local idx = math.min(math.max(attempt, 1), #formats)
		local f = formats[idx]
		return f.value, f.name
	end
	return b.pets or {}, "instances"
end

local function createNextBatch()
	local o = App.order
	if not o then return nil, "Order kosong" end

	local remTP = math.max(0, o.targetTP - o.deliveredTP)
	local remChoc = math.max(0, o.targetChoc - o.deliveredChoc)
	local remFruits = math.max(0, o.targetFruits - o.deliveredFruits)
	local remPets = math.max(0, (o.targetPets or 0) - (o.deliveredPets or 0))

	if remTP <= 0 and remChoc <= 0 and remFruits <= 0 and remPets <= 0 then
		return "done", nil
	end

	-- Cek stok aktual sebelum kirim batch berikutnya
	local curTP = getAttrNum("TimePoints")
	local curChoc = getAttrNum("Chocolate")
	if remTP > 0 and curTP < remTP then
		return nil, string.format("Stok TP kurang (%s < %s)", formatInt(curTP), formatInt(remTP))
	end
	if remChoc > 0 and curChoc < remChoc then
		return nil, string.format("Stok Choc kurang (%s < %s)", formatInt(curChoc), formatInt(remChoc))
	end

	local pickCount = math.min(MAX_FRUITS_PER_TRADE, remFruits)
	local fruitInsts = {}
	local fruitKeys = {}
	if pickCount > 0 then
		local bpSet = scanFruitSet(LocalPlayer:FindFirstChild("Backpack"))
		local chSet = scanFruitSet(LocalPlayer.Character)
		local inCharCount = 0
		for _, key in ipairs(o.fruitQueue) do
			if not o.deliveredFruitKeys[key] then
				local inst = bpSet[key]
				if inst then
					table.insert(fruitInsts, inst)
					table.insert(fruitKeys, key)
					if #fruitInsts >= pickCount then
						break
					end
				elseif chSet[key] then
					inCharCount = inCharCount + 1
				end
			end
		end
		if #fruitInsts < pickCount then
			if inCharCount > 0 then
				return nil, string.format("%d fruit terkunci ada di Character (unequip dulu!)", inCharCount)
			end
			return nil, string.format("Fruit di Backpack kurang (%d/%d)", #fruitInsts, pickCount)
		end
	end

	local remainingSlots = MAX_FRUITS_PER_TRADE - #fruitInsts
	local pickPets = math.min(remainingSlots, remPets)
	local petInsts, petKeys = {}, {}
	if pickPets > 0 then
		local bp = LocalPlayer:FindFirstChild("Backpack")
		local bpPets = {}
		if bp then
			for _, item in ipairs(bp:GetChildren()) do
				if isNonFruitTool(item) then
					local key = getFruitKey(item)
					if not bpPets[key] then
						bpPets[key] = item
					end
				end
			end
		end
		local picked = {}
		for _, key in ipairs(o.petQueue or {}) do
			if #petInsts >= pickPets then break end
			if not (o.deliveredPetKeys and o.deliveredPetKeys[key]) and not picked[key] then
				local inst = bpPets[key]
				if inst then
					picked[key] = true
					table.insert(petInsts, inst)
					table.insert(petKeys, key)
				end
			end
		end
		if #petInsts < pickPets then
			logBackpackPets("shortage")
			return nil, string.format("Pet di Backpack kurang (%d/%d) - pindahkan pet dari Pen ke Backpack", #petInsts, pickPets)
		end
		if TRADE_DEBUG then
			warn(string.format("[BuyerTrade][DEBUG] batch=%d pickPets=%d keys=%s", o.batchCounter + 1, #petInsts, table.concat(petKeys, ",")))
			for _, inst in ipairs(petInsts) do
				warn("[BuyerTrade][DEBUG]   pet: " .. describeInstShort(inst, 20))
			end
		end
	end

	return {
		num = o.batchCounter + 1,
		pts = remTP,
		choc = remChoc,
		fruits = fruitInsts,
		fruitKeys = fruitKeys,
		pets = petInsts,
		petKeys = petKeys,
		petFormats = (#petInsts > 0) and buildPetFormats(petInsts) or {},
		acceptedPetPayload = nil,
		lastPetPayload = nil,
		lastPetFormat = nil,
		beforeTP = curTP,
		beforeChoc = curChoc,
		offered = false,
		offerAttempts = 0,
		lastOfferAt = -999,
		readyAttempts = 0,
		lastReadyAt = -999,
		sentReady = false,
		retryPending = false,
		readyRetryPending = false,
		forceReadyLogged = false,
		stateCount = 0,
		lastState = nil,
		stateReadyTheirs = false,
		overOfferAbort = false,
		startedAt = os.clock(),
	}, nil
end

local function pushBatchOfferAndReady(stateData)
	local o = App.order
	local b = App.batch
	if not App.inTrade or not o or not b or not isAlive() then
		return
	end
	if b.overOfferAbort then
		return
	end

	local sid = App.sessionId
	local activeState = (type(stateData) == "table" and stateData) or b.lastState
	if type(activeState) == "table" then
		if activeState.readyTheirs == true then
			b.stateReadyTheirs = true
		end
	end

	-- Guard anti kirim kosong
	local petCount = #(b.pets or {})
	if b.pts <= 0 and b.choc <= 0 and #b.fruits == 0 and petCount == 0 then
		pcall(function() tradeRemote:FireServer("cancel") end)
		return
	end

	local payload = {
		pets = (b.acceptedPetPayload ~= nil) and b.acceptedPetPayload or (b.pets or {}),
		chocolate = b.choc,
		fruits = b.fruits,
		points = b.pts,
		eggs = {},
	}

	local mine = type(activeState) == "table" and (activeState.mine or activeState.yours or activeState.ours) or nil
	if type(mine) == "table" then
		local mPts = tonumber(mine.points) or 0
		local mChoc = tonumber(mine.chocolate) or 0
		local mFr = countTableEntries(mine.fruits)
		local mPets = countTableEntries(mine.pets)
		local mineHasAny = (mPts > 0 or mChoc > 0 or mFr > 0 or mPets > 0)

		-- Guard KERAS anti kelebihan (over-offer)
		if mPts > b.pts or mChoc > b.choc or mFr > #b.fruits or mPets > petCount then
			b.overOfferAbort = true
			warn(string.format("[BuyerTrade] OVER-OFFER terdeteksi! mine=[%d,%d,%d,%d] > batch=[%d,%d,%d,%d] -> cancel!", mPts, mChoc, mFr, mPets, b.pts, b.choc, #b.fruits, petCount))
			pcall(function() tradeRemote:FireServer("cancel") end)
			App.running = false
			setStatus("Dibatalkan: offer melebihi target!", "error")
			updatePreviewAndControls()
			return
		end

		if petCount > 0 or TRADE_DEBUG then
			warn(string.format("[BuyerTrade][DEBUG] bandingkan batch=%d mine=[pts=%d,choc=%d,fr=%d,pet=%d] target=[pts=%d,choc=%d,fr=%d,pet=%d]", b.num, mPts, mChoc, mFr, mPets, b.pts, b.choc, #b.fruits, petCount))
		end
		local exactMatch = (mPts == b.pts and mChoc == b.choc and mFr == #b.fruits and mPets == petCount)
		local usingForceReady = false

		if exactMatch and petCount > 0 and b.acceptedPetPayload == nil and b.lastPetPayload ~= nil then
			b.acceptedPetPayload = b.lastPetPayload
			warn(string.format("[BuyerTrade][PET] FORMAT DITERIMA: %s (offer#%d, mine.pets=%d)", tostring(b.lastPetFormat), b.offerAttempts or 0, mPets))
		end

		local petFormats = b.petFormats or {}
		local maxOfferAttempts = MAX_OFFER_RETRIES
		if petCount > 0 and #petFormats > maxOfferAttempts then
			maxOfferAttempts = #petFormats
		end
		local attemptInterval = (petCount > 0) and PET_OFFER_PROBE_INTERVAL or OFFER_RETRY_INTERVAL

		if not exactMatch then
			if b.offerAttempts < maxOfferAttempts then
				if (os.clock() - b.lastOfferAt) >= attemptInterval then
					b.offerAttempts = b.offerAttempts + 1
					b.lastOfferAt = os.clock()
					b.offered = true
					local petPayload, petFormatName = selectPetPayload(b, b.offerAttempts)
					payload.pets = petPayload
					b.lastPetPayload = petPayload
					b.lastPetFormat = petFormatName
					setStatus(string.format("Batch #%d: kirim offer #%d...", b.num, b.offerAttempts), "active")
					if petCount > 0 or TRADE_DEBUG then
						warn(string.format("[BuyerTrade][PET] offer#%d batch=%d format=%s pets=%d payload=%s", b.offerAttempts, b.num, tostring(petFormatName), petCount, briefPetPayload(petPayload)))
						if petCount > 0 and tostring(petFormatName) == "instances" then
							for _, inst in ipairs(b.pets or {}) do
								warn("[BuyerTrade][PET]   kirim: " .. describeInstShort(inst, 20))
							end
						end
					end
					local ok, err = pcall(function()
						tradeRemote:FireServer("offer", payload)
					end)
					if not ok then
						warn("[BuyerTrade] offer error:", tostring(err))
					end
				end
				if not b.retryPending then
					b.retryPending = true
					task.delay(attemptInterval + 0.12, function()
						b.retryPending = false
						if App.inTrade and sid == App.sessionId and isAlive() then
							pushBatchOfferAndReady(b.lastState)
						end
					end)
				end
				return
			end

			if mineHasAny then
				-- State lokal terisi TAPI tidak cocok jumlahnya -> jangan pernah ready!
				b.overOfferAbort = true
				warn(string.format("[BuyerTrade] Offer mismatch non-zero! mine=[%d,%d,%d,%d] vs target=[%d,%d,%d,%d] -> cancel.", mPts, mChoc, mFr, mPets, b.pts, b.choc, #b.fruits, petCount))
				pcall(function() tradeRemote:FireServer("cancel") end)
				App.running = false
				setStatus(string.format("Offer tidak cocok (%d/%d Fr, %d/%d Pet) -> stop", mFr, #b.fruits, mPets, petCount), "error")
				updatePreviewAndControls()
				return
			end

			if petCount > 0 then
				b.overOfferAbort = true
				warn(string.format("[BuyerTrade][PET] Semua %d format pets ditolak server (mine.pets tetap 0, format terakhir=%s) -> cancel.", maxOfferAttempts, tostring(b.lastPetFormat)))
				pcall(function() tradeRemote:FireServer("cancel") end)
				App.running = false
				setStatus("Server menolak offer pet (semua format dicoba) - kirim log F9", "error")
				updatePreviewAndControls()
				return
			end

			-- mine == {0,0,[]} -> lag sinkronisasi fruits-only di game ini
			usingForceReady = true
			if not b.forceReadyLogged then
				b.forceReadyLogged = true
				warn(string.format("[BuyerTrade] Batch #%d: mine lokal masih kosong (stateCount=%d) setelah %dx offer -> lanjut force-ready.", b.num, b.stateCount, b.offerAttempts))
			end
		end

		if activeState.readyMine == true then
			setStatus(string.format("Batch #%d: menunggu player ready...", b.num), "active")
			return
		end

		if b.readyAttempts < MAX_READY_RETRIES then
			if (os.clock() - b.lastReadyAt) >= READY_RETRY_INTERVAL then
				b.readyAttempts = b.readyAttempts + 1
				b.lastReadyAt = os.clock()
				b.sentReady = true
				setStatus(
					string.format("Batch #%d: %s #%d", b.num, usingForceReady and "force-ready" or "ready", b.readyAttempts),
					"active"
				)
				local ok, err = pcall(function()
					tradeRemote:FireServer("ready", true, {
						chocolate = b.choc,
						points = b.pts,
						fruits = b.fruits,
						pets = (b.acceptedPetPayload ~= nil) and b.acceptedPetPayload or (b.pets or {}),
					})
				end)
				if not ok then
					warn("[BuyerTrade] ready error:", tostring(err))
				end
			end
			if b.readyAttempts < MAX_READY_RETRIES and not b.readyRetryPending then
				b.readyRetryPending = true
				task.delay(READY_RETRY_INTERVAL + 0.15, function()
					b.readyRetryPending = false
					if App.inTrade and sid == App.sessionId and isAlive() then
						pushBatchOfferAndReady(b.lastState)
					end
				end)
			end
		end
		return
	end

	-- Fallback bila server tidak menyertakan tabel mine/yours/ours
	if not b.offered then
		b.offered = true
		b.offerAttempts = 1
		setStatus(string.format("Batch #%d: kirim offer...", b.num), "active")
		local fbPetPayload, fbPetFormat = selectPetPayload(b, 1)
		payload.pets = fbPetPayload
		b.lastPetPayload = fbPetPayload
		b.lastPetFormat = fbPetFormat
		if petCount > 0 or TRADE_DEBUG then
			warn(string.format("[BuyerTrade][PET] offer(fallback) batch=%d format=%s pets=%d payload=%s", b.num, tostring(fbPetFormat), petCount, briefPetPayload(fbPetPayload)))
		end
		pcall(function() tradeRemote:FireServer("offer", payload) end)
	end
	task.wait(0.18)
	if not App.inTrade or sid ~= App.sessionId or not isAlive() or b.overOfferAbort then
		return
	end
	if not b.sentReady then
		b.sentReady = true
		setStatus(string.format("Batch #%d: ready...", b.num), "active")
		pcall(function()
			tradeRemote:FireServer("ready", true, {
				chocolate = b.choc,
				points = b.pts,
				fruits = b.fruits,
				pets = (b.acceptedPetPayload ~= nil) and b.acceptedPetPayload or (b.pets or {}),
			})
		end)
	end
end

local function recordBatchMutBreakdown(o, removedKeys)
	local counts = {}
	for k in pairs(removedKeys) do
		local mk = o.keyToMutKey and o.keyToMutKey[k]
		if mk then
			counts[mk] = (counts[mk] or 0) + 1
			o.deliveredMutCounts[mk] = (o.deliveredMutCounts[mk] or 0) + 1
			o.deliveredMutLabels[mk] = o.keyToMutLabel[k] or formatTitleCase(mk)
		end
	end
	return formatBreakdownFromMap(counts, o.deliveredMutLabels)
end

local function allocateBucket(o, kind, amount)
	local left = math.floor(tonumber(amount) or 0)
	if left <= 0 or not o or not o.buckets then return end
	for _, b in ipairs(o.buckets) do
		if left <= 0 then break end
		if b.kind == kind and b.delivered < b.count then
			local take = math.min(left, b.count - b.delivered)
			b.delivered = b.delivered + take
			left = left - take
		end
	end
end

local function getOrderProgressItems(o)
	local list, agg = {}, {}
	if not o or not o.buckets then return list end
	for _, b in ipairs(o.buckets) do
		local n = math.floor(tonumber(b.delivered) or 0)
		if n > 0 then
			local key = string.lower(tostring(b.name or ""))
			if key ~= "" then
				if not agg[key] then
					agg[key] = { name = b.name, count = 0 }
					list[#list + 1] = key
				end
				agg[key].count = agg[key].count + math.min(n, b.count)
			end
		end
	end
	local items = {}
	for _, key in ipairs(list) do
		items[#items + 1] = agg[key]
	end
	return items
end

local autoProgressBusy = false
local autoProgressPending = nil
local function reportAutoProgress(o)
	if not o or not o.code then return end
	local items = getOrderProgressItems(o)
	if #items == 0 then return end
	-- Snapshot inventory di main thread, kirim progres berurutan lewat worker agar tidak memblokir trade.
	local inv = collectInventoryItems and collectInventoryItems() or nil
	local job = { code = tostring(o.code), items = items, inv = inv }
	if autoProgressBusy then
		autoProgressPending = job
		return
	end
	autoProgressBusy = true
	task.spawn(function()
		local cur = job
		while cur do
			if Service and Service.progress then
				Service.progress(cur.code, cur.items, cur.inv)
			end
			cur = autoProgressPending
			autoProgressPending = nil
			if cur then task.wait(0.1) end
		end
		autoProgressBusy = false
	end)
end

local function verifyClosedBatch(b, o, closedStatus)
	App.verifying = true
	setStatus(string.format("Batch #%d: verifikasi hasil...", b.num), "active")

	local maxWait = (closedStatus == "cancelled") and 1.4 or VERIFY_MAX_SECONDS
	local elapsed = 0
	local tpDrop, chocDrop = 0, 0
	local removedKeys = {}
	local removedCount = 0
	local removedPetKeys = {}
	local removedPetCount = 0

	while elapsed < maxWait and isAlive() do
		task.wait(VERIFY_POLL_INTERVAL)
		elapsed = elapsed + VERIFY_POLL_INTERVAL

		local curTP = getAttrNum("TimePoints")
		local curChoc = getAttrNum("Chocolate")
		tpDrop = math.max(0, b.beforeTP - curTP)
		chocDrop = math.max(0, b.beforeChoc - curChoc)

		removedKeys = {}
		removedCount = 0
		for _, k in ipairs(b.fruitKeys) do
			local still = isFruitStillHeld(k)
			if not still then
				removedKeys[k] = true
				removedCount = removedCount + 1
			end
		end
		removedPetKeys = {}
		removedPetCount = 0
		for _, k in ipairs(b.petKeys or {}) do
			local still = isToolStillHeld(k)
			if not still then
				removedPetKeys[k] = true
				removedPetCount = removedPetCount + 1
			end
		end

		local tpDone = (b.pts <= 0) or (tpDrop >= b.pts)
		local chocDone = (b.choc <= 0) or (chocDrop >= b.choc)
		local frDone = (#b.fruitKeys <= 0) or (removedCount >= #b.fruitKeys)
		local petTotal = #(b.petKeys or {})
		local petDone = (petTotal <= 0) or (removedPetCount >= petTotal)
		if tpDone and chocDone and frDone and petDone then
			task.wait(0.25)
			break
		end
	end

	-- Re-read final check sekali lagi setelah settle
	local finalTP = getAttrNum("TimePoints")
	local finalChoc = getAttrNum("Chocolate")
	tpDrop = math.max(0, b.beforeTP - finalTP)
	chocDrop = math.max(0, b.beforeChoc - finalChoc)
	removedKeys = {}
	removedCount = 0
	for _, k in ipairs(b.fruitKeys) do
		local still = isFruitStillHeld(k)
		if not still then
			removedKeys[k] = true
			removedCount = removedCount + 1
		end
	end
	removedPetKeys = {}
	removedPetCount = 0
	for _, k in ipairs(b.petKeys or {}) do
		local still = isToolStillHeld(k)
		if not still then
			removedPetKeys[k] = true
			removedPetCount = removedPetCount + 1
		end
	end

	local frTarget = #b.fruitKeys
	local petTarget = #(b.petKeys or {})
	local tpLooksDone = (b.pts > 0) and (tpDrop >= math.max(1, math.floor(b.pts * 0.5)))
	local chocLooksDone = (b.choc > 0) and (chocDrop >= math.max(1, math.floor(b.choc * 0.5)))
	local allFruitsGone = (frTarget > 0) and (removedCount == frTarget)
	local partialFruits = (frTarget > 0) and (removedCount > 0 and removedCount < frTarget)
	local allPetsGone = (petTarget > 0) and (removedPetCount == petTarget)
	local partialPets = (petTarget > 0) and (removedPetCount > 0 and removedPetCount < petTarget)
	local anyDrop = (tpDrop > 0) or (chocDrop > 0) or (removedCount > 0) or (removedPetCount > 0)

	local verdict = "retry" -- ok | retry | pause
	local note = ""

	if closedStatus == "completed" then
		if partialFruits or (frTarget > 0 and not allFruitsGone) or partialPets or (petTarget > 0 and not allPetsGone) then
			verdict = "pause"
			note = string.format("Batch #%d ambigu: completed tapi item %d/%d keluar. Cek manual!", b.num, removedCount + removedPetCount, frTarget + petTarget)
		else
			verdict = "ok"
			local addedFruits, addedPets = 0, 0
			if b.pts > 0 then o.deliveredTP = o.deliveredTP + b.pts end
			if b.choc > 0 then o.deliveredChoc = o.deliveredChoc + b.choc end
			for k in pairs(removedKeys) do
				if not o.deliveredFruitKeys[k] then
					o.deliveredFruitKeys[k] = true
					o.deliveredFruits = o.deliveredFruits + 1
					addedFruits = addedFruits + 1
				end
			end
			for k in pairs(removedPetKeys) do
				if not o.deliveredPetKeys[k] then
					o.deliveredPetKeys[k] = true
					o.deliveredPets = (o.deliveredPets or 0) + 1
					addedPets = addedPets + 1
				end
			end
			allocateBucket(o, "tp", b.pts or 0)
			allocateBucket(o, "choc", b.choc or 0)
			allocateBucket(o, "fruit", addedFruits)
			allocateBucket(o, "pet", addedPets)
			o.batchCounter = o.batchCounter + 1
			o.retryCount = 0
			note = string.format("Batch #%d sukses!", b.num)
		end
	elseif closedStatus == "cancelled" then
		if anyDrop then
			verdict = "pause"
			note = string.format("Cancel tapi saldo/item berubah (TP-%s Ch-%s Fr-%d Pet-%d). Cek manual!", formatInt(tpDrop), formatInt(chocDrop), removedCount, removedPetCount)
		else
			verdict = "retry"
			note = string.format("Batch #%d dibatalkan/timeout", b.num)
		end
	else
		if partialFruits or partialPets then
			verdict = "pause"
			note = string.format("Batch #%d: item terhapus sebagian (Fr %d/%d, Pet %d/%d). Cek manual!", b.num, removedCount, frTarget, removedPetCount, petTarget)
		elseif (b.pts > 0 and tpDrop > 0 and not tpLooksDone) or (b.choc > 0 and chocDrop > 0 and not chocLooksDone) then
			verdict = "pause"
			note = string.format("Batch #%d: saldo berubah sebagian (TP-%s Ch-%s). Cek manual!", b.num, formatInt(tpDrop), formatInt(chocDrop))
		else
			local confirmedByFruits = allFruitsGone or allPetsGone
			local confirmedTP = (b.pts <= 0) or tpLooksDone or confirmedByFruits
			local confirmedChoc = (b.choc <= 0) or chocLooksDone or confirmedByFruits
			local confirmedFr = (frTarget <= 0) or allFruitsGone
			local confirmedPets = (petTarget <= 0) or allPetsGone

			if anyDrop and confirmedTP and confirmedChoc and confirmedFr and confirmedPets then
				verdict = "ok"
				local addedFruits, addedPets = 0, 0
				if b.pts > 0 then o.deliveredTP = o.deliveredTP + b.pts end
				if b.choc > 0 then o.deliveredChoc = o.deliveredChoc + b.choc end
				for k in pairs(removedKeys) do
					if not o.deliveredFruitKeys[k] then
						o.deliveredFruitKeys[k] = true
						o.deliveredFruits = o.deliveredFruits + 1
						addedFruits = addedFruits + 1
					end
				end
				for k in pairs(removedPetKeys) do
					if not o.deliveredPetKeys[k] then
						o.deliveredPetKeys[k] = true
						o.deliveredPets = (o.deliveredPets or 0) + 1
						addedPets = addedPets + 1
					end
				end
				allocateBucket(o, "tp", b.pts or 0)
				allocateBucket(o, "choc", b.choc or 0)
				allocateBucket(o, "fruit", addedFruits)
				allocateBucket(o, "pet", addedPets)
				o.batchCounter = o.batchCounter + 1
				o.retryCount = 0
				note = string.format("Batch #%d terverifikasi sukses!", b.num)
			elseif not anyDrop then
				if b.sentReady and b.stateReadyTheirs and (b.pts > 0 or b.choc > 0) then
					verdict = "pause"
					note = "Status TP/Choc tidak pasti (keduanya ready). Cek manual!"
				else
					verdict = "retry"
					note = string.format("Batch #%d belum terkirim (ulang...)", b.num)
				end
			else
				verdict = "pause"
				note = string.format("Batch #%d tidak pasti (TP-%s Ch-%s Fr-%d/%d Pet-%d/%d). Cek manual!", b.num, formatInt(tpDrop), formatInt(chocDrop), removedCount, frTarget, removedPetCount, petTarget)
			end
		end
	end

	App.verifying = false
	App.batch = nil

	if verdict == "pause" then
		App.running = false
		setStatus(note, "error")
		fullRefreshUI(false)
		return
	elseif verdict == "retry" then
		if b.overOfferAbort then
			App.running = false
			fullRefreshUI(false)
			return
		end
		if not App.running then
			App.order = nil
			fullRefreshUI(false)
			setStatus("Trade dihentikan", "warn")
			return
		end
		o.retryCount = (o.retryCount or 0) + 1
		if o.retryCount > MAX_BATCH_RETRIES then
			App.running = false
			setStatus(string.format("Stop setelah %dx gagal/cancel", MAX_BATCH_RETRIES), "error")
			fullRefreshUI(false)
			return
		end
		setStatus(string.format("%s (retry %d/%d)", note, o.retryCount, MAX_BATCH_RETRIES), "warn")
		refreshData()
		rebuildMutationListUI()
		updatePreviewAndControls()
		return
	end

	-- verdict == "ok"
	reportAutoProgress(o)
	local batchBd = recordBatchMutBreakdown(o, removedKeys)
	local remTP = math.max(0, o.targetTP - o.deliveredTP)
	local remChoc = math.max(0, o.targetChoc - o.deliveredChoc)
	local remFruits = math.max(0, o.targetFruits - o.deliveredFruits)
	local remPets = math.max(0, (o.targetPets or 0) - (o.deliveredPets or 0))
	local orderFinished = (remTP <= 0 and remChoc <= 0 and remFruits <= 0 and remPets <= 0)

	if Config.webhookMode == "batch" then
		local recTitle = "Batch #" .. tostring(b.num) .. " Sukses"
		task.spawn(function()
			local ok, msg = sendDiscordWebhook(recTitle, o.buyerName, b.pts, b.choc, removedCount, batchBd, b.beforeTP, finalTP, b.beforeChoc, finalChoc, false, removedPetCount)
			if Config.webhookEnabled then
				setWebhookStatus(msg, ok and "done" or "error")
			end
		end)
		if not orderFinished then
			addHistoryRecord({
				time = os.date("%Y-%m-%d %H:%M:%S"),
				buyer = o.buyerName,
				status = "BATCH #" .. tostring(b.num),
				tp = b.pts,
				choc = b.choc,
				fruits = removedCount,
				pets = removedPetCount,
				fruitBreakdown = batchBd,
			})
		end
	end

	refreshData()
	rebuildMutationListUI()

	if orderFinished then
		local totalBd = formatBreakdownFromMap(o.deliveredMutCounts, o.deliveredMutLabels)
		addHistoryRecord({
			time = os.date("%Y-%m-%d %H:%M:%S"),
			buyer = o.buyerName,
			status = "SELESAI",
			tp = o.deliveredTP,
			choc = o.deliveredChoc,
			fruits = o.deliveredFruits,
			pets = o.deliveredPets or 0,
			fruitBreakdown = totalBd,
		})
		if Config.webhookMode ~= "batch" then
			task.spawn(function()
				local ok, msg = sendDiscordWebhook("Trade Completed", o.buyerName, o.deliveredTP, o.deliveredChoc, o.deliveredFruits, totalBd, o.startTP, finalTP, o.startChoc, finalChoc, false, o.deliveredPets or 0)
				if Config.webhookEnabled then
					setWebhookStatus(msg, ok and "done" or "error")
				end
			end)
		end

		local doneMsg = string.format(
			"SELESAI! %s TP | %s Ch | %d Fr | %d Pet",
			formatInt(o.deliveredTP),
			formatInt(o.deliveredChoc),
			o.deliveredFruits,
			o.deliveredPets or 0
		)
		App.running = false
		App.order = nil
		rebuildHistoryUI()
		updatePreviewAndControls()
		setStatus(doneMsg, "done")
	else
		rebuildHistoryUI()
		setStatus(string.format("%s Sisa: %s TP | %s Ch | %d Fr | %d Pet", note, formatInt(remTP), formatInt(remChoc), remFruits, remPets), "active")
		updatePreviewAndControls()
	end
end

-- ── Listener Trade Remote & Popup ────────────────────────────────
table.insert(Runtime.connections, tradeRemote.OnClientEvent:Connect(function(action, data, extra1, extra2)
	if not isAlive() then return end

	if action == "state" and type(data) == "table" then
		if not App.running or not App.order then
			if TRADE_DEBUG or ENV.TRADE_DEBUG == true then
				warn("[BuyerTrade][DEBUG] state(manual/no-order): " .. summarizeTradeState(data))
			end
			return
		end
		local partnerRef, partnerPlr = extractInviterRef(nil, data.partner, data.partnerName, extra1)
		local matches = (partnerPlr and partnerPlr.UserId == App.order.buyerUserId) or isTargetBuyerRef(partnerRef)
		if partnerPlr and not matches then
			warn(string.format("[BuyerTrade] Partner %s (%d) bukan player %s -> cancel!", partnerPlr.Name, partnerPlr.UserId, App.order.buyerName))
			pcall(function() tradeRemote:FireServer("cancel") end)
			return
		elseif partnerRef ~= nil and not partnerPlr and not matches then
			warn(string.format("[BuyerTrade] Partner ref %s tidak cocok -> cancel!", tostring(partnerRef)))
			pcall(function() tradeRemote:FireServer("cancel") end)
			return
		end

		if not App.batch then
			local nb, err = createNextBatch()
			if nb == "done" or not nb then
				pcall(function() tradeRemote:FireServer("cancel") end)
				if err then
					App.running = false
					setStatus(err, "error")
					updatePreviewAndControls()
				end
				return
			end
			App.batch = nb
		end

		local entering = not App.inTrade
		if entering then
			App.sessionId = App.sessionId + 1
			App.batch.beforeTP = getAttrNum("TimePoints")
			App.batch.beforeChoc = getAttrNum("Chocolate")
			App.batch.startedAt = os.clock()
		end
		App.inTrade = true
		App.batch.lastState = data
		App.batch.stateCount = App.batch.stateCount + 1
		local hasPetInterest = ((App.order.targetPets or 0) > 0) or (#(App.batch.pets or {}) > 0)
		App.batch.debugStates = (App.batch.debugStates or 0) + 1
		if TRADE_DEBUG or (hasPetInterest and App.batch.debugStates <= 8) then
			warn(string.format("[BuyerTrade][DEBUG] state#%d batch=%d: %s", App.batch.stateCount, App.batch.num, summarizeTradeState(data)))
		end
		if data.readyTheirs == true then
			App.batch.stateReadyTheirs = true
		end

		pushBatchOfferAndReady(data)
		return
	elseif action == "closed" then
		if not App.inTrade then return end
		App.sessionId = App.sessionId + 1
		App.inTrade = false
		local b = App.batch
		local o = App.order
		if b and o then
			local closedStatus = classifyClosedEvent(data)
			task.spawn(verifyClosedBatch, b, o, closedStatus)
		else
			App.batch = nil
		end
		return
	end

	if not App.running or not App.order or App.inTrade or App.verifying then
		return
	end

	local actionLow = string.lower(tostring(action or ""))
	if NON_INVITE_ACTIONS[actionLow] then
		return
	end

	local invRef, invPlr = extractInviterRef(action, data, extra1, extra2)
	if invRef == nil then
		scanAndHandlePopup()
		return
	end

	if (invPlr and invPlr.UserId == App.order.buyerUserId) or isTargetBuyerRef(invRef) then
		local key = invPlr and tostring(invPlr.UserId) or tostring(invRef)
		if (os.clock() - (App.lastAcceptAt[key] or -999)) < ACCEPT_COOLDOWN then
			return
		end
		App.lastAcceptAt[key] = os.clock()
		scanAndHandlePopup()
		pcall(function()
			if invPlr then
				tradeRemote:FireServer("accept", invPlr)
				tradeRemote:FireServer("accept", invPlr.UserId)
			elseif type(data) == "table" then
				tradeRemote:FireServer("accept", data)
			end
			tradeRemote:FireServer("accept")
		end)
	elseif invPlr then
		pcall(function()
			tradeRemote:FireServer("decline", invPlr)
			tradeRemote:FireServer("decline", invPlr.UserId)
		end)
	end
end))

-- ── Main Order Loop ──────────────────────────────────────────────
local function startOrder(autoCfg)
	local buyerPlr, targetTP, targetChoc, fruitQueue, keyToMutKey, keyToMutLabel
	local petQueue, keyToPetName

	if autoCfg then
		-- Order otomatis dari bot toko (buyer & item sudah ditentukan)
		buyerPlr = autoCfg.buyer
		targetTP = autoCfg.tp or 0
		targetChoc = autoCfg.choc or 0
		fruitQueue = autoCfg.fruitQueue or {}
		keyToMutKey = autoCfg.keyToMutKey or {}
		keyToMutLabel = autoCfg.keyToMutLabel or {}
		petQueue = autoCfg.petQueue or {}
		keyToPetName = autoCfg.keyToPetName or {}
	else
		refreshData()
		rebuildPlayerListUI()
		rebuildMutationListUI()

		local eval = evaluateInputs()
		if not eval.ok then
			updatePreviewAndControls()
			setStatus(eval.err, "error")
			return
		end

		buyerPlr = eval.buyerPlr
		targetTP = eval.tp
		targetChoc = eval.choc
		petQueue, keyToPetName = {}, {}

		fruitQueue, keyToMutKey, keyToMutLabel = {}, {}, {}
		if eval.fruits > 0 then
			local q, kMut, kLbl, err = collectBackpackCandidatesByMut(eval.mutQtyMap, App.giantOnly, getMinGiantNum())
			if not q then
				setStatus(err or "Fruit Backpack kurang", "error")
				updatePreviewAndControls()
				return
			end
			fruitQueue = q
			keyToMutKey = kMut
			keyToMutLabel = kLbl
		end
	end

	local orderState = {
		code = autoCfg and autoCfg.code or nil,
		buckets = (autoCfg and autoCfg.buckets) or {},
		buyerUserId = buyerPlr.UserId,
		buyerName = buyerPlr.Name,
		targetTP = targetTP,
		targetChoc = targetChoc,
		targetFruits = #fruitQueue,
		targetPets = #petQueue,
		startTP = getAttrNum("TimePoints"),
		startChoc = getAttrNum("Chocolate"),
		fruitQueue = fruitQueue,
		keyToMutKey = keyToMutKey,
		keyToMutLabel = keyToMutLabel,
		petQueue = petQueue,
		keyToPetName = keyToPetName,
		deliveredMutCounts = {},
		deliveredMutLabels = {},
		deliveredTP = 0,
		deliveredChoc = 0,
		deliveredFruits = 0,
		deliveredPets = 0,
		deliveredFruitKeys = {},
		deliveredPetKeys = {},
		batchCounter = 0,
		retryCount = 0,
	}
	App.order = orderState
	App.batch = nil
	App.running = true
	updatePreviewAndControls()
	setStatus("Memulai trade ke " .. buyerPlr.Name .. "...", "active")

	task.spawn(function()
		while App.running and App.order and isAlive() do
			if App.inTrade or App.verifying then
				if App.inTrade and App.batch and (os.clock() - App.batch.startedAt) >= TRADE_TIMEOUT then
					warn("[BuyerTrade] Trade timeout -> cancel & cek delta.")
					pcall(function() tradeRemote:FireServer("cancel") end)
					task.wait(1.5)
					if App.inTrade and App.batch and App.order then
						App.inTrade = false
						verifyClosedBatch(App.batch, App.order, "unknown")
					end
				end
				task.wait(0.2)
				continue
			end

			local buyer = Players:GetPlayerByUserId(App.order.buyerUserId)
			if not buyer or not buyer.Parent then
				App.running = false
				setStatus("Player keluar dari server! Trade dihentikan.", "error")
				fullRefreshUI(false)
				break
			end

			local nb, err = createNextBatch()
			if nb == "done" then
				local o = App.order
				App.running = false
				App.order = nil
				fullRefreshUI(false)
				setStatus(string.format("SELESAI! %s TP | %s Ch | %d Fr | %d Pet", formatInt(o.deliveredTP), formatInt(o.deliveredChoc), o.deliveredFruits, o.deliveredPets or 0), "done")
				break
			elseif not nb then
				App.running = false
				setStatus(err or "Gagal membuat batch", "error")
				fullRefreshUI(false)
				break
			end

			App.batch = nb
			setStatus(string.format("Batch #%d: jalan ke %s...", nb.num, buyer.Name), "active")
			updatePreviewAndControls()

			local arrived = walkToPlayer(buyer)
			if not App.running or not isAlive() then break end
			if App.inTrade or App.verifying then continue end
			if not arrived then
				setStatus(string.format("Batch #%d: jarak jauh, tetap kirim request...", nb.num), "warn")
			end

			setStatus(string.format("Batch #%d: request ke %s...", nb.num, buyer.Name), "active")
			sendTradeRequest(buyer)

			local tWait = os.clock()
			while App.running and not App.inTrade and not App.verifying and (os.clock() - tWait) < TRADE_REQUEST_WAIT and isAlive() do
				scanAndHandlePopup()
				task.wait(0.15)
			end

			if App.running and not App.inTrade and not App.verifying then
				App.order.retryCount = (App.order.retryCount or 0) + 1
				if App.order.retryCount > MAX_BATCH_RETRIES then
					App.running = false
					App.batch = nil
					setStatus("Player tidak merespon request (" .. tostring(MAX_BATCH_RETRIES) .. "x).", "error")
					fullRefreshUI(false)
					break
				end
				setStatus(string.format("Request ulang (%d/%d)...", App.order.retryCount, MAX_BATCH_RETRIES), "warn")
				App.batch = nil
				task.wait(1.6)
				continue
			end

			while App.running and (App.inTrade or App.verifying) and isAlive() do
				if App.inTrade and App.batch and (os.clock() - App.batch.startedAt) >= TRADE_TIMEOUT then
					pcall(function() tradeRemote:FireServer("cancel") end)
					task.wait(1.5)
					if App.inTrade and App.batch and App.order then
						App.inTrade = false
						verifyClosedBatch(App.batch, App.order, "unknown")
					end
					break
				end
				task.wait(0.2)
			end

			if App.running and App.order and isAlive() then
				task.wait(POST_TRADE_COOLDOWN)
			end
		end
	end)
	return orderState
end

-- ── Auto Order dari Bot Toko (LinzzService) ──────────────────────
local AUTO_POLL_INTERVAL = 5       -- detik, cek order baru ke bot toko
local AUTO_INVENTORY_INTERVAL = 30 -- detik, lapor stok (wajib < 60 detik)
local AUTO_BUYER_WAIT = 180        -- detik, nunggu buyer masuk server
local TP_PRODUCT_NAMES = { timepoints = true, timepoint = true, tp = true, points = true }
local CHOCO_PRODUCT_NAMES = { chocolate = true, choco = true, choc = true }

local function autoSetStatus(text, kind)
	App.autoStatusText = tostring(text or "")
	App.autoStatusKind = kind or "idle"
	if UI.autoStatusLbl then
		local P = pal()
		UI.autoStatusLbl.Text = App.autoStatusText
		if App.autoStatusKind == "error" then
			UI.autoStatusLbl.TextColor3 = P.statusError
		elseif App.autoStatusKind == "warn" then
			UI.autoStatusLbl.TextColor3 = P.statusWarn
		elseif App.autoStatusKind == "done" then
			UI.autoStatusLbl.TextColor3 = P.statusDone
		elseif App.autoStatusKind == "active" then
			UI.autoStatusLbl.TextColor3 = P.statusActive
		else
			UI.autoStatusLbl.TextColor3 = P.textMuted
		end
	end
end

collectInventoryItems = function()
	local counts = {}
	local order = {}
	local function add(name, count)
		name = trimStr(name)
		if name ~= "" and count and count > 0 then
			local low = string.lower(name)
			if not counts[low] then
				counts[low] = { name = name, count = 0 }
				table.insert(order, low)
			end
			counts[low].count = counts[low].count + count
		end
	end

	add("TimePoints", getAttrNum("TimePoints"))
	add("Chocolate", getAttrNum("Chocolate"))

	local seen = {}
	local function scan(root)
		if not root then return end
		for _, item in ipairs(root:GetChildren()) do
			if isFruitTool(item) then
				local key = getFruitKey(item)
				if not seen[key] then
					seen[key] = true
					local _, mutLabel = getFruitMutInfo(item)
					local fruitName = tostring(item.Name or "")
					add(mutLabel, 1)
					if trimLower(fruitName) ~= trimLower(mutLabel) then
						add(fruitName, 1)
					end
					local giantPct = getFruitGiantPercent(item)
					if giantPct and giantPct >= 1000 then
						add("Giant 1000%", 1)
					end
				end
			end
		end
	end
	scan(LocalPlayer:FindFirstChild("Backpack"))
	scan(LocalPlayer.Character)

	-- Pet hanya bisa ditrade dari Backpack, bukan dari PenPets.
	local petSeen = {}
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			local petName = getPetName(item)
			if petName then
				local key = getFruitKey(item)
				if not petSeen[key] then
					petSeen[key] = true
					add(petName, 1)
				end
			end
		end
	end

	local items = {}
	for _, low in ipairs(order) do
		local e = counts[low]
		if e and e.count > 0 then
			items[#items + 1] = { name = e.name, count = e.count }
		end
	end
	return items
end

local function isGiant1000ProductName(raw)
	local key = compactProductKey(raw)
	return key == "giant1000" or key == "giant1000pct" or key == "giant1000percent"
end

local function parseOrderItems(items)
	if type(items) ~= "table" then
		return nil, nil, nil, nil, "Format item order tidak valid", nil
	end
	local tp, choc, specs, petSpecs, buckets = 0, 0, {}, {}, {}
	for _, it in ipairs(items) do
		if type(it) == "table" then
			local name = trimStr(it.name or it.product or "")
			local source = trimStr(it.source or "")
			local matchName = source ~= "" and source or name
			local count = math.floor(tonumber(it.count or it.qty or 0) or 0)
			if name ~= "" and count > 0 then
				local low = trimLower(matchName)
				local compactLow = string.gsub(low, "[%s_%-]", "")
				if TP_PRODUCT_NAMES[low] or TP_PRODUCT_NAMES[compactLow] then
					tp = tp + count
					buckets[#buckets + 1] = { name = name, kind = "tp", count = count, delivered = 0 }
				elseif CHOCO_PRODUCT_NAMES[low] or CHOCO_PRODUCT_NAMES[compactLow] then
					choc = choc + count
					buckets[#buckets + 1] = { name = name, kind = "choc", count = count, delivered = 0 }
				elseif isGiant1000ProductName(matchName) then
					specs[#specs + 1] = { name = name, count = count, giantOnly = true }
					buckets[#buckets + 1] = { name = name, kind = "fruit", count = count, delivered = 0 }
				else
					local petName = getPetCanonicalName(matchName)
					if petName then
						petSpecs[#petSpecs + 1] = { name = petName, count = count }
						buckets[#buckets + 1] = { name = name, kind = "pet", count = count, delivered = 0 }
					else
						specs[#specs + 1] = { name = matchName, count = count }
						buckets[#buckets + 1] = { name = name, kind = "fruit", count = count, delivered = 0 }
					end
				end
			end
		end
	end
	if tp <= 0 and choc <= 0 and #specs == 0 and #petSpecs == 0 then
		return nil, nil, nil, nil, "Order tidak berisi item", nil
	end
	return tp, choc, specs, petSpecs, nil, buckets
end
local function splitFruitSpec(raw)
	local s = trimStr(raw)
	local sepPos = string.find(s, "|", 1, true)
	if not sepPos then sepPos = string.find(s, ":", 1, true) end
	if sepPos then
		return trimStr(s:sub(1, sepPos - 1)), trimStr(s:sub(sepPos + 1))
	end
	return s, nil
end

local function collectFruitsForOrder(specs)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	local pool = {}
	local seen = {}
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isFruitTool(item) then
				local key = getFruitKey(item)
				if not seen[key] then
					seen[key] = true
					local mutKey, mutLabel = getFruitMutInfo(item)
					pool[#pool + 1] = {
						key = key,
						nameLow = trimLower(item.Name),
						mutKeyLow = trimLower(mutKey),
						mutLabelLow = trimLower(mutLabel),
						mutKey = mutKey,
						mutLabel = mutLabel,
						giantPct = getFruitGiantPercent(item) or 0,
					}
				end
			end
		end
	end
	table.sort(pool, function(a, b)
		if a.nameLow ~= b.nameLow then return a.nameLow < b.nameLow end
		if a.mutKeyLow ~= b.mutKeyLow then return a.mutKeyLow < b.mutKeyLow end
		return a.key < b.key
	end)

	local used = {}
	local queue, keyToMutKey, keyToMutLabel = {}, {}, {}
	local function matches(entry, fruitNeed, mutNeed)
		local fruitLow = trimLower(fruitNeed)
		local mutLow = trimLower(mutNeed)
		if mutNeed ~= nil and mutNeed ~= "" then
			local nameOk = (fruitLow == "" or fruitLow == "*" or entry.nameLow == fruitLow)
			local mutOk = (mutLow == "*" or entry.mutKeyLow == mutLow or entry.mutLabelLow == mutLow)
			return nameOk and mutOk
		end
		return entry.nameLow == fruitLow or entry.mutKeyLow == fruitLow or entry.mutLabelLow == fruitLow
	end

	for _, spec in ipairs(specs) do
		local fruitNeed, mutNeed = nil, nil
		if not spec.giantOnly then
			fruitNeed, mutNeed = splitFruitSpec(spec.name)
		end
		local found = 0
		for _, entry in ipairs(pool) do
			if found >= spec.count then break end
			local ok = false
			if spec.giantOnly then
				ok = entry.giantPct >= 1000
			else
				ok = matches(entry, fruitNeed, mutNeed)
			end
			if not used[entry.key] and ok then
				used[entry.key] = true
				found = found + 1
				queue[#queue + 1] = entry.key
				keyToMutKey[entry.key] = entry.mutKey
				keyToMutLabel[entry.key] = entry.mutLabel
			end
		end
		if found < spec.count then
			return nil, nil, nil, string.format("Stok %s kurang (%d < %d)", tostring(spec.name), found, spec.count)
		end
	end
	return queue, keyToMutKey, keyToMutLabel, nil
end

local function collectPetsForOrder(petSpecs)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	local pool = {}
	local seen = {}
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isNonFruitTool(item) then
				local key = getFruitKey(item)
				if not seen[key] then
					seen[key] = true
					pool[#pool + 1] = { key = key, name = tostring(item.Name or ""), item = item }
				end
			end
		end
	end
	table.sort(pool, function(a, b)
		if a.name ~= b.name then return a.name < b.name end
		return a.key < b.key
	end)
	local used = {}
	local queue, keyToPetName = {}, {}
	for _, spec in ipairs(petSpecs) do
		local found = 0
		for _, entry in ipairs(pool) do
			if found >= spec.count then break end
			if not used[entry.key] and petMatchesSpec(entry.item, spec.name) then
				used[entry.key] = true
				found = found + 1
				queue[#queue + 1] = entry.key
				keyToPetName[entry.key] = spec.name
			end
		end
		if found < spec.count then
			logBackpackPets("order-shortage")
			return nil, nil, string.format("Stok %s kurang (%d < %d)", tostring(spec.name), found, spec.count)
		end
	end
	return queue, keyToPetName, nil
end

local function startAutoOrder(order, buyer)
	local tp, choc, specs, petSpecs, err, buckets = parseOrderItems(order.items)
	if err then return nil, err end
	local curTP = getAttrNum("TimePoints")
	local curChoc = getAttrNum("Chocolate")
	if tp > curTP then
		return nil, string.format("Stok TP kurang (%s < %s)", formatInt(curTP), formatInt(tp))
	end
	if choc > curChoc then
		return nil, string.format("Stok Choc kurang (%s < %s)", formatInt(curChoc), formatInt(choc))
	end
	local fruitQueue, keyToMutKey, keyToMutLabel = {}, {}, {}
	if #specs > 0 then
		local q, kMut, kLbl, ferr = collectFruitsForOrder(specs)
		if not q then return nil, ferr end
		fruitQueue, keyToMutKey, keyToMutLabel = q, kMut, kLbl
	end
	local petQueue, keyToPetName = {}, {}
	if #petSpecs > 0 then
		local specText = {}
		for _, sp in ipairs(petSpecs) do
			specText[#specText + 1] = tostring(sp.name) .. " x" .. tostring(sp.count)
		end
		warn("[BuyerTrade][PET] Order minta: " .. table.concat(specText, ", "))
		logBackpackPets("order-start")
		local q, kName, perr = collectPetsForOrder(petSpecs)
		if not q then return nil, perr end
		petQueue, keyToPetName = q, kName
	end
	local state = startOrder({
		buyer = buyer,
		code = order.code,
		buckets = buckets,
		tp = tp,
		choc = choc,
		fruitQueue = fruitQueue,
		keyToMutKey = keyToMutKey,
		keyToMutLabel = keyToMutLabel,
		petQueue = petQueue,
		keyToPetName = keyToPetName,
	})
	return state, nil
end

local function watchAutoOrder(order, state)
	local code = tostring(order.code)
	while isAlive() and (App.running or App.inTrade or App.verifying) do
		if Service then
			Service.track({
				Status = "trading " .. code,
				Progress = string.format("%s/%s TP | %s/%s Ch | %d/%d Fr | %d/%d Pet",
					formatInt(state.deliveredTP), formatInt(state.targetTP),
					formatInt(state.deliveredChoc), formatInt(state.targetChoc),
					state.deliveredFruits, state.targetFruits,
					state.deliveredPets or 0, state.targetPets or 0),
			})
		end
		task.wait(2)
	end
	if not isAlive() then return end
	local deliveredEnough = state.deliveredTP >= state.targetTP
		and state.deliveredChoc >= state.targetChoc
		and state.deliveredFruits >= state.targetFruits
		and (state.deliveredPets or 0) >= (state.targetPets or 0)
	if deliveredEnough then
		-- Lapor progres + inventory terbaru; server memutuskan selesai penuh atau lanjut akun lain.
		local items = getOrderProgressItems(state)
		local inv = collectInventoryItems and collectInventoryItems() or nil
		local res = Service and Service.done(code, items, inv)
		if res and res.complete == false then
			local sisa = tonumber(res.remaining) or 0
			autoSetStatus(string.format("Bagian %s selesai, sisa %s item menunggu akun lain", code, tostring(sisa)), "done")
		elseif res then
			autoSetStatus("Selesai " .. code, "done")
		else
			autoSetStatus("Gagal lapor selesai " .. code .. " - akan lanjut otomatis", "warn")
		end
	else
		local reason = tostring(App.statusText or "trade gagal")
		-- Error ambigu (item mungkin sudah sebagian terkirim) jangan di-retry otomatis agar tidak dobel.
		local fatal = (App.statusKind == "error") and (string.find(reason, "Cek manual", 1, true) ~= nil)
		local res = Service and Service.fail(code, reason, fatal)
		if res and res.retry then
			autoSetStatus(string.format("Gagal %s: %s - retry otomatis %s/%s", code, reason,
				tostring(res.attempts or "?"), tostring(res.max or "?")), "warn")
		elseif res and res.problem then
			autoSetStatus("Gagal " .. code .. ": " .. reason .. " (perlu admin)", "error")
		else
			autoSetStatus("Gagal " .. code .. ": " .. reason, "error")
		end
	end
	if Service then Service.track({ Status = "idle" }) end
end

local autoWatchActive = false
local autoStatusState, autoStatusAt, autoStatusCode = "", -999, nil
local function reportAutoStatus(code, state, note, force)
	if not Service or not code or tostring(code) == "" then return end
	local now = os.clock()
	local c = tostring(code)
	if not force and c == autoStatusCode and state == autoStatusState and (now - autoStatusAt) < 8 then
		return
	end
	autoStatusCode, autoStatusState, autoStatusAt = c, state, now
	task.spawn(function()
		Service.status(c, state, note or "")
	end)
end

task.spawn(function()
	local lastInvAt = -999
	local lastPollAt = -999
	local pending = nil
	while isAlive() do
		local now = os.clock()
		if not Config.autoOrder then
			if pending then
				Service.fail(tostring(pending.order.code), "auto order dimatikan di akun ini")
				pending = nil
			end
			autoSetStatus("Auto order mati", "idle")
		elseif storeConfigError() then
			pending = nil
			autoSetStatus(storeConfigError(), "error")
		else
			if (now - lastInvAt) >= AUTO_INVENTORY_INTERVAL then
				lastInvAt = now
				task.spawn(function()
					Service.inventory(collectInventoryItems())
				end)
			end

			if pending then
				local ord = pending.order
				local code = tostring(ord.code)
				-- Sinkronkan username penerima kalau admin menggantinya dari website.
				if (now - (pending.infoAt or -999)) >= 3 then
					pending.infoAt = now
					local info = Service.orderInfo(code)
					if info and info.roblox and tostring(info.roblox) ~= tostring(ord.roblox) then
						ord.roblox = tostring(info.roblox)
						pending.startedAt = os.clock()
						autoSetStatus("Username buyer diganti ke " .. tostring(ord.roblox) .. ", menunggu join...", "warn")
					end
				end
				local buyer = resolvePlayer(ord.roblox)
				if buyer and buyer == LocalPlayer then
					Service.fail(code, "buyer adalah akun bot sendiri", true)
					autoSetStatus("Gagal: buyer akun sendiri", "error")
					pending = nil
				elseif buyer and buyer.Parent then
					reportAutoStatus(code, "trading", "Buyer sudah di server, mulai trade", true)
					local state, err = startAutoOrder(ord, buyer)
					pending = nil
					if state then
						autoWatchActive = true
						autoSetStatus("Trading " .. code .. " ke " .. buyer.Name, "active")
						task.spawn(function()
							watchAutoOrder(ord, state)
							autoWatchActive = false
						end)
					else
						Service.fail(code, tostring(err))
						autoSetStatus("Gagal " .. code .. ": " .. tostring(err), "error")
					end
				else
					-- Buyer belum ada di server: cek berkala apakah ada order lain yang buyernya sudah join.
					local switched = false
					if (now - (pending.rerouteAt or -999)) >= AUTO_POLL_INTERVAL then
						pending.rerouteAt = now
						local nextOrd, okCall = Service.getOrder(code)
						if okCall and nextOrd and tostring(nextOrd.code) ~= code then
							pending.order = nextOrd
							pending.startedAt = os.clock()
							pending.infoAt = -999
							pending.rerouteAt = -999
							switched = true
							autoSetStatus("Pindah ke order " .. tostring(nextOrd.code) .. " (buyer sudah di server)", "active")
							reportAutoStatus(nextOrd.code, "queued", "Dialihkan, buyer sudah di server", true)
						elseif okCall and nextOrd then
							if nextOrd.roblox and tostring(nextOrd.roblox) ~= tostring(ord.roblox) then
								ord.roblox = tostring(nextOrd.roblox)
								pending.startedAt = os.clock()
								autoSetStatus("Username buyer diganti ke " .. tostring(ord.roblox) .. ", menunggu join...", "warn")
							end
						elseif okCall then
							-- Backend bilang order ini sudah tidak dipegang lagi; cek dulu sebelum lepas pending.
							local info, okInfo = Service.orderInfo(code)
							if okInfo and not info then
								pending = nil
								lastPollAt = -999
								switched = true
								autoSetStatus("Order " .. code .. " dilepas, cari order baru...", "idle")
							end
						end
					end
					if not switched then
						if (now - pending.startedAt) >= AUTO_BUYER_WAIT then
							Service.fail(code, "buyer tidak ada di server: " .. tostring(ord.roblox))
							autoSetStatus("Buyer " .. tostring(ord.roblox) .. " tidak masuk server", "error")
							pending = nil
						else
							local sisa = math.max(0, math.ceil(AUTO_BUYER_WAIT - (now - pending.startedAt)))
							local note = string.format("Menunggu buyer %s join (%ds)", tostring(ord.roblox), sisa)
							reportAutoStatus(code, "waiting_buyer", note)
							autoSetStatus(note, "warn")
						end
					end
				end
			elseif not autoWatchActive and not App.running and not App.inTrade and not App.verifying then
				if (now - lastPollAt) >= AUTO_POLL_INTERVAL then
					lastPollAt = now
					local order = Service.getOrder()
					if type(order) == "table" and order.code ~= nil then
						pending = { order = order, startedAt = os.clock() }
						reportAutoStatus(order.code, "queued", "Order diambil, menunggu cek buyer", true)
						autoSetStatus("Order masuk: " .. tostring(order.code), "active")
					else
						autoSetStatus("Menunggu order...", "idle")
					end
				end
			elseif App.running and not autoWatchActive then
				autoSetStatus("Manual trade berjalan...", "active")
			end
		end
		task.wait(1)
	end
end)

-- ── GUI Builder (Glassmorphism White/Dark + 3 Tabs) ──────────────
local createGui

local function makeSectionLabel(parent, txt, yPos, w)
	local P = pal()
	local l = Instance.new("TextLabel")
	l.Size = UDim2.new(w or 0.7, 0, 0, 14)
	l.Position = UDim2.fromOffset(2, yPos)
	l.BackgroundTransparency = 1
	l.Font = Enum.Font.GothamBold
	l.Text = txt
	l.TextColor3 = P.textMuted
	l.TextSize = 9
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.ZIndex = 3
	l.Parent = parent
	return l
end

local function makeGlassCard(parent, yPos, height)
	local P = pal()
	local card = Instance.new("Frame")
	card.Size = UDim2.new(1, 0, 0, height)
	card.Position = UDim2.fromOffset(0, yPos)
	card.BackgroundColor3 = P.cardBg
	card.BackgroundTransparency = P.cardTrans
	card.BorderSizePixel = 0
	card.ZIndex = 2
	card.Parent = parent
	makeCorner(card, 8)
	local st = Instance.new("UIStroke", card)
	st.Color = P.cardStroke
	st.Thickness = 0.9
	return card
end

local function buildTradeTab(parent)
	local P = pal()

	makeSectionLabel(parent, "PLAYER DI SERVER", 0, 0.65)
	local playerCountLbl = Instance.new("TextLabel")
	playerCountLbl.Size = UDim2.new(0.35, -2, 0, 14)
	playerCountLbl.Position = UDim2.new(0.65, 0, 0, 0)
	playerCountLbl.BackgroundTransparency = 1
	playerCountLbl.Font = Enum.Font.GothamBold
	playerCountLbl.Text = "0 player"
	playerCountLbl.TextColor3 = P.textMuted
	playerCountLbl.TextSize = 9
	playerCountLbl.TextXAlignment = Enum.TextXAlignment.Right
	playerCountLbl.ZIndex = 3
	playerCountLbl.Parent = parent
	UI.playerCountLbl = playerCountLbl

	local pCard = makeGlassCard(parent, 15, 62)
	local playerScroll = Instance.new("ScrollingFrame")
	playerScroll.Size = UDim2.new(1, -6, 1, -6)
	playerScroll.Position = UDim2.fromOffset(3, 3)
	playerScroll.BackgroundTransparency = 1
	playerScroll.BorderSizePixel = 0
	playerScroll.ScrollBarThickness = 3
	playerScroll.ScrollBarImageColor3 = P.scrollBar
	playerScroll.CanvasSize = UDim2.fromOffset(0, 0)
	playerScroll.ZIndex = 3
	playerScroll.Parent = pCard
	UI.playerScroll = playerScroll

	makeSectionLabel(parent, "ITEM & JUMLAH", 82, 1.0)

	local function makeCurrencyRow(yPos, titleTxt, placeholder, curText, onToggle, onMax)
		local row = makeGlassCard(parent, yPos, 32)
		local chk = Instance.new("TextButton")
		chk.Size = UDim2.fromOffset(22, 22)
		chk.Position = UDim2.new(0, 5, 0.5, -11)
		chk.ZIndex = 4
		makeCorner(chk, 6)
		styleGlassButton(chk, "neutral", "", 11)
		chk.Parent = row
		chk.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ubah item", "warn")
				return
			end
			onToggle()
			updatePreviewAndControls()
		end)

		local tLbl = Instance.new("TextLabel")
		tLbl.Size = UDim2.fromOffset(92, 14)
		tLbl.Position = UDim2.fromOffset(32, 3)
		tLbl.BackgroundTransparency = 1
		tLbl.Font = Enum.Font.GothamBold
		tLbl.Text = titleTxt
		tLbl.TextColor3 = P.textMain
		tLbl.TextSize = 10
		tLbl.TextXAlignment = Enum.TextXAlignment.Left
		tLbl.ZIndex = 3
		tLbl.Parent = row

		local sLbl = Instance.new("TextLabel")
		sLbl.Size = UDim2.fromOffset(98, 12)
		sLbl.Position = UDim2.fromOffset(32, 17)
		sLbl.BackgroundTransparency = 1
		sLbl.Font = Enum.Font.GothamMedium
		sLbl.Text = "Stok: 0"
		sLbl.TextColor3 = P.textMuted
		sLbl.TextSize = 9
		sLbl.TextXAlignment = Enum.TextXAlignment.Left
		sLbl.TextTruncate = Enum.TextTruncate.AtEnd
		sLbl.ZIndex = 3
		sLbl.Parent = row

		local box = Instance.new("TextBox")
		box.Size = UDim2.new(1, -176, 0, 22)
		box.Position = UDim2.new(0, 130, 0.5, -11)
		box.BackgroundColor3 = P.inputBg
		box.BackgroundTransparency = 0.08
		box.BorderSizePixel = 0
		box.Font = Enum.Font.GothamBold
		box.PlaceholderText = placeholder
		box.PlaceholderColor3 = P.textHint
		box.Text = curText or ""
		box.TextColor3 = P.textMain
		box.TextSize = 10
		box.ClearTextOnFocus = false
		box.ZIndex = 3
		box.Parent = row
		makeCorner(box, 6)
		local bs = Instance.new("UIStroke", box)
		bs.Color = P.inputStroke
		bs.Thickness = 0.9

		local maxBtn = Instance.new("TextButton")
		maxBtn.Size = UDim2.fromOffset(36, 22)
		maxBtn.Position = UDim2.new(1, -41, 0.5, -11)
		maxBtn.ZIndex = 4
		makeCorner(maxBtn, 6)
		styleGlassButton(maxBtn, "blueSoft", "MAX", 9)
		maxBtn.Parent = row
		maxBtn.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ubah jumlah", "warn")
				return
			end
			onMax(box)
			updatePreviewAndControls()
		end)

		return chk, sLbl, box
	end

	local tpCheck, tpStockLbl, tpBox = makeCurrencyRow(97, "TimePoints", "Jumlah TP", App.tpText, function()
		App.useTP = not App.useTP
	end, function(box)
		refreshData()
		App.useTP = App.scan.tp > 0
		App.tpText = tostring(App.scan.tp)
		box.Text = App.tpText
	end)
	UI.tpCheck, UI.tpStockLbl, UI.tpBox = tpCheck, tpStockLbl, tpBox

	local chocCheck, chocStockLbl, chocBox = makeCurrencyRow(133, "Chocolate", "Jumlah Choc", App.chocText, function()
		App.useChoc = not App.useChoc
	end, function(box)
		refreshData()
		App.useChoc = App.scan.choc > 0
		App.chocText = tostring(App.scan.choc)
		box.Text = App.chocText
	end)
	UI.chocCheck, UI.chocStockLbl, UI.chocBox = chocCheck, chocStockLbl, chocBox

	tpBox:GetPropertyChangedSignal("Text"):Connect(function()
		if App.running then return end
		App.tpText = tpBox.Text
		local n, ok = parseExactInteger(tpBox.Text)
		if ok and n and n > 0 then App.useTP = true elseif trimStr(tpBox.Text) == "" then App.useTP = false end
		updatePreviewAndControls()
	end)
	chocBox:GetPropertyChangedSignal("Text"):Connect(function()
		if App.running then return end
		App.chocText = chocBox.Text
		local n, ok = parseExactInteger(chocBox.Text)
		if ok and n and n > 0 then App.useChoc = true elseif trimStr(chocBox.Text) == "" then App.useChoc = false end
		updatePreviewAndControls()
	end)

	-- Section Mutation + Giant Filter + Multi-Qty
	makeSectionLabel(parent, "MUTATION (MULTI + QTY)", 172, 0.56)

	local allMutBtn = Instance.new("TextButton")
	allMutBtn.Size = UDim2.fromOffset(36, 16)
	allMutBtn.Position = UDim2.new(1, -68, 0, 170)
	allMutBtn.ZIndex = 4
	makeCorner(allMutBtn, 5)
	styleGlassButton(allMutBtn, "blueSoft", "ALL", 9)
	allMutBtn.Parent = parent
	allMutBtn.MouseButton1Click:Connect(function()
		if App.running then return end
		for _, e in ipairs(App.scan.mutList) do
			App.selectedMuts[e.key] = true
			App.mutQtyText[e.key] = tostring(e.count)
		end
		App.scan.equippedCount = getEquippedMatchingCount()
		rebuildMutationListUI()
		updatePreviewAndControls()
	end)

	local clrMutBtn = Instance.new("TextButton")
	clrMutBtn.Size = UDim2.fromOffset(26, 16)
	clrMutBtn.Position = UDim2.new(1, -28, 0, 170)
	clrMutBtn.ZIndex = 4
	makeCorner(clrMutBtn, 5)
	styleGlassButton(clrMutBtn, "neutral", "0", 9)
	clrMutBtn.Parent = parent
	clrMutBtn.MouseButton1Click:Connect(function()
		if App.running then return end
		App.selectedMuts = {}
		App.mutQtyText = {}
		App.scan.equippedCount = getEquippedMatchingCount()
		rebuildMutationListUI()
		updatePreviewAndControls()
	end)

	-- Giant filter row
	local giantRow = makeGlassCard(parent, 189, 24)
	local giantToggleBtn = Instance.new("TextButton")
	giantToggleBtn.Size = UDim2.new(0.46, -4, 0, 18)
	giantToggleBtn.Position = UDim2.new(0, 3, 0.5, -9)
	giantToggleBtn.ZIndex = 4
	makeCorner(giantToggleBtn, 5)
	styleGlassButton(giantToggleBtn, App.giantOnly and "blue" or "neutral", "GIANT: OFF", 9)
	giantToggleBtn.Parent = giantRow
	UI.giantToggleBtn = giantToggleBtn

	local gLbl = Instance.new("TextLabel")
	gLbl.Size = UDim2.fromOffset(42, 18)
	gLbl.Position = UDim2.new(0.48, 2, 0.5, -9)
	gLbl.BackgroundTransparency = 1
	gLbl.Font = Enum.Font.GothamMedium
	gLbl.Text = "Min %:"
	gLbl.TextColor3 = P.textMuted
	gLbl.TextSize = 9
	gLbl.TextXAlignment = Enum.TextXAlignment.Right
	gLbl.ZIndex = 3
	gLbl.Parent = giantRow

	local giantMinBox = Instance.new("TextBox")
	giantMinBox.Size = UDim2.new(0.52, -52, 0, 18)
	giantMinBox.Position = UDim2.new(0.48, 48, 0.5, -9)
	giantMinBox.BackgroundColor3 = P.inputBg
	giantMinBox.BackgroundTransparency = 0.08
	giantMinBox.BorderSizePixel = 0
	giantMinBox.Font = Enum.Font.GothamBold
	giantMinBox.PlaceholderText = "0 = semua"
	giantMinBox.PlaceholderColor3 = P.textHint
	giantMinBox.Text = App.giantMinText
	giantMinBox.TextColor3 = P.textMain
	giantMinBox.TextSize = 9
	giantMinBox.ClearTextOnFocus = false
	giantMinBox.ZIndex = 3
	giantMinBox.Parent = giantRow
	makeCorner(giantMinBox, 5)
	local gms = Instance.new("UIStroke", giantMinBox)
	gms.Color = P.inputStroke
	gms.Thickness = 0.8
	UI.giantMinBox = giantMinBox

	giantToggleBtn.MouseButton1Click:Connect(function()
		if App.running then return end
		App.giantOnly = not App.giantOnly
		refreshData()
		rebuildMutationListUI()
		updatePreviewAndControls()
	end)
	giantMinBox:GetPropertyChangedSignal("Text"):Connect(function()
		if App.running then return end
		App.giantMinText = giantMinBox.Text
		if App.giantOnly then
			refreshData()
			rebuildMutationListUI()
		end
		updatePreviewAndControls()
	end)

	-- Mutation scroll card
	local mCard = makeGlassCard(parent, 217, 94)
	local mutScroll = Instance.new("ScrollingFrame")
	mutScroll.Size = UDim2.new(1, -6, 1, -6)
	mutScroll.Position = UDim2.fromOffset(3, 3)
	mutScroll.BackgroundTransparency = 1
	mutScroll.BorderSizePixel = 0
	mutScroll.ScrollBarThickness = 3
	mutScroll.ScrollBarImageColor3 = P.scrollBar
	mutScroll.CanvasSize = UDim2.fromOffset(0, 0)
	mutScroll.ZIndex = 3
	mutScroll.Parent = mCard
	UI.mutScroll = mutScroll

	-- Summary / Fruit count
	local fruitSummaryLbl = Instance.new("TextLabel")
	fruitSummaryLbl.Size = UDim2.new(1, -4, 0, 14)
	fruitSummaryLbl.Position = UDim2.fromOffset(2, 314)
	fruitSummaryLbl.BackgroundTransparency = 1
	fruitSummaryLbl.Font = Enum.Font.GothamMedium
	fruitSummaryLbl.Text = "Dipilih: 0 Fr"
	fruitSummaryLbl.TextColor3 = P.textMuted
	fruitSummaryLbl.TextSize = 9
	fruitSummaryLbl.TextXAlignment = Enum.TextXAlignment.Left
	fruitSummaryLbl.TextTruncate = Enum.TextTruncate.AtEnd
	fruitSummaryLbl.ZIndex = 3
	fruitSummaryLbl.Parent = parent
	UI.fruitSummaryLbl = fruitSummaryLbl

	-- Plan & Status box
	local infoBox = makeGlassCard(parent, 330, 38)
	local previewLbl = Instance.new("TextLabel")
	previewLbl.Size = UDim2.new(1, -12, 0, 16)
	previewLbl.Position = UDim2.fromOffset(6, 3)
	previewLbl.BackgroundTransparency = 1
	previewLbl.Font = Enum.Font.GothamBold
	previewLbl.Text = "Plan: belum diisi"
	previewLbl.TextColor3 = P.textMuted
	previewLbl.TextSize = 9
	previewLbl.TextXAlignment = Enum.TextXAlignment.Left
	previewLbl.TextTruncate = Enum.TextTruncate.AtEnd
	previewLbl.ZIndex = 3
	previewLbl.Parent = infoBox
	UI.previewLbl = previewLbl

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -12, 0, 16)
	statusLbl.Position = UDim2.fromOffset(6, 19)
	statusLbl.BackgroundTransparency = 1
	statusLbl.Font = Enum.Font.GothamMedium
	statusLbl.Text = App.statusText
	statusLbl.TextColor3 = P.statusIdle
	statusLbl.TextSize = 10
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statusLbl.ZIndex = 3
	statusLbl.Parent = infoBox
	UI.statusLbl = statusLbl

	-- Action buttons: REFRESH | CLEAR | START TRADE
	local refreshBtn = Instance.new("TextButton")
	refreshBtn.Size = UDim2.new(0.28, -3, 0, 30)
	refreshBtn.Position = UDim2.fromOffset(0, 374)
	refreshBtn.ZIndex = 4
	makeCorner(refreshBtn, 8)
	styleGlassButton(refreshBtn, "blueSoft", "REFRESH", 9)
	refreshBtn.Parent = parent
	refreshBtn.MouseButton1Click:Connect(function()
		fullRefreshUI(true)
	end)

	local clearBtn = Instance.new("TextButton")
	clearBtn.Size = UDim2.new(0.24, -3, 0, 30)
	clearBtn.Position = UDim2.new(0.28, 1, 0, 374)
	clearBtn.ZIndex = 4
	makeCorner(clearBtn, 8)
	styleGlassButton(clearBtn, "neutral", "CLEAR", 9)
	clearBtn.Parent = parent
	clearBtn.MouseButton1Click:Connect(function()
		clearTradeSelections()
	end)

	local startBtn = Instance.new("TextButton")
	startBtn.Size = UDim2.new(0.48, -2, 0, 30)
	startBtn.Position = UDim2.new(0.52, 2, 0, 374)
	startBtn.ZIndex = 4
	makeCorner(startBtn, 8)
	styleGlassButton(startBtn, "blue", "START TRADE", 10)
	startBtn.Parent = parent
	UI.startBtn = startBtn
	startBtn.MouseButton1Click:Connect(function()
		if App.running then
			stopOrder("Dihentikan manual oleh user", "warn")
		else
			startOrder()
		end
	end)
end

local function buildWebhookTab(parent)
	local P = pal()

	makeSectionLabel(parent, "PENGATURAN DISCORD WEBHOOK (#FF7F00)", 2, 1.0)
	local card = makeGlassCard(parent, 18, 224)

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(0.48, -8, 0, 26)
	toggleBtn.Position = UDim2.fromOffset(8, 10)
	toggleBtn.ZIndex = 4
	makeCorner(toggleBtn, 7)
	styleGlassButton(toggleBtn, Config.webhookEnabled and "orange" or "neutral", Config.webhookEnabled and "WEBHOOK: ON" or "WEBHOOK: OFF", 9)
	toggleBtn.Parent = card

	local modeBtn = Instance.new("TextButton")
	modeBtn.Size = UDim2.new(0.52, -10, 0, 26)
	modeBtn.Position = UDim2.new(0.48, 2, 0, 10)
	modeBtn.ZIndex = 4
	makeCorner(modeBtn, 7)
	styleGlassButton(modeBtn, "blueSoft", Config.webhookMode == "batch" and "MODE: PER BATCH" or "MODE: SELESAI", 9)
	modeBtn.Parent = card

	local aLbl = Instance.new("TextLabel")
	aLbl.Size = UDim2.new(1, -16, 0, 14)
	aLbl.Position = UDim2.fromOffset(8, 44)
	aLbl.BackgroundTransparency = 1
	aLbl.Font = Enum.Font.GothamBold
	aLbl.Text = "Label Akun (opsional)"
	aLbl.TextColor3 = P.textMuted
	aLbl.TextSize = 9
	aLbl.TextXAlignment = Enum.TextXAlignment.Left
	aLbl.ZIndex = 3
	aLbl.Parent = card

	local acctBox = Instance.new("TextBox")
	acctBox.Size = UDim2.new(1, -16, 0, 26)
	acctBox.Position = UDim2.fromOffset(8, 60)
	acctBox.BackgroundColor3 = P.inputBg
	acctBox.BackgroundTransparency = 0.08
	acctBox.BorderSizePixel = 0
	acctBox.Font = Enum.Font.GothamMedium
	acctBox.PlaceholderText = "Default: " .. LocalPlayer.Name
	acctBox.PlaceholderColor3 = P.textHint
	acctBox.Text = Config.accountLabel
	acctBox.TextColor3 = P.textMain
	acctBox.TextSize = 10
	acctBox.ClearTextOnFocus = false
	acctBox.ZIndex = 3
	acctBox.Parent = card
	makeCorner(acctBox, 6)
	local as = Instance.new("UIStroke", acctBox)
	as.Color = P.inputStroke
	as.Thickness = 0.9

	local uLbl = Instance.new("TextLabel")
	uLbl.Size = UDim2.new(1, -16, 0, 14)
	uLbl.Position = UDim2.fromOffset(8, 94)
	uLbl.BackgroundTransparency = 1
	uLbl.Font = Enum.Font.GothamBold
	uLbl.Text = "Discord Webhook URL"
	uLbl.TextColor3 = P.textMuted
	uLbl.TextSize = 9
	uLbl.TextXAlignment = Enum.TextXAlignment.Left
	uLbl.ZIndex = 3
	uLbl.Parent = card

	local urlBox = Instance.new("TextBox")
	urlBox.Size = UDim2.new(1, -16, 0, 44)
	urlBox.Position = UDim2.fromOffset(8, 110)
	urlBox.BackgroundColor3 = P.inputBg
	urlBox.BackgroundTransparency = 0.08
	urlBox.BorderSizePixel = 0
	urlBox.Font = Enum.Font.Gotham
	urlBox.PlaceholderText = "https://discord.com/api/webhooks/..."
	urlBox.PlaceholderColor3 = P.textHint
	urlBox.Text = Config.webhookUrl
	urlBox.TextColor3 = P.textMain
	urlBox.TextSize = 9
	urlBox.TextWrapped = true
	urlBox.ClearTextOnFocus = false
	urlBox.TextXAlignment = Enum.TextXAlignment.Left
	urlBox.TextYAlignment = Enum.TextYAlignment.Top
	urlBox.ZIndex = 3
	urlBox.Parent = card
	makeCorner(urlBox, 6)
	local us = Instance.new("UIStroke", urlBox)
	us.Color = P.inputStroke
	us.Thickness = 0.9

	local saveBtn = Instance.new("TextButton")
	saveBtn.Size = UDim2.new(0.36, -6, 0, 28)
	saveBtn.Position = UDim2.fromOffset(8, 164)
	saveBtn.ZIndex = 4
	makeCorner(saveBtn, 7)
	styleGlassButton(saveBtn, "blue", "SAVE", 10)
	saveBtn.Parent = card

	local testBtn = Instance.new("TextButton")
	testBtn.Size = UDim2.new(0.36, -6, 0, 28)
	testBtn.Position = UDim2.new(0.36, 4, 0, 164)
	testBtn.ZIndex = 4
	makeCorner(testBtn, 7)
	styleGlassButton(testBtn, "orange", "TEST", 10)
	testBtn.Parent = card

	local clrUrlBtn = Instance.new("TextButton")
	clrUrlBtn.Size = UDim2.new(0.28, -8, 0, 28)
	clrUrlBtn.Position = UDim2.new(0.72, 2, 0, 164)
	clrUrlBtn.ZIndex = 4
	makeCorner(clrUrlBtn, 7)
	styleGlassButton(clrUrlBtn, "neutral", "CLEAR", 9)
	clrUrlBtn.Parent = card

	local whStatusLbl = Instance.new("TextLabel")
	whStatusLbl.Size = UDim2.new(1, -16, 0, 18)
	whStatusLbl.Position = UDim2.fromOffset(8, 198)
	whStatusLbl.BackgroundTransparency = 1
	whStatusLbl.Font = Enum.Font.GothamMedium
	whStatusLbl.Text = App.webhookStatus
	whStatusLbl.TextColor3 = P.textMuted
	whStatusLbl.TextSize = 9
	whStatusLbl.TextXAlignment = Enum.TextXAlignment.Left
	whStatusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	whStatusLbl.ZIndex = 3
	whStatusLbl.Parent = card
	UI.whStatusLbl = whStatusLbl
	setWebhookStatus(App.webhookStatus, App.webhookStatusKind)

	toggleBtn.MouseButton1Click:Connect(function()
		Config.webhookEnabled = not Config.webhookEnabled
		saveConfig()
		styleGlassButton(toggleBtn, Config.webhookEnabled and "orange" or "neutral", Config.webhookEnabled and "WEBHOOK: ON" or "WEBHOOK: OFF", 9)
		setWebhookStatus(Config.webhookEnabled and "Webhook diaktifkan & disimpan" or "Webhook dimatikan", "idle")
	end)
	modeBtn.MouseButton1Click:Connect(function()
		Config.webhookMode = (Config.webhookMode == "batch") and "order" or "batch"
		saveConfig()
		styleGlassButton(modeBtn, "blueSoft", Config.webhookMode == "batch" and "MODE: PER BATCH" or "MODE: SELESAI", 9)
		setWebhookStatus("Mode kirim: " .. (Config.webhookMode == "batch" and "Setiap batch" or "Order selesai"), "idle")
	end)
	saveBtn.MouseButton1Click:Connect(function()
		Config.accountLabel = trimStr(acctBox.Text)
		Config.webhookUrl = trimStr(urlBox.Text)
		local ok = saveConfig()
		setWebhookStatus(ok and "Disimpan ke LINZZX_Trade/config.json" or "Tersimpan di sesi ini (no writefile)", ok and "done" or "idle")
	end)
	testBtn.MouseButton1Click:Connect(function()
		Config.accountLabel = trimStr(acctBox.Text)
		Config.webhookUrl = trimStr(urlBox.Text)
		saveConfig()
		setWebhookStatus("Mengirim test webhook...", "active")
		task.spawn(function()
			local ok, msg = sendDiscordWebhook("Webhook Test", LocalPlayer.Name, 0, 0, 0, "", nil, nil, nil, nil, true)
			setWebhookStatus(msg, ok and "done" or "error")
		end)
	end)
	clrUrlBtn.MouseButton1Click:Connect(function()
		urlBox.Text = ""
		Config.webhookUrl = ""
		Config.webhookEnabled = false
		saveConfig()
		styleGlassButton(toggleBtn, "neutral", "WEBHOOK: OFF", 9)
		setWebhookStatus("URL webhook dihapus", "idle")
	end)

	-- Discord Link Card
	makeSectionLabel(parent, "KOMUNITAS DISCORD", 254, 1.0)
	local dCard = makeGlassCard(parent, 270, 62)

	local dLbl = Instance.new("TextLabel")
	dLbl.Size = UDim2.new(1, -16, 0, 18)
	dLbl.Position = UDim2.fromOffset(8, 8)
	dLbl.BackgroundTransparency = 1
	dLbl.Font = Enum.Font.GothamMedium
	dLbl.Text = DISCORD_INVITE
	dLbl.TextColor3 = P.textMain
	dLbl.TextSize = 10
	dLbl.TextXAlignment = Enum.TextXAlignment.Left
	dLbl.TextTruncate = Enum.TextTruncate.AtEnd
	dLbl.ZIndex = 3
	dLbl.Parent = dCard

	local copyBtn = Instance.new("TextButton")
	copyBtn.Size = UDim2.new(1, -16, 0, 26)
	copyBtn.Position = UDim2.fromOffset(8, 28)
	copyBtn.ZIndex = 4
	makeCorner(copyBtn, 7)
	styleGlassButton(copyBtn, "blueSoft", "COPY DISCORD LINK", 10)
	copyBtn.Parent = dCard
	copyBtn.MouseButton1Click:Connect(function()
		local ok = copyToClipboard(DISCORD_INVITE)
		setWebhookStatus(ok and "Link Discord disalin ke clipboard!" or "Executor tidak mendukung clipboard", ok and "done" or "error")
	end)

	-- Auto Order Card (order dari bot toko via LinzzService)
	makeSectionLabel(parent, "AUTO ORDER TOKO", 344, 0.6)
	local autoCard = makeGlassCard(parent, 360, 42)
	local autoToggleBtn = Instance.new("TextButton")
	autoToggleBtn.Size = UDim2.new(0.46, -10, 0, 26)
	autoToggleBtn.Position = UDim2.fromOffset(8, 8)
	autoToggleBtn.ZIndex = 4
	makeCorner(autoToggleBtn, 7)
	styleGlassButton(autoToggleBtn, Config.autoOrder and "blue" or "neutral", Config.autoOrder and "AUTO: ON" or "AUTO: OFF", 9)
	autoToggleBtn.Parent = autoCard

	local autoLbl = Instance.new("TextLabel")
	autoLbl.Size = UDim2.new(0.54, -8, 1, -8)
	autoLbl.Position = UDim2.new(0.46, 2, 0, 4)
	autoLbl.BackgroundTransparency = 1
	autoLbl.Font = Enum.Font.GothamMedium
	autoLbl.Text = App.autoStatusText
	autoLbl.TextColor3 = P.textMuted
	autoLbl.TextSize = 9
	autoLbl.TextWrapped = true
	autoLbl.TextXAlignment = Enum.TextXAlignment.Left
	autoLbl.ZIndex = 3
	autoLbl.Parent = autoCard
	UI.autoStatusLbl = autoLbl
	autoSetStatus(App.autoStatusText, App.autoStatusKind)

	autoToggleBtn.MouseButton1Click:Connect(function()
		Config.autoOrder = not Config.autoOrder
		saveConfig()
		styleGlassButton(autoToggleBtn, Config.autoOrder and "blue" or "neutral", Config.autoOrder and "AUTO: ON" or "AUTO: OFF", 9)
		if not Config.autoOrder then
			autoSetStatus("Auto order mati", "idle")
		elseif storeConfigError() then
			autoSetStatus(storeConfigError(), "error")
		else
			autoSetStatus("Menunggu order...", "active")
		end
	end)
end

local function buildHistoryTab(parent)
	local P = pal()

	makeSectionLabel(parent, "RIWAYAT TRADE (PERSISTEN)", 2, 0.48)
	local sumLbl = Instance.new("TextLabel")
	sumLbl.Size = UDim2.new(0.56, -2, 0, 14)
	sumLbl.Position = UDim2.new(0.44, 0, 0, 2)
	sumLbl.BackgroundTransparency = 1
	sumLbl.Font = Enum.Font.GothamMedium
	sumLbl.Text = "0 log"
	sumLbl.TextColor3 = P.textMuted
	sumLbl.TextSize = 8
	sumLbl.TextXAlignment = Enum.TextXAlignment.Right
	sumLbl.TextTruncate = Enum.TextTruncate.AtEnd
	sumLbl.ZIndex = 3
	sumLbl.Parent = parent
	UI.historySummaryLbl = sumLbl

	local hCard = makeGlassCard(parent, 19, 346)
	local historyScroll = Instance.new("ScrollingFrame")
	historyScroll.Size = UDim2.new(1, -6, 1, -6)
	historyScroll.Position = UDim2.fromOffset(3, 3)
	historyScroll.BackgroundTransparency = 1
	historyScroll.BorderSizePixel = 0
	historyScroll.ScrollBarThickness = 3
	historyScroll.ScrollBarImageColor3 = P.scrollBar
	historyScroll.CanvasSize = UDim2.fromOffset(0, 0)
	historyScroll.ZIndex = 3
	historyScroll.Parent = hCard
	UI.historyScroll = historyScroll

	local refBtn = Instance.new("TextButton")
	refBtn.Size = UDim2.new(0.42, -3, 0, 30)
	refBtn.Position = UDim2.fromOffset(0, 374)
	refBtn.ZIndex = 4
	makeCorner(refBtn, 8)
	styleGlassButton(refBtn, "blueSoft", "REFRESH", 10)
	refBtn.Parent = parent
	refBtn.MouseButton1Click:Connect(function()
		loadHistory()
		rebuildHistoryUI()
	end)

	local clrHistBtn = Instance.new("TextButton")
	clrHistBtn.Size = UDim2.new(0.58, -2, 0, 30)
	clrHistBtn.Position = UDim2.new(0.42, 2, 0, 374)
	clrHistBtn.ZIndex = 4
	makeCorner(clrHistBtn, 8)
	styleGlassButton(clrHistBtn, "stop", "CLEAR HISTORY", 10)
	clrHistBtn.Parent = parent
	clrHistBtn.MouseButton1Click:Connect(function()
		History = {}
		saveHistory()
		rebuildHistoryUI()
	end)
end

createGui = function()
	-- Bersihkan listener UI lama sebelum rebuild (mis. saat ganti tema)
	if type(Runtime.uiConnections) == "table" then
		for _, conn in ipairs(Runtime.uiConnections) do
			pcall(function() conn:Disconnect() end)
		end
	end
	Runtime.uiConnections = {}

	local parent = getGuiParent()
	local old = parent:FindFirstChild(GUI_NAME)
	if old then pcall(function() old:Destroy() end) end
	local pg = LocalPlayer:FindFirstChild("PlayerGui")
	if pg then
		local oldP = pg:FindFirstChild(GUI_NAME)
		if oldP then pcall(function() oldP:Destroy() end) end
	end

	local P = pal()
	local sg = Instance.new("ScreenGui")
	sg.Name = GUI_NAME
	sg.ResetOnSpawn = false
	sg.IgnoreGuiInset = true
	sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	sg.Parent = parent

	local FULL_W, FULL_H = 318, 488
	local main = Instance.new("Frame")
	main.Name = "MainPanel"
	main.Size = UDim2.fromOffset(FULL_W, Runtime.minimized and 36 or FULL_H)
	if type(Runtime.guiPos) == "table" and tonumber(Runtime.guiPos.xs) then
		main.Position = UDim2.new(Runtime.guiPos.xs, Runtime.guiPos.xo, Runtime.guiPos.ys, Runtime.guiPos.yo)
	else
		main.Position = UDim2.fromOffset(22, 60)
	end
	main.BackgroundColor3 = P.panelBg
	main.BackgroundTransparency = P.panelTrans
	main.BorderSizePixel = 0
	main.Active = true
	main.ClipsDescendants = true
	main.Parent = sg
	makeCorner(main, 14)

	local uiScale = Instance.new("UIScale")
	uiScale.Scale = math.clamp(tonumber(Runtime.guiScale) or Config.guiScale or 1.0, 0.72, 1.75)
	uiScale.Parent = main

	local mainGrad = Instance.new("UIGradient")
	mainGrad.Rotation = 135
	mainGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, P.bgTop),
		ColorSequenceKeypoint.new(0.55, P.bgMid),
		ColorSequenceKeypoint.new(1.0, P.bgBot),
	})
	mainGrad.Parent = main

	local mainStroke = Instance.new("UIStroke")
	mainStroke.Color = P.mainStroke
	mainStroke.Thickness = 1.4
	mainStroke.Transparency = P.mainStrokeTrans
	mainStroke.Parent = main

	-- Header
	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, 36)
	header.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	header.BackgroundTransparency = 0.25
	header.BorderSizePixel = 0
	header.Active = true
	header.ZIndex = 2
	header.Parent = main
	makeCorner(header, 14)

	local hGrad = Instance.new("UIGradient")
	hGrad.Rotation = 90
	hGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, P.headerTop),
		ColorSequenceKeypoint.new(1.0, P.headerBot),
	})
	hGrad.Parent = header

	local hFix = Instance.new("Frame")
	hFix.Size = UDim2.new(1, 0, 0, 14)
	hFix.Position = UDim2.new(0, 0, 1, -14)
	hFix.BackgroundColor3 = P.headerBot
	hFix.BackgroundTransparency = 0.25
	hFix.BorderSizePixel = 0
	hFix.ZIndex = 2
	hFix.Parent = header

	local hDiv = Instance.new("Frame")
	hDiv.Size = UDim2.new(1, 0, 0, 1)
	hDiv.Position = UDim2.new(0, 0, 1, -1)
	hDiv.BackgroundColor3 = P.divider
	hDiv.BackgroundTransparency = 0.45
	hDiv.BorderSizePixel = 0
	hDiv.ZIndex = 3
	hDiv.Parent = header

	local stateDot = Instance.new("Frame")
	stateDot.Size = UDim2.fromOffset(8, 8)
	stateDot.Position = UDim2.new(0, 11, 0.5, -4)
	stateDot.BackgroundColor3 = Color3.fromRGB(116, 168, 124)
	stateDot.BorderSizePixel = 0
	stateDot.ZIndex = 3
	stateDot.Parent = header
	makeCorner(stateDot, 8)
	UI.stateDot = stateDot

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -162, 1, 0)
	titleLbl.Position = UDim2.fromOffset(25, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "AUTO TRADE BUYER"
	titleLbl.TextColor3 = P.textMain
	titleLbl.TextSize = 11
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 3
	titleLbl.Parent = header

	local function makeHeaderBtn(txt, w, xOff, styleName)
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(w, 20)
		b.Position = UDim2.new(1, xOff, 0.5, -10)
		b.ZIndex = 4
		makeCorner(b, 6)
		styleGlassButton(b, styleName or "blueSoft", txt, 10)
		b.Parent = header
		return b
	end

	local themeBtn = makeHeaderBtn(Config.theme == "dark" and "White" or "Dark", 42, -124, "neutral")
	local zoomOutBtn = makeHeaderBtn("-", 22, -78, "blueSoft")
	local zoomInBtn = makeHeaderBtn("+", 22, -52, "blueSoft")
	local minBtn = makeHeaderBtn(Runtime.minimized and "□" or "_", 22, -26, "blueSoft")

	local body = Instance.new("Frame")
	body.Size = UDim2.new(1, -18, 1, -46)
	body.Position = UDim2.fromOffset(9, 41)
	body.BackgroundTransparency = 1
	body.Visible = not Runtime.minimized
	body.ZIndex = 2
	body.Parent = main

	-- Navigation Tabs: TRADE | WEBHOOK | HISTORY
	local tabBar = Instance.new("Frame")
	tabBar.Size = UDim2.new(1, 0, 0, 26)
	tabBar.Position = UDim2.fromOffset(0, 0)
	tabBar.BackgroundColor3 = P.cardBg
	tabBar.BackgroundTransparency = P.cardTrans
	tabBar.BorderSizePixel = 0
	tabBar.ZIndex = 2
	tabBar.Parent = body
	makeCorner(tabBar, 8)
	local tbStroke = Instance.new("UIStroke", tabBar)
	tbStroke.Color = P.cardStroke
	tbStroke.Thickness = 0.8

	local tradePage = Instance.new("Frame")
	tradePage.Size = UDim2.new(1, 0, 1, -34)
	tradePage.Position = UDim2.fromOffset(0, 32)
	tradePage.BackgroundTransparency = 1
	tradePage.ZIndex = 2
	tradePage.Parent = body

	local webhookPage = Instance.new("Frame")
	webhookPage.Size = UDim2.new(1, 0, 1, -34)
	webhookPage.Position = UDim2.fromOffset(0, 32)
	webhookPage.BackgroundTransparency = 1
	webhookPage.ZIndex = 2
	webhookPage.Parent = body

	local historyPage = Instance.new("Frame")
	historyPage.Size = UDim2.new(1, 0, 1, -34)
	historyPage.Position = UDim2.fromOffset(0, 32)
	historyPage.BackgroundTransparency = 1
	historyPage.ZIndex = 2
	historyPage.Parent = body

	local tabButtons = {}
	local function applyActiveTab(tabKey)
		Runtime.activeTab = tabKey
		tradePage.Visible = (tabKey == "trade")
		webhookPage.Visible = (tabKey == "webhook")
		historyPage.Visible = (tabKey == "history")
		for k, info in pairs(tabButtons) do
			styleGlassButton(info.btn, (k == tabKey) and "blue" or "neutral", info.label, 9)
		end
		if tabKey == "history" then
			rebuildHistoryUI()
		end
	end

	local tabSpecs = {
		{ key = "trade", label = "TRADE", x = 0 },
		{ key = "webhook", label = "WEBHOOK", x = 1 },
		{ key = "history", label = "HISTORY", x = 2 },
	}
	for _, spec in ipairs(tabSpecs) do
		local tb = Instance.new("TextButton")
		tb.Size = UDim2.new(1/3, -4, 0, 20)
		tb.Position = UDim2.new(spec.x/3, 2, 0.5, -10)
		tb.ZIndex = 4
		makeCorner(tb, 6)
		tb.Parent = tabBar
		tabButtons[spec.key] = { btn = tb, label = spec.label }
		tb.MouseButton1Click:Connect(function()
			applyActiveTab(spec.key)
		end)
	end

	buildTradeTab(tradePage)
	buildWebhookTab(webhookPage)
	buildHistoryTab(historyPage)
	applyActiveTab(Runtime.activeTab or "trade")

	-- Resize Handle
	local resizeHandle = Instance.new("TextLabel")
	resizeHandle.Size = UDim2.fromOffset(18, 18)
	resizeHandle.Position = UDim2.new(1, -18, 1, -18)
	resizeHandle.BackgroundTransparency = 1
	resizeHandle.Font = Enum.Font.GothamBold
	resizeHandle.Text = "◢"
	resizeHandle.TextColor3 = P.textMuted
	resizeHandle.TextSize = 11
	resizeHandle.Active = true
	resizeHandle.Visible = not Runtime.minimized
	resizeHandle.ZIndex = 6
	resizeHandle.Parent = main

	-- Header Controls
	themeBtn.MouseButton1Click:Connect(function()
		Runtime.guiPos = {
			xs = main.Position.X.Scale,
			xo = main.Position.X.Offset,
			ys = main.Position.Y.Scale,
			yo = main.Position.Y.Offset,
		}
		Config.theme = (Config.theme == "dark") and "white" or "dark"
		saveConfig()
		createGui()
		fullRefreshUI(false)
		setStatus(App.statusText, App.statusKind)
	end)
	zoomOutBtn.MouseButton1Click:Connect(function()
		local s = math.clamp(uiScale.Scale - 0.1, 0.72, 1.75)
		uiScale.Scale = s
		Runtime.guiScale = s
		Config.guiScale = s
		saveConfig()
	end)
	zoomInBtn.MouseButton1Click:Connect(function()
		local s = math.clamp(uiScale.Scale + 0.1, 0.72, 1.75)
		uiScale.Scale = s
		Runtime.guiScale = s
		Config.guiScale = s
		saveConfig()
	end)
	minBtn.MouseButton1Click:Connect(function()
		Runtime.minimized = not Runtime.minimized
		body.Visible = not Runtime.minimized
		resizeHandle.Visible = not Runtime.minimized
		main.Size = UDim2.fromOffset(FULL_W, Runtime.minimized and 36 or FULL_H)
		styleGlassButton(minBtn, "blueSoft", Runtime.minimized and "□" or "_", 10)
	end)

	-- Drag & Resize (PC + Mobile Touch)
	local dragging, dragStart, startPos = false, nil, nil
	local resizing, resizeStart, resizeStartScale = false, nil, 1.0

	table.insert(Runtime.uiConnections, header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
		end
	end))
	table.insert(Runtime.uiConnections, resizeHandle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			resizing = true
			resizeStart = input.Position
			resizeStartScale = uiScale.Scale
		end
	end))
	table.insert(Runtime.uiConnections, UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if dragging and dragStart and startPos then
			local d = input.Position - dragStart
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		elseif resizing and resizeStart then
			local d = input.Position - resizeStart
			local nextS = math.clamp(resizeStartScale + ((d.X + d.Y) * 0.5 / 190), 0.72, 1.75)
			uiScale.Scale = nextS
			Runtime.guiScale = nextS
			Config.guiScale = nextS
		end
	end))
	table.insert(Runtime.uiConnections, UserInputService.InputEnded:Connect(function(input)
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
		end
		if resizing then
			resizing = false
			saveConfig()
		end
	end))
end

-- Auto-watch player popup saat running
local pGui = LocalPlayer:WaitForChild("PlayerGui")
table.insert(Runtime.connections, pGui.DescendantAdded:Connect(function(desc)
	if App.running and desc:IsA("GuiObject") and isAlive() then
		task.defer(scanAndHandlePopup)
	end
end))


-- Anti-idle: cegah Roblox disconnect karena diam ~20 menit (VirtualUser input berkala)
do
	local virtualUser = nil
	local function nudgeAntiIdle()
		pcall(function()
			if not virtualUser then
				virtualUser = game:GetService("VirtualUser")
			end
			virtualUser:CaptureController()
			virtualUser:ClickButton2(Vector2.new(0, 0))
		end)
	end
	local ok, conn = pcall(function()
		return LocalPlayer.Idled:Connect(function()
			if not isAlive() then return end
			nudgeAntiIdle()
			if TRADE_DEBUG then
				warn("[BuyerTrade] Anti-idle: Idled terdeteksi, input VirtualUser dikirim.")
			end
		end)
	end)
	if ok and conn then table.insert(Runtime.connections, conn) end
	task.spawn(function()
		while isAlive() do
			task.wait(60)
			if not isAlive() then break end
			nudgeAntiIdle()
		end
	end)
end

createGui()
fullRefreshUI(false)
setStatus("Siap — pilih player & isi jumlah", "idle")
