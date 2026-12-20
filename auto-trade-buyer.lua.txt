-- ═══════════════════════════════════════════════════
-- AUTO TRADE BUYER (1 SERVER) — EXACT AMOUNT EDITION
-- Fitur:
--   - Pilih buyer (username) langsung dari player di server (lock UserId)
--   - Toggle & tulis jumlah exact: TimePoints, Chocolate, Fruits
--   - Pilihan Fruits Mutation otomatis scan dari Backpack
--   - Tombol REFRESH untuk update daftar player & stok Backpack
--   - Multi-batch otomatis (maks 8 fruits/trade) + verifikasi delta & UID
--   - Anti salah buyer, anti over-offer, anti double-send, fix force-ready
--   - GUI Pearl Cream & Champagne Gold + tombol Light Blue Glass
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

-- ── Konstanta ────────────────────────────────────────────────────
local GUI_NAME = "AutoTradeBuyerGlassGUI"
local MAX_FRUITS_PER_TRADE = 8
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

-- ── Anti-dobel eksekusi ──────────────────────────────────────────
getgenv()._BuyerTradeRuntime = getgenv()._BuyerTradeRuntime or {
	runId = 0,
	connections = {},
	guiPos = nil,
	guiScale = 1.0,
	minimized = false,
}
local Runtime = getgenv()._BuyerTradeRuntime
if type(Runtime.connections) == "table" then
	for _, conn in ipairs(Runtime.connections) do
		pcall(function() conn:Disconnect() end)
	end
end
Runtime.connections = {}
Runtime.runId = (Runtime.runId or 0) + 1
local MY_RUN_ID = Runtime.runId

local function isAlive()
	return Runtime.runId == MY_RUN_ID
end

-- ── State terstruktur (hemat register local) ─────────────────────
local App = {
	selectedBuyerId = nil,
	selectedBuyerName = "",
	useTP = false,
	useChoc = false,
	useFruits = false,
	selectedMuts = {}, -- [mutKeyLow] = true
	scan = {
		tp = 0,
		choc = 0,
		mutList = {},      -- array of { key, label, count }
		mutMap = {},       -- [mutKeyLow] = count
		equippedCount = 0, -- matching/all fruits in Character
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
	statusText = "Siap — pilih buyer & isi jumlah",
	statusKind = "idle", -- idle | active | warn | error | done
}

local UI = {}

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

local function isFruitTool(item)
	return typeof(item) == "Instance" and item:IsA("Tool") and item:GetAttribute("Fruit") ~= nil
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

local function getSelectedFruitStock()
	local total = 0
	for mutKey, on in pairs(App.selectedMuts) do
		if on then
			total = total + (App.scan.mutMap[mutKey] or 0)
		end
	end
	return total
end

local function getEquippedMatchingCount()
	local ch = LocalPlayer.Character
	if not ch then
		return 0
	end
	local seen = {}
	local c = 0
	local anyMutSelected = hasAnyKey(App.selectedMuts)
	for _, item in ipairs(ch:GetChildren()) do
		if isFruitTool(item) then
			local key = getFruitKey(item)
			if not seen[key] then
				seen[key] = true
				local mutKey = getFruitMutInfo(item)
				if (not anyMutSelected) or App.selectedMuts[mutKey] then
					c = c + 1
				end
			end
		end
	end
	return c
end

local function collectBackpackCandidates(mutFilterMap)
	local bp = LocalPlayer:FindFirstChild("Backpack")
	local list = {}
	local seen = {}
	if not bp then
		return list
	end
	for _, item in ipairs(bp:GetChildren()) do
		if isFruitTool(item) then
			local key = getFruitKey(item)
			if not seen[key] then
				local mutKey, mutLabel = getFruitMutInfo(item)
				if mutFilterMap[mutKey] then
					seen[key] = true
					table.insert(list, {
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
	table.sort(list, function(a, b)
		if a.mutKey ~= b.mutKey then
			return a.mutKey < b.mutKey
		end
		if a.name ~= b.name then
			return a.name < b.name
		end
		return a.key < b.key
	end)
	return list
end

-- ── Scanner Player & Backpack ────────────────────────────────────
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
	local mutLabels = {}
	if bp then
		for _, item in ipairs(bp:GetChildren()) do
			if isFruitTool(item) then
				local key = getFruitKey(item)
				if not seen[key] then
					seen[key] = true
					local mKey, mLabel = getFruitMutInfo(item)
					mutCounts[mKey] = (mutCounts[mKey] or 0) + 1
					mutLabels[mKey] = mLabel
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
		})
	end
	table.sort(mutList, function(a, b)
		if a.count ~= b.count then
			return a.count > b.count
		end
		return a.label < b.label
	end)
	App.scan.mutList = mutList
	App.scan.mutMap = mutCounts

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
		local raw = UI.tpBox and UI.tpBox.Text or ""
		local n, ok, err = parseExactInteger(raw)
		if not ok then
			res.err = "TimePoints: " .. err
			return res
		end
		res.tp = n
	end

	if App.useChoc then
		local raw = UI.chocBox and UI.chocBox.Text or ""
		local n, ok, err = parseExactInteger(raw)
		if not ok then
			res.err = "Chocolate: " .. err
			return res
		end
		res.choc = n
	end

	if App.useFruits then
		local raw = UI.fruitBox and UI.fruitBox.Text or ""
		local n, ok, err = parseExactInteger(raw)
		if not ok then
			res.err = "Fruits: " .. err
			return res
		end
		res.fruits = n
	end

	local fruitBatches = (res.fruits > 0) and math.ceil(res.fruits / MAX_FRUITS_PER_TRADE) or 0
	if fruitBatches > 0 then
		res.batches = fruitBatches
	elseif res.tp > 0 or res.choc > 0 then
		res.batches = 1
	end

	if not res.buyerPlr then
		res.err = "Pilih buyer di server dulu"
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
	if App.useFruits and res.fruits > 0 then
		if not hasAnyKey(App.selectedMuts) then
			res.err = "Pilih minimal 1 Fruits Mutation"
			return res
		end
		local fStock = getSelectedFruitStock()
		if res.fruits > fStock then
			res.err = string.format("Stok Fruits kurang (%d < %d)", fStock, res.fruits)
			return res
		end
	end

	res.ok = true
	return res
end

-- ── Helper Player / Popup / Walk ─────────────────────────────────
local function resolvePlayer(ref)
	if typeof(ref) == "Instance" then
		if ref:IsA("Player") then
			return ref
		end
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

local function isSelfRef(ref)
	if typeof(ref) == "Instance" then
		return ref == LocalPlayer
	end
	if type(ref) == "table" or type(ref) == "boolean" then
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

local function isTargetBuyerRef(ref)
	if not App.order then
		return false
	end
	if ref == nil or type(ref) == "table" or type(ref) == "boolean" then
		return false
	end
	local p = resolvePlayer(ref)
	if p then
		return p.UserId == App.order.buyerUserId
	end
	local num = tonumber(ref)
	if num then
		return num == App.order.buyerUserId
	end
	if type(ref) == "string" then
		local clean = string.lower(trimStr(ref):gsub("^@", ""))
		if clean ~= "" and clean == string.lower(App.order.buyerName) then
			return true
		end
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
						if plr then
							return val, plr
						end
						if isTargetBuyerRef(val) then
							return val, nil
						end
					end
				end
				for _, val in pairs(cand) do
					if val ~= nil and type(val) ~= "boolean" and type(val) ~= "table" and not isSelfRef(val) then
						local plr = resolvePlayer(val)
						if plr and plr ~= LocalPlayer then
							return val, plr
						end
					end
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
			elseif type(cand) == "string" and not isSelfRef(cand) then
				local plr = resolvePlayer(cand)
				if plr and plr ~= LocalPlayer then
					return cand, plr
				end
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
	if type(getconnections) ~= "function" then
		return
	end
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
		local sub = btn:FindFirstChildWhichIsA("TextLabel")
		if sub then
			txt = sub.Text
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

local function popupMatchesBuyer(lowText)
	local ord = App.order
	if not ord then
		return false
	end
	local prefix = string.match(lowText, "^(.-)%s*wants to trade") or ""
	local cleanPrefix = trimStr(prefix):gsub("^@", ""):gsub("[%p%s]+$", "")
	local targetPlr = Players:GetPlayerByUserId(ord.buyerUserId)
	local buyerLow = string.lower(ord.buyerName)
	local dispLow = targetPlr and string.lower(trimStr(targetPlr.DisplayName)) or ""

	if cleanPrefix ~= "" then
		if cleanPrefix == buyerLow then
			return true
		end
		if dispLow ~= "" and cleanPrefix == dispLow then
			-- Pastikan DisplayName tidak kembar dengan player lain di server
			local clash = false
			for _, plr in ipairs(Players:GetPlayers()) do
				if plr ~= targetPlr and string.lower(trimStr(plr.DisplayName)) == dispLow then
					clash = true
					break
				end
			end
			if not clash then
				return true
			end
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
	if not pGui then
		return
	end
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

-- ── Movement ke Buyer ────────────────────────────────────────────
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

-- ── UI Helper: Glass Light Blue + Warm Cream Theme ───────────────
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

local function styleGlassButton(btn, styleName, textStr, textSize)
	for _, ch in ipairs(btn:GetChildren()) do
		if ch.Name == "_GlassGrad" or ch.Name == "_GlassStroke" or ch.Name == "_GlassSheen" or ch.Name == "_GlassRim" or ch.Name == "_GlassText" then
			ch:Destroy()
		end
	end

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
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(244, 146, 140)),
			ColorSequenceKeypoint.new(0.46, Color3.fromRGB(218, 98, 92)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(184, 68, 64)),
		})
		stroke.Color = Color3.fromRGB(255, 222, 218)
		stroke.Thickness = 1.25
		stroke.Transparency = 0.22
		lbl.TextColor3 = Color3.fromRGB(255, 252, 252)
		lbl.TextStrokeColor3 = Color3.fromRGB(115, 32, 32)
		lbl.TextStrokeTransparency = 0.65
	elseif styleName == "blueSoft" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.14
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(218, 243, 255)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(172, 222, 252)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(132, 198, 245)),
		})
		stroke.Color = Color3.fromRGB(108, 178, 228)
		stroke.Thickness = 1.1
		stroke.Transparency = 0.18
		lbl.TextColor3 = Color3.fromRGB(18, 62, 98)
		lbl.TextStrokeTransparency = 1
	elseif styleName == "cream" then
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.04
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(250, 246, 238)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(238, 229, 210)),
		})
		stroke.Color = Color3.fromRGB(205, 180, 126)
		stroke.Thickness = 1.0
		stroke.Transparency = 0.2
		lbl.TextColor3 = Color3.fromRGB(64, 51, 31)
		lbl.TextStrokeTransparency = 1
	else -- "blue" (primary glossy light blue)
		btn.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		btn.BackgroundTransparency = 0.08
		grad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.0, Color3.fromRGB(168, 228, 255)),
			ColorSequenceKeypoint.new(0.45, Color3.fromRGB(104, 194, 248)),
			ColorSequenceKeypoint.new(1.0, Color3.fromRGB(62, 158, 228)),
		})
		stroke.Color = Color3.fromRGB(220, 246, 255)
		stroke.Thickness = 1.3
		stroke.Transparency = 0.18
		lbl.TextColor3 = Color3.fromRGB(252, 254, 255)
		lbl.TextStrokeColor3 = Color3.fromRGB(20, 82, 134)
		lbl.TextStrokeTransparency = 0.6
	end

	grad.Parent = btn
	stroke.Parent = btn

	if styleName ~= "cream" then
		-- Lapisan kilap kaca bagian atas (di belakang teks)
		local sheen = Instance.new("Frame")
		sheen.Name = "_GlassSheen"
		sheen.Active = false
		sheen.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		sheen.BorderSizePixel = 0
		sheen.Position = UDim2.fromOffset(2, 1)
		sheen.Size = UDim2.new(1, -4, 0.48, 0)
		sheen.ZIndex = btn.ZIndex + 1
		local sc = Instance.new("UICorner")
		sc.CornerRadius = UDim.new(0, 6)
		sc.Parent = sheen
		local sg = Instance.new("UIGradient")
		sg.Rotation = 90
		sg.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0.0, 0.42),
			NumberSequenceKeypoint.new(0.6, 0.78),
			NumberSequenceKeypoint.new(1.0, 1.0),
		})
		sg.Parent = sheen
		sheen.Parent = btn

		-- Garis tepi kaca tipis atas
		local rim = Instance.new("Frame")
		rim.Name = "_GlassRim"
		rim.Active = false
		rim.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		rim.BackgroundTransparency = 0.32
		rim.BorderSizePixel = 0
		rim.Position = UDim2.fromOffset(6, 1)
		rim.Size = UDim2.new(1, -12, 0, 1)
		rim.ZIndex = btn.ZIndex + 2
		rim.Parent = btn
	end

	lbl.Parent = btn
	return lbl
end

local function makeCorner(inst, r)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, r)
	c.Parent = inst
	return c
end

local function setStatus(text, kind)
	App.statusText = tostring(text or "")
	App.statusKind = kind or "idle"
	if UI.statusLbl then
		UI.statusLbl.Text = App.statusText
		if App.statusKind == "error" then
			UI.statusLbl.TextColor3 = Color3.fromRGB(168, 52, 46)
		elseif App.statusKind == "warn" then
			UI.statusLbl.TextColor3 = Color3.fromRGB(164, 102, 18)
		elseif App.statusKind == "done" then
			UI.statusLbl.TextColor3 = Color3.fromRGB(58, 114, 52)
		elseif App.statusKind == "active" then
			UI.statusLbl.TextColor3 = Color3.fromRGB(24, 92, 146)
		else
			UI.statusLbl.TextColor3 = Color3.fromRGB(78, 64, 41)
		end
	end
	if UI.stateDot then
		if App.statusKind == "error" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(198, 76, 68)
		elseif App.statusKind == "active" or App.inTrade then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(72, 168, 232)
		elseif App.statusKind == "warn" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(205, 146, 38)
		elseif App.statusKind == "done" then
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(98, 148, 72)
		else
			UI.stateDot.BackgroundColor3 = Color3.fromRGB(107, 142, 85)
		end
	end
end

local function updatePreviewAndControls()
	if not UI.previewLbl then return end

	local locked = App.running
	for _, box in ipairs({ UI.tpBox, UI.chocBox, UI.fruitBox }) do
		if box then
			box.TextEditable = not locked
			box.BackgroundTransparency = locked and 0.35 or 0
		end
	end

	if UI.tpStockLbl then
		UI.tpStockLbl.Text = "Stok: " .. formatInt(App.scan.tp)
	end
	if UI.chocStockLbl then
		UI.chocStockLbl.Text = "Stok: " .. formatInt(App.scan.choc)
	end
	if UI.fruitStockLbl then
		local fStock = getSelectedFruitStock()
		local eqTxt = App.scan.equippedCount > 0 and (" (" .. tostring(App.scan.equippedCount) .. " equip)") or ""
		UI.fruitStockLbl.Text = "Siap: " .. tostring(fStock) .. eqTxt
	end

	if UI.tpCheck then
		styleGlassButton(UI.tpCheck, App.useTP and "blue" or "cream", App.useTP and "✓" or "", 12)
	end
	if UI.chocCheck then
		styleGlassButton(UI.chocCheck, App.useChoc and "blue" or "cream", App.useChoc and "✓" or "", 12)
	end
	if UI.fruitCheck then
		styleGlassButton(UI.fruitCheck, App.useFruits and "blue" or "cream", App.useFruits and "✓" or "", 12)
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
		UI.previewLbl.Text = "Progress: " .. table.concat(parts, " | ")
		UI.previewLbl.TextColor3 = Color3.fromRGB(24, 92, 146)
	else
		local eval = evaluateInputs()
		local parts = {}
		if eval.tp > 0 then table.insert(parts, formatInt(eval.tp) .. " TP") end
		if eval.choc > 0 then table.insert(parts, formatInt(eval.choc) .. " Ch") end
		if eval.fruits > 0 then table.insert(parts, tostring(eval.fruits) .. " Fr") end
		if #parts > 0 then
			local bTxt = eval.batches > 1 and (" (" .. tostring(eval.batches) .. " batch)") or ""
			UI.previewLbl.Text = "Plan: " .. table.concat(parts, " | ") .. bTxt
			UI.previewLbl.TextColor3 = eval.ok and Color3.fromRGB(48, 39, 24) or Color3.fromRGB(168, 52, 46)
		else
			UI.previewLbl.Text = "Plan: belum diisi"
			UI.previewLbl.TextColor3 = Color3.fromRGB(122, 102, 68)
		end
	end
end

local function rebuildPlayerListUI()
	local scroll = UI.playerScroll
	if not scroll then return end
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
		empty.TextColor3 = Color3.fromRGB(122, 102, 68)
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
		local lbl = styleGlassButton(b, selected and "blue" or "cream", (selected and "● " or "") .. display, 10)
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Position = UDim2.fromOffset(8, 0)
		lbl.Size = UDim2.new(1, -12, 1, 0)
		b.Parent = scroll

		b.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ganti buyer", "warn")
				return
			end
			App.selectedBuyerId = plr.UserId
			App.selectedBuyerName = plr.Name
			rebuildPlayerListUI()
			updatePreviewAndControls()
			setStatus("Buyer dipilih: " .. plr.Name, "idle")
		end)
		y = y + 25
	end
	scroll.CanvasSize = UDim2.fromOffset(0, math.max(0, y))
end

local function rebuildMutationListUI()
	local scroll = UI.mutScroll
	if not scroll then return end
	for _, ch in ipairs(scroll:GetChildren()) do
		if ch:IsA("TextButton") or ch:IsA("TextLabel") then
			ch:Destroy()
		end
	end

	if #App.scan.mutList == 0 then
		local empty = Instance.new("TextLabel")
		empty.Size = UDim2.new(1, -6, 0, 26)
		empty.BackgroundTransparency = 1
		empty.Font = Enum.Font.GothamMedium
		empty.Text = "Tidak ada Fruit di Backpack"
		empty.TextSize = 10
		empty.TextColor3 = Color3.fromRGB(122, 102, 68)
		empty.Parent = scroll
		scroll.CanvasSize = UDim2.fromOffset(0, 28)
		return
	end

	local colW = 0.49
	for idx, entry in ipairs(App.scan.mutList) do
		local row = math.floor((idx - 1) / 2)
		local col = (idx - 1) % 2
		local selected = (App.selectedMuts[entry.key] == true)
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(colW, -4, 0, 22)
		b.Position = UDim2.new(col * 0.51, 2, 0, row * 25 + 1)
		b.ZIndex = 4
		makeCorner(b, 6)
		styleGlassButton(b, selected and "blue" or "cream", string.format("%s (%d)", entry.label, entry.count), 10)
		b.Parent = scroll

		b.MouseButton1Click:Connect(function()
			if App.running then
				setStatus("Stop trade dulu untuk ubah mutasi", "warn")
				return
			end
			if App.selectedMuts[entry.key] then
				App.selectedMuts[entry.key] = nil
			else
				App.selectedMuts[entry.key] = true
			end
			App.scan.equippedCount = getEquippedMatchingCount()
			rebuildMutationListUI()
			updatePreviewAndControls()
		end)
	end
	local rows = math.ceil(#App.scan.mutList / 2)
	scroll.CanvasSize = UDim2.fromOffset(0, rows * 25 + 4)
end

local function fullRefreshUI(showMsg)
	refreshData()
	rebuildPlayerListUI()
	rebuildMutationListUI()
	updatePreviewAndControls()
	if showMsg then
		setStatus(string.format("Refreshed: %d player | %d mutasi", #App.scan.players, #App.scan.mutList), "idle")
	end
end

-- ── Engine Trade Batch (Exact Accounting) ────────────────────────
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

local function createNextBatch()
	local o = App.order
	if not o then return nil, "Order kosong" end

	local remTP = math.max(0, o.targetTP - o.deliveredTP)
	local remChoc = math.max(0, o.targetChoc - o.deliveredChoc)
	local remFruits = math.max(0, o.targetFruits - o.deliveredFruits)

	if remTP <= 0 and remChoc <= 0 and remFruits <= 0 then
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

	return {
		num = o.batchCounter + 1,
		pts = remTP,
		choc = remChoc,
		fruits = fruitInsts,
		fruitKeys = fruitKeys,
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
	if b.pts <= 0 and b.choc <= 0 and #b.fruits == 0 then
		pcall(function() tradeRemote:FireServer("cancel") end)
		return
	end

	local payload = {
		pets = {},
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
		local mineHasAny = (mPts > 0 or mChoc > 0 or mFr > 0)

		-- Guard KERAS anti kelebihan (over-offer)
		if mPts > b.pts or mChoc > b.choc or mFr > #b.fruits then
			b.overOfferAbort = true
			warn(string.format("[BuyerTrade] OVER-OFFER terdeteksi! mine=[%d,%d,%d] > batch=[%d,%d,%d] -> cancel!", mPts, mChoc, mFr, b.pts, b.choc, #b.fruits))
			pcall(function() tradeRemote:FireServer("cancel") end)
			App.running = false
			setStatus("Dibatalkan: offer melebihi target!", "error")
			updatePreviewAndControls()
			return
		end

		local exactMatch = (mPts == b.pts and mChoc == b.choc and mFr == #b.fruits)
		local usingForceReady = false

		if not exactMatch then
			if b.offerAttempts < MAX_OFFER_RETRIES then
				if (os.clock() - b.lastOfferAt) >= OFFER_RETRY_INTERVAL then
					b.offerAttempts = b.offerAttempts + 1
					b.lastOfferAt = os.clock()
					b.offered = true
					setStatus(string.format("Batch #%d: kirim offer #%d...", b.num, b.offerAttempts), "active")
					local ok, err = pcall(function()
						tradeRemote:FireServer("offer", payload)
					end)
					if not ok then
						warn("[BuyerTrade] offer error:", tostring(err))
					end
				end
				if not b.retryPending then
					b.retryPending = true
					task.delay(OFFER_RETRY_INTERVAL + 0.1, function()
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
				warn(string.format("[BuyerTrade] Offer mismatch non-zero! mine=[%d,%d,%d] vs target=[%d,%d,%d] -> cancel.", mPts, mChoc, mFr, b.pts, b.choc, #b.fruits))
				pcall(function() tradeRemote:FireServer("cancel") end)
				App.running = false
				setStatus(string.format("Offer tidak cocok (%d/%d Fr) -> stop", mFr, #b.fruits), "error")
				updatePreviewAndControls()
				return
			end

			-- mine == {0,0,[]} setelah 2x offer -> dikenal sebagai lag sinkronisasi fruits-only di game ini
			usingForceReady = true
			if not b.forceReadyLogged then
				b.forceReadyLogged = true
				warn(string.format("[BuyerTrade] Batch #%d: mine lokal masih kosong (stateCount=%d) setelah %dx offer -> lanjut force-ready.", b.num, b.stateCount, b.offerAttempts))
			end
		end

		if activeState.readyMine == true then
			setStatus(string.format("Batch #%d: menunggu buyer ready...", b.num), "active")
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
						pets = {},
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
				pets = {},
			})
		end)
	end
end

local function verifyClosedBatch(b, o, closedStatus)
	App.verifying = true
	setStatus(string.format("Batch #%d: verifikasi hasil...", b.num), "active")

	local maxWait = (closedStatus == "cancelled") and 1.4 or VERIFY_MAX_SECONDS
	local elapsed = 0
	local tpDrop, chocDrop = 0, 0
	local removedKeys = {}
	local removedCount = 0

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

		local tpDone = (b.pts <= 0) or (tpDrop >= b.pts)
		local chocDone = (b.choc <= 0) or (chocDrop >= b.choc)
		local frDone = (#b.fruitKeys <= 0) or (removedCount >= #b.fruitKeys)
		if tpDone and chocDone and frDone then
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

	local frTarget = #b.fruitKeys
	local tpLooksDone = (b.pts > 0) and (tpDrop >= math.max(1, math.floor(b.pts * 0.5)))
	local chocLooksDone = (b.choc > 0) and (chocDrop >= math.max(1, math.floor(b.choc * 0.5)))
	local allFruitsGone = (frTarget > 0) and (removedCount == frTarget)
	local partialFruits = (frTarget > 0) and (removedCount > 0 and removedCount < frTarget)
	local anyDrop = (tpDrop > 0) or (chocDrop > 0) or (removedCount > 0)

	local verdict = "retry" -- ok | retry | pause
	local note = ""

	if closedStatus == "completed" then
		if partialFruits or (frTarget > 0 and not allFruitsGone) then
			-- Server bilang selesai tapi fruit masih ada di tas -> STOP aman, jangan re-send!
			verdict = "pause"
			note = string.format("Batch #%d ambigu: completed tapi fruit %d/%d keluar. Cek manual!", b.num, removedCount, frTarget)
		else
			verdict = "ok"
			if b.pts > 0 then o.deliveredTP = o.deliveredTP + b.pts end
			if b.choc > 0 then o.deliveredChoc = o.deliveredChoc + b.choc end
			for k in pairs(removedKeys) do
				if not o.deliveredFruitKeys[k] then
					o.deliveredFruitKeys[k] = true
					o.deliveredFruits = o.deliveredFruits + 1
				end
			end
			o.batchCounter = o.batchCounter + 1
			o.retryCount = 0
			note = string.format("Batch #%d sukses!", b.num)
		end
	elseif closedStatus == "cancelled" then
		if anyDrop then
			verdict = "pause"
			note = string.format("Cancel tapi saldo/fruit berubah (TP-%s Ch-%s Fr-%d). Cek manual!", formatInt(tpDrop), formatInt(chocDrop), removedCount)
		else
			verdict = "retry"
			note = string.format("Batch #%d dibatalkan/timeout", b.num)
		end
	else
		-- closedStatus == "unknown"
		if partialFruits then
			verdict = "pause"
			note = string.format("Batch #%d: fruit terhapus sebagian (%d/%d). Cek manual!", b.num, removedCount, frTarget)
		elseif (b.pts > 0 and tpDrop > 0 and not tpLooksDone) or (b.choc > 0 and chocDrop > 0 and not chocLooksDone) then
			verdict = "pause"
			note = string.format("Batch #%d: saldo berubah sebagian (TP-%s Ch-%s). Cek manual!", b.num, formatInt(tpDrop), formatInt(chocDrop))
		else
			local confirmedByFruits = allFruitsGone
			local confirmedTP = (b.pts <= 0) or tpLooksDone or confirmedByFruits
			local confirmedChoc = (b.choc <= 0) or chocLooksDone or confirmedByFruits
			local confirmedFr = (frTarget <= 0) or allFruitsGone

			if anyDrop and confirmedTP and confirmedChoc and confirmedFr then
				verdict = "ok"
				if b.pts > 0 then o.deliveredTP = o.deliveredTP + b.pts end
				if b.choc > 0 then o.deliveredChoc = o.deliveredChoc + b.choc end
				for k in pairs(removedKeys) do
					if not o.deliveredFruitKeys[k] then
						o.deliveredFruitKeys[k] = true
						o.deliveredFruits = o.deliveredFruits + 1
					end
				end
				o.batchCounter = o.batchCounter + 1
				o.retryCount = 0
				note = string.format("Batch #%d terverifikasi sukses!", b.num)
			elseif not anyDrop then
				if b.sentReady and b.stateReadyTheirs and (b.pts > 0 or b.choc > 0) then
					verdict = "pause"
					note = string.format("Status TP/Choc tidak pasti (keduanya ready). Cek manual!")
				else
					verdict = "retry"
					note = string.format("Batch #%d belum terkirim (ulang...)", b.num)
				end
			else
				verdict = "pause"
				note = string.format("Batch #%d tidak pasti (TP-%s Ch-%s Fr-%d/%d). Cek manual!", b.num, formatInt(tpDrop), formatInt(chocDrop), removedCount, frTarget)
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
	refreshData()
	rebuildMutationListUI()
	local remTP = math.max(0, o.targetTP - o.deliveredTP)
	local remChoc = math.max(0, o.targetChoc - o.deliveredChoc)
	local remFruits = math.max(0, o.targetFruits - o.deliveredFruits)
	if remTP <= 0 and remChoc <= 0 and remFruits <= 0 then
		local doneMsg = string.format(
			"SELESAI! %s TP | %s Ch | %d Fr",
			formatInt(o.deliveredTP),
			formatInt(o.deliveredChoc),
			o.deliveredFruits
		)
		App.running = false
		App.order = nil
		updatePreviewAndControls()
		setStatus(doneMsg, "done")
	else
		setStatus(string.format("%s Sisa: %s TP | %s Ch | %d Fr", note, formatInt(remTP), formatInt(remChoc), remFruits), "active")
		updatePreviewAndControls()
	end
end

-- ── Listener Trade Remote & Popup ────────────────────────────────
table.insert(Runtime.connections, tradeRemote.OnClientEvent:Connect(function(action, data, extra1, extra2)
	if not isAlive() then return end

	if action == "state" and type(data) == "table" then
		if not App.running or not App.order then
			return
		end
		local partnerRef, partnerPlr = extractInviterRef(nil, data.partner, data.partnerName, extra1)
		local matches = (partnerPlr and partnerPlr.UserId == App.order.buyerUserId) or isTargetBuyerRef(partnerRef)
		if partnerPlr and not matches then
			warn(string.format("[BuyerTrade] Partner %s (%d) bukan buyer %s -> cancel!", partnerPlr.Name, partnerPlr.UserId, App.order.buyerName))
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
		if data.readyTheirs == true then
			App.batch.stateReadyTheirs = true
		end

		pushBatchOfferAndReady(data)
		return
	elseif action == "closed" then
		if not App.inTrade then
			return
		end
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
local function startOrder()
	refreshData()
	rebuildPlayerListUI()
	rebuildMutationListUI()

	local eval = evaluateInputs()
	if not eval.ok then
		updatePreviewAndControls()
		setStatus(eval.err, "error")
		return
	end

	local fruitQueue = {}
	local selectedMutCopy = {}
	for k, v in pairs(App.selectedMuts) do
		if v then selectedMutCopy[k] = true end
	end

	if eval.fruits > 0 then
		local cands = collectBackpackCandidates(selectedMutCopy)
		if #cands < eval.fruits then
			setStatus(string.format("Fruit Backpack kurang (%d < %d)", #cands, eval.fruits), "error")
			updatePreviewAndControls()
			return
		end
		for i = 1, eval.fruits do
			table.insert(fruitQueue, cands[i].key)
		end
	end

	App.order = {
		buyerUserId = eval.buyerPlr.UserId,
		buyerName = eval.buyerPlr.Name,
		targetTP = eval.tp,
		targetChoc = eval.choc,
		targetFruits = eval.fruits,
		selectedMuts = selectedMutCopy,
		fruitQueue = fruitQueue,
		deliveredTP = 0,
		deliveredChoc = 0,
		deliveredFruits = 0,
		deliveredFruitKeys = {},
		batchCounter = 0,
		retryCount = 0,
	}
	App.batch = nil
	App.running = true
	updatePreviewAndControls()
	setStatus("Memulai trade ke " .. eval.buyerPlr.Name .. "...", "active")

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
				setStatus("Buyer keluar dari server! Trade dihentikan.", "error")
				fullRefreshUI(false)
				break
			end

			local nb, err = createNextBatch()
			if nb == "done" then
				local o = App.order
				App.running = false
				App.order = nil
				fullRefreshUI(false)
				setStatus(string.format("SELESAI! %s TP | %s Ch | %d Fr", formatInt(o.deliveredTP), formatInt(o.deliveredChoc), o.deliveredFruits), "done")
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
			if not App.running or not isAlive() then
				break
			end
			if App.inTrade or App.verifying then
				continue
			end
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
					setStatus("Buyer tidak merespon request (" .. tostring(MAX_BATCH_RETRIES) .. "x).", "error")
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
end

-- ── Build GUI (Pearl White/Champagne Gold + Light Blue Glass) ────
local function createGui()
	local parent = getGuiParent()
	local old = parent:FindFirstChild(GUI_NAME)
	if old then pcall(function() old:Destroy() end) end
	local pg = LocalPlayer:FindFirstChild("PlayerGui")
	if pg then
		local oldP = pg:FindFirstChild(GUI_NAME)
		if oldP then pcall(function() oldP:Destroy() end) end
	end

	local sg = Instance.new("ScreenGui")
	sg.Name = GUI_NAME
	sg.ResetOnSpawn = false
	sg.IgnoreGuiInset = true
	sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	sg.Parent = parent

	local FULL_W, FULL_H = 304, 424
	local main = Instance.new("Frame")
	main.Name = "MainPanel"
	main.Size = UDim2.fromOffset(FULL_W, Runtime.minimized and 34 or FULL_H)
	if type(Runtime.guiPos) == "table" and tonumber(Runtime.guiPos.xs) then
		main.Position = UDim2.new(Runtime.guiPos.xs, Runtime.guiPos.xo, Runtime.guiPos.ys, Runtime.guiPos.yo)
	else
		main.Position = UDim2.fromOffset(22, 68)
	end
	main.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	main.BorderSizePixel = 0
	main.Active = true
	main.ClipsDescendants = true
	main.Parent = sg
	makeCorner(main, 12)

	local uiScale = Instance.new("UIScale")
	uiScale.Scale = math.clamp(tonumber(Runtime.guiScale) or 1.0, 0.72, 1.75)
	uiScale.Parent = main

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

	-- Header
	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, 34)
	header.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	header.BorderSizePixel = 0
	header.Active = true
	header.ZIndex = 2
	header.Parent = main
	makeCorner(header, 12)

	local hGrad = Instance.new("UIGradient")
	hGrad.Rotation = 90
	hGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0.0, Color3.fromRGB(232, 223, 203)),
		ColorSequenceKeypoint.new(1.0, Color3.fromRGB(216, 196, 153)),
	})
	hGrad.Parent = header

	local hFix = Instance.new("Frame")
	hFix.Size = UDim2.new(1, 0, 0, 12)
	hFix.Position = UDim2.new(0, 0, 1, -12)
	hFix.BackgroundColor3 = Color3.fromRGB(216, 196, 153)
	hFix.BorderSizePixel = 0
	hFix.ZIndex = 2
	hFix.Parent = header

	local hDiv = Instance.new("Frame")
	hDiv.Size = UDim2.new(1, 0, 0, 1)
	hDiv.Position = UDim2.new(0, 0, 1, -1)
	hDiv.BackgroundColor3 = Color3.fromRGB(186, 156, 96)
	hDiv.BackgroundTransparency = 0.45
	hDiv.BorderSizePixel = 0
	hDiv.ZIndex = 3
	hDiv.Parent = header

	local stateDot = Instance.new("Frame")
	stateDot.Size = UDim2.fromOffset(8, 8)
	stateDot.Position = UDim2.new(0, 11, 0.5, -4)
	stateDot.BackgroundColor3 = Color3.fromRGB(107, 142, 85)
	stateDot.BorderSizePixel = 0
	stateDot.ZIndex = 3
	stateDot.Parent = header
	makeCorner(stateDot, 8)
	UI.stateDot = stateDot

	local titleLbl = Instance.new("TextLabel")
	titleLbl.Size = UDim2.new(1, -110, 1, 0)
	titleLbl.Position = UDim2.fromOffset(25, 0)
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Enum.Font.GothamBold
	titleLbl.Text = "AUTO TRADE BUYER"
	titleLbl.TextColor3 = Color3.fromRGB(56, 45, 28)
	titleLbl.TextSize = 11
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.ZIndex = 3
	titleLbl.Parent = header

	local function makeHeaderBtn(txt, xOff)
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(22, 20)
		b.Position = UDim2.new(1, xOff, 0.5, -10)
		b.ZIndex = 4
		makeCorner(b, 6)
		styleGlassButton(b, "blueSoft", txt, 12)
		b.Parent = header
		return b
	end

	local zoomOutBtn = makeHeaderBtn("-", -78)
	local zoomInBtn = makeHeaderBtn("+", -52)
	local minBtn = makeHeaderBtn(Runtime.minimized and "□" or "_", -26)

	local body = Instance.new("Frame")
	body.Size = UDim2.new(1, -18, 1, -44)
	body.Position = UDim2.fromOffset(9, 40)
	body.BackgroundTransparency = 1
	body.Visible = not Runtime.minimized
	body.ZIndex = 2
	body.Parent = main

	local function makeSectionLabel(txt, yPos, w)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(w or 0.7, 0, 0, 14)
		l.Position = UDim2.fromOffset(2, yPos)
		l.BackgroundTransparency = 1
		l.Font = Enum.Font.GothamBold
		l.Text = txt
		l.TextColor3 = Color3.fromRGB(108, 88, 54)
		l.TextSize = 9
		l.TextXAlignment = Enum.TextXAlignment.Left
		l.ZIndex = 3
		l.Parent = body
		return l
	end

	-- Section 1: Buyer in Server
	makeSectionLabel("BUYER DI SERVER", 0, 0.65)
	local playerCountLbl = Instance.new("TextLabel")
	playerCountLbl.Size = UDim2.new(0.35, -2, 0, 14)
	playerCountLbl.Position = UDim2.new(0.65, 0, 0, 0)
	playerCountLbl.BackgroundTransparency = 1
	playerCountLbl.Font = Enum.Font.GothamBold
	playerCountLbl.Text = "0 player"
	playerCountLbl.TextColor3 = Color3.fromRGB(122, 102, 68)
	playerCountLbl.TextSize = 9
	playerCountLbl.TextXAlignment = Enum.TextXAlignment.Right
	playerCountLbl.ZIndex = 3
	playerCountLbl.Parent = body
	UI.playerCountLbl = playerCountLbl

	local pCard = Instance.new("Frame")
	pCard.Size = UDim2.new(1, 0, 0, 62)
	pCard.Position = UDim2.fromOffset(0, 15)
	pCard.BackgroundColor3 = Color3.fromRGB(249, 245, 236)
	pCard.BorderSizePixel = 0
	pCard.ZIndex = 2
	pCard.Parent = body
	makeCorner(pCard, 8)
	local pcStroke = Instance.new("UIStroke", pCard)
	pcStroke.Color = Color3.fromRGB(205, 180, 126)
	pcStroke.Thickness = 1

	local playerScroll = Instance.new("ScrollingFrame")
	playerScroll.Size = UDim2.new(1, -6, 1, -6)
	playerScroll.Position = UDim2.fromOffset(3, 3)
	playerScroll.BackgroundTransparency = 1
	playerScroll.BorderSizePixel = 0
	playerScroll.ScrollBarThickness = 3
	playerScroll.ScrollBarImageColor3 = Color3.fromRGB(110, 180, 232)
	playerScroll.CanvasSize = UDim2.fromOffset(0, 0)
	playerScroll.ZIndex = 3
	playerScroll.Parent = pCard
	UI.playerScroll = playerScroll

	-- Section 2: Item & Jumlah
	makeSectionLabel("ITEM & JUMLAH (TULIS ANGKA PENUH)", 83, 1.0)

	local function makeItemRow(yPos, titleTxt, placeholder, onToggle, onMax)
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, 0, 0, 34)
		row.Position = UDim2.fromOffset(0, yPos)
		row.BackgroundColor3 = Color3.fromRGB(249, 245, 236)
		row.BorderSizePixel = 0
		row.ZIndex = 2
		row.Parent = body
		makeCorner(row, 8)
		local rs = Instance.new("UIStroke", row)
		rs.Color = Color3.fromRGB(205, 180, 126)
		rs.Thickness = 1

		local chk = Instance.new("TextButton")
		chk.Size = UDim2.fromOffset(22, 22)
		chk.Position = UDim2.new(0, 6, 0.5, -11)
		chk.ZIndex = 4
		makeCorner(chk, 6)
		styleGlassButton(chk, "cream", "", 12)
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
		tLbl.Size = UDim2.fromOffset(96, 15)
		tLbl.Position = UDim2.fromOffset(34, 3)
		tLbl.BackgroundTransparency = 1
		tLbl.Font = Enum.Font.GothamBold
		tLbl.Text = titleTxt
		tLbl.TextColor3 = Color3.fromRGB(48, 39, 24)
		tLbl.TextSize = 10
		tLbl.TextXAlignment = Enum.TextXAlignment.Left
		tLbl.ZIndex = 3
		tLbl.Parent = row

		local sLbl = Instance.new("TextLabel")
		sLbl.Size = UDim2.fromOffset(102, 13)
		sLbl.Position = UDim2.fromOffset(34, 17)
		sLbl.BackgroundTransparency = 1
		sLbl.Font = Enum.Font.GothamMedium
		sLbl.Text = "Stok: 0"
		sLbl.TextColor3 = Color3.fromRGB(122, 102, 68)
		sLbl.TextSize = 9
		sLbl.TextXAlignment = Enum.TextXAlignment.Left
		sLbl.TextTruncate = Enum.TextTruncate.AtEnd
		sLbl.ZIndex = 3
		sLbl.Parent = row

		local box = Instance.new("TextBox")
		box.Size = UDim2.new(1, -180, 0, 22)
		box.Position = UDim2.new(0, 134, 0.5, -11)
		box.BackgroundColor3 = Color3.fromRGB(244, 238, 225)
		box.BorderSizePixel = 0
		box.Font = Enum.Font.GothamBold
		box.PlaceholderText = placeholder
		box.PlaceholderColor3 = Color3.fromRGB(156, 138, 108)
		box.Text = ""
		box.TextColor3 = Color3.fromRGB(48, 39, 24)
		box.TextSize = 10
		box.ClearTextOnFocus = false
		box.ZIndex = 3
		box.Parent = row
		makeCorner(box, 6)
		local bs = Instance.new("UIStroke", box)
		bs.Color = Color3.fromRGB(196, 172, 122)
		bs.Thickness = 1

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

	local tpCheck, tpStockLbl, tpBox = makeItemRow(98, "TimePoints", "Jumlah TP", function()
		App.useTP = not App.useTP
	end, function(box)
		refreshData()
		App.useTP = App.scan.tp > 0
		box.Text = tostring(App.scan.tp)
	end)
	UI.tpCheck, UI.tpStockLbl, UI.tpBox = tpCheck, tpStockLbl, tpBox

	local chocCheck, chocStockLbl, chocBox = makeItemRow(136, "Chocolate", "Jumlah Choc", function()
		App.useChoc = not App.useChoc
	end, function(box)
		refreshData()
		App.useChoc = App.scan.choc > 0
		box.Text = tostring(App.scan.choc)
	end)
	UI.chocCheck, UI.chocStockLbl, UI.chocBox = chocCheck, chocStockLbl, chocBox

	local fruitCheck, fruitStockLbl, fruitBox = makeItemRow(174, "Fruits", "Jml Fruit", function()
		App.useFruits = not App.useFruits
	end, function(box)
		refreshData()
		local fStock = getSelectedFruitStock()
		if fStock <= 0 and not hasAnyKey(App.selectedMuts) then
			setStatus("Pilih Fruits Mutation dulu!", "warn")
			return
		end
		App.useFruits = fStock > 0
		box.Text = tostring(fStock)
		rebuildMutationListUI()
	end)
	UI.fruitCheck, UI.fruitStockLbl, UI.fruitBox = fruitCheck, fruitStockLbl, fruitBox

	-- Auto-centang baris jika user mengetik angka > 0
	for _, info in ipairs({
		{ box = tpBox, field = "useTP" },
		{ box = chocBox, field = "useChoc" },
		{ box = fruitBox, field = "useFruits" },
	}) do
		info.box:GetPropertyChangedSignal("Text"):Connect(function()
			if App.running then return end
			local n, ok = parseExactInteger(info.box.Text)
			if ok and n and n > 0 then
				App[info.field] = true
			elseif trimStr(info.box.Text) == "" then
				App[info.field] = false
			end
			updatePreviewAndControls()
		end)
	end

	-- Section 3: Fruits Mutation (auto Backpack)
	makeSectionLabel("MUTATION (AUTO BACKPACK)", 216, 0.68)

	local allMutBtn = Instance.new("TextButton")
	allMutBtn.Size = UDim2.fromOffset(36, 16)
	allMutBtn.Position = UDim2.new(1, -68, 0, 214)
	allMutBtn.ZIndex = 4
	makeCorner(allMutBtn, 5)
	styleGlassButton(allMutBtn, "blueSoft", "ALL", 9)
	allMutBtn.Parent = body
	allMutBtn.MouseButton1Click:Connect(function()
		if App.running then return end
		for _, e in ipairs(App.scan.mutList) do
			App.selectedMuts[e.key] = true
		end
		App.scan.equippedCount = getEquippedMatchingCount()
		rebuildMutationListUI()
		updatePreviewAndControls()
	end)

	local clrMutBtn = Instance.new("TextButton")
	clrMutBtn.Size = UDim2.fromOffset(26, 16)
	clrMutBtn.Position = UDim2.new(1, -28, 0, 214)
	clrMutBtn.ZIndex = 4
	makeCorner(clrMutBtn, 5)
	styleGlassButton(clrMutBtn, "cream", "0", 9)
	clrMutBtn.Parent = body
	clrMutBtn.MouseButton1Click:Connect(function()
		if App.running then return end
		App.selectedMuts = {}
		App.scan.equippedCount = getEquippedMatchingCount()
		rebuildMutationListUI()
		updatePreviewAndControls()
	end)

	local mCard = Instance.new("Frame")
	mCard.Size = UDim2.new(1, 0, 0, 62)
	mCard.Position = UDim2.fromOffset(0, 233)
	mCard.BackgroundColor3 = Color3.fromRGB(249, 245, 236)
	mCard.BorderSizePixel = 0
	mCard.ZIndex = 2
	mCard.Parent = body
	makeCorner(mCard, 8)
	local mcStroke = Instance.new("UIStroke", mCard)
	mcStroke.Color = Color3.fromRGB(205, 180, 126)
	mcStroke.Thickness = 1

	local mutScroll = Instance.new("ScrollingFrame")
	mutScroll.Size = UDim2.new(1, -6, 1, -6)
	mutScroll.Position = UDim2.fromOffset(3, 3)
	mutScroll.BackgroundTransparency = 1
	mutScroll.BorderSizePixel = 0
	mutScroll.ScrollBarThickness = 3
	mutScroll.ScrollBarImageColor3 = Color3.fromRGB(110, 180, 232)
	mutScroll.CanvasSize = UDim2.fromOffset(0, 0)
	mutScroll.ZIndex = 3
	mutScroll.Parent = mCard
	UI.mutScroll = mutScroll

	-- Preview & Status Box
	local infoBox = Instance.new("Frame")
	infoBox.Size = UDim2.new(1, 0, 0, 40)
	infoBox.Position = UDim2.fromOffset(0, 302)
	infoBox.BackgroundColor3 = Color3.fromRGB(246, 241, 230)
	infoBox.BorderSizePixel = 0
	infoBox.ZIndex = 2
	infoBox.Parent = body
	makeCorner(infoBox, 8)
	local ibStroke = Instance.new("UIStroke", infoBox)
	ibStroke.Color = Color3.fromRGB(205, 180, 126)
	ibStroke.Thickness = 1

	local previewLbl = Instance.new("TextLabel")
	previewLbl.Size = UDim2.new(1, -12, 0, 17)
	previewLbl.Position = UDim2.fromOffset(6, 3)
	previewLbl.BackgroundTransparency = 1
	previewLbl.Font = Enum.Font.GothamBold
	previewLbl.Text = "Plan: belum diisi"
	previewLbl.TextColor3 = Color3.fromRGB(122, 102, 68)
	previewLbl.TextSize = 9
	previewLbl.TextXAlignment = Enum.TextXAlignment.Left
	previewLbl.TextTruncate = Enum.TextTruncate.AtEnd
	previewLbl.ZIndex = 3
	previewLbl.Parent = infoBox
	UI.previewLbl = previewLbl

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -12, 0, 16)
	statusLbl.Position = UDim2.fromOffset(6, 20)
	statusLbl.BackgroundTransparency = 1
	statusLbl.Font = Enum.Font.GothamMedium
	statusLbl.Text = App.statusText
	statusLbl.TextColor3 = Color3.fromRGB(78, 64, 41)
	statusLbl.TextSize = 10
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statusLbl.ZIndex = 3
	statusLbl.Parent = infoBox
	UI.statusLbl = statusLbl

	-- Action Buttons (Light Blue Glass!)
	local refreshBtn = Instance.new("TextButton")
	refreshBtn.Size = UDim2.new(0.36, -4, 0, 32)
	refreshBtn.Position = UDim2.fromOffset(0, 348)
	refreshBtn.ZIndex = 4
	makeCorner(refreshBtn, 9)
	styleGlassButton(refreshBtn, "blueSoft", "REFRESH", 10)
	refreshBtn.Parent = body
	refreshBtn.MouseButton1Click:Connect(function()
		fullRefreshUI(true)
	end)

	local startBtn = Instance.new("TextButton")
	startBtn.Size = UDim2.new(0.64, -2, 0, 32)
	startBtn.Position = UDim2.new(0.36, 2, 0, 348)
	startBtn.ZIndex = 4
	makeCorner(startBtn, 9)
	styleGlassButton(startBtn, "blue", "START TRADE", 11)
	startBtn.Parent = body
	UI.startBtn = startBtn
	startBtn.MouseButton1Click:Connect(function()
		if App.running then
			stopOrder("Dihentikan manual oleh user", "warn")
		else
			startOrder()
		end
	end)

	-- Resize Handle
	local resizeHandle = Instance.new("TextLabel")
	resizeHandle.Size = UDim2.fromOffset(18, 18)
	resizeHandle.Position = UDim2.new(1, -18, 1, -18)
	resizeHandle.BackgroundTransparency = 1
	resizeHandle.Font = Enum.Font.GothamBold
	resizeHandle.Text = "◢"
	resizeHandle.TextColor3 = Color3.fromRGB(158, 128, 72)
	resizeHandle.TextSize = 11
	resizeHandle.Active = true
	resizeHandle.Visible = not Runtime.minimized
	resizeHandle.ZIndex = 6
	resizeHandle.Parent = main

	-- Header controls
	zoomOutBtn.MouseButton1Click:Connect(function()
		local s = math.clamp(uiScale.Scale - 0.1, 0.72, 1.75)
		uiScale.Scale = s
		Runtime.guiScale = s
	end)
	zoomInBtn.MouseButton1Click:Connect(function()
		local s = math.clamp(uiScale.Scale + 0.1, 0.72, 1.75)
		uiScale.Scale = s
		Runtime.guiScale = s
	end)
	minBtn.MouseButton1Click:Connect(function()
		Runtime.minimized = not Runtime.minimized
		body.Visible = not Runtime.minimized
		resizeHandle.Visible = not Runtime.minimized
		main.Size = UDim2.fromOffset(FULL_W, Runtime.minimized and 34 or FULL_H)
		styleGlassButton(minBtn, "blueSoft", Runtime.minimized and "□" or "_", 12)
	end)

	-- Drag & Resize (PC + Mobile Touch)
	local dragging, dragStart, startPos = false, nil, nil
	local resizing, resizeStart, resizeStartScale = false, nil, 1.0

	table.insert(Runtime.connections, header.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
		end
	end))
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
			local d = input.Position - dragStart
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		elseif resizing and resizeStart then
			local d = input.Position - resizeStart
			local nextS = math.clamp(resizeStartScale + ((d.X + d.Y) * 0.5 / 190), 0.72, 1.75)
			uiScale.Scale = nextS
			Runtime.guiScale = nextS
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
		end
		resizing = false
	end))
end

-- Auto-watch player popup saat running
local pGui = LocalPlayer:WaitForChild("PlayerGui")
table.insert(Runtime.connections, pGui.DescendantAdded:Connect(function(desc)
	if App.running and desc:IsA("GuiObject") and isAlive() then
		task.defer(scanAndHandlePopup)
	end
end))

createGui()
fullRefreshUI(false)
setStatus("Siap — pilih buyer & isi jumlah", "idle")
