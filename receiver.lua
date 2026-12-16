-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().ReceiverConfig or {}

local WEBHOOK_URL = Config.Webhook or ""
local AUTO_TRADE = Config.AutoTrade or {}
local ALLOWED_SENDERS = Config.AllowedSenders or {}
local AUTO_ACCEPT = (Config.AutoAccept ~= false)
local FPS_CAP = Config.FpsCap or 5

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
end

local requestFunc = (syn and syn.request) or (http and http.request) or http_request or (fluxus and fluxus.request) or request
local copyFunc = setclipboard or toclipboard or set_clipboard or (Clipboard and Clipboard.set)

local function logJobId(prefix)
	local jid = tostring(game.JobId)
	if jid == "" then
		jid = "Studio/Local"
	end
	print(string.format("[Receiver] %s | JobId: %s | Players: %d",
		prefix or "Aktif",
		jid,
		#Players:GetPlayers()
	))
end

local function createJobIdGui()
	local parentGui = nil
	pcall(function()
		parentGui = CoreGui
	end)
	if not parentGui then
		parentGui = LocalPlayer:WaitForChild("PlayerGui")
	end

	local oldGui = parentGui:FindFirstChild("ReceiverJobIdGui")
	if oldGui then
		oldGui:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ReceiverJobIdGui"
	gui.ResetOnSpawn = false
	gui.Parent = parentGui

	local frame = Instance.new("Frame")
	frame.Name = "MainFrame"
	frame.Size = UDim2.new(0, 270, 0, 68)
	frame.Position = UDim2.new(0, 12, 0.5, -34)
	frame.BackgroundColor3 = Color3.fromRGB(22, 24, 28)
	frame.BorderSizePixel = 0
	frame.Active = true
	frame.Draggable = true
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(55, 65, 81)
	stroke.Thickness = 1
	stroke.Parent = frame

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -16, 0, 20)
	title.Position = UDim2.new(0, 8, 0, 4)
	title.BackgroundTransparency = 1
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Font = Enum.Font.GothamBold
	title.TextSize = 11
	title.TextColor3 = Color3.fromRGB(156, 163, 175)
	title.Text = "JOB ID: " .. (game.JobId ~= "" and game.JobId or "N/A")
	title.Parent = frame

	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(1, -16, 0, 28)
	btn.Position = UDim2.new(0, 8, 0, 30)
	btn.BackgroundColor3 = Color3.fromRGB(37, 99, 235)
	btn.BorderSizePixel = 0
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 12
	btn.TextColor3 = Color3.fromRGB(255, 255, 255)
	btn.Text = "Copy Job ID"
	btn.Parent = frame

	local btnCorner = Instance.new("UICorner")
	btnCorner.CornerRadius = UDim.new(0, 6)
	btnCorner.Parent = btn

	btn.MouseButton1Click:Connect(function()
		local jid = tostring(game.JobId)
		if type(copyFunc) == "function" and jid ~= "" then
			pcall(copyFunc, jid)
			btn.Text = "Copied!"
			btn.BackgroundColor3 = Color3.fromRGB(22, 163, 74)
			print("[Receiver] Copied JobId: " .. jid)
		else
			btn.Text = "Clipboard N/A"
			btn.BackgroundColor3 = Color3.fromRGB(185, 28, 28)
		end
		task.wait(1.2)
		btn.Text = "Copy Job ID"
		btn.BackgroundColor3 = Color3.fromRGB(37, 99, 235)
	end)

	game:GetPropertyChangedSignal("JobId"):Connect(function()
		title.Text = "JOB ID: " .. (game.JobId ~= "" and game.JobId or "N/A")
		logJobId("JobId berubah")
	end)
end

createJobIdGui()
logJobId("Aktif")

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

local function isAllowed(ref)
	if #ALLOWED_SENDERS == 0 then
		return true
	end
	local p = resolvePlayer(ref)
	local pId = p and p.UserId or tonumber(ref)
	local pName = p and string.lower(p.Name) or string.lower(tostring(ref))

	for _, entry in ipairs(ALLOWED_SENDERS) do
		local s = tostring(entry)
		if (pId and tonumber(s) == pId) or (pName ~= "" and string.lower(s) == pName) then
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

local function sendWebhook(titleLabel, amount, holding)
	if WEBHOOK_URL == "" or amount <= 0 or not requestFunc then
		return
	end

	local payload = {
		["embeds"] = {{
			["title"] = "📥 TRADE RECEIVED: " .. titleLabel .. "!",
			["color"] = 3066993,
			["description"] = string.format(
				"**Receiver:** `%s`\n**Received:** `%s (x%s)`\n**Now Holding:** `%s`",
				LocalPlayer.Name,
				titleLabel,
				tostring(amount),
				tostring(holding)
			),
			["footer"] = {
				["text"] = "Chop a Tree Auto Trade • " .. LocalPlayer.Name
			},
			["timestamp"] = DateTime.now():ToIsoDate()
		}}
	}

	pcall(function()
		requestFunc({
			Url = WEBHOOK_URL,
			Method = "POST",
			Headers = { ["Content-Type"] = "application/json" },
			Body = HttpService:JSONEncode(payload)
		})
	end)
end

local remotesFolder = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes")
local tradeRemote = remotesFolder:WaitForChild("Trade")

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

local function scanAndAcceptPopup()
	local pGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not pGui then return false end

	-- Cari teks "wants to trade!" atau tombol Accept yang aktif di layar
	local hasTradePrompt = false
	for _, obj in ipairs(pGui:GetDescendants()) do
		if obj:IsA("TextLabel") and isTrulyVisible(obj) then
			if string.find(string.lower(obj.Text), "wants to trade", 1, true) then
				hasTradePrompt = true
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
			if string.find(combined, "accept", 1, true) and not string.find(combined, "decline", 1, true) then
				if hasTradePrompt or string.lower(labelText) == "accept" then
					clickButtonAllSignals(obj)
					return true
				end
			end
		end
	end
	return false
end

local activePartner = nil
local lastPoints = 0
local lastChocolate = 0
local sentReady = false

-- Pantau langsung setiap GUI baru / perubahan visibility di PlayerGui (instan tanpa polling lambat)
local pGui = LocalPlayer:WaitForChild("PlayerGui")
pGui.DescendantAdded:Connect(function(desc)
	if not AUTO_ACCEPT then return end
	if desc:IsA("GuiObject") then
		task.defer(scanAndAcceptPopup)
	end
end)

task.spawn(function()
	while AUTO_ACCEPT do
		scanAndAcceptPopup()
		task.wait(0.2)
	end
end)

tradeRemote.OnClientEvent:Connect(function(action, data, extra)
	if action == "state" and type(data) == "table" then
		local partnerId = data.partner
		if partnerId and not isAllowed(partnerId) then
			pcall(function()
				tradeRemote:FireServer("cancel")
			end)
			return
		end

		activePartner = partnerId
		local theirs = data.theirs or {}
		local pts = tonumber(theirs.points) or 0
		local choc = tonumber(theirs.chocolate) or 0

		if pts > 0 then lastPoints = pts end
		if choc > 0 then lastChocolate = choc end

		if AUTO_ACCEPT and not data.readyMine and not sentReady then
			local validOffer = (hasStat("TimePoints") and pts > 0) or (hasStat("Chocholate") and choc > 0)
			if validOffer then
				sentReady = true
				pcall(function()
					tradeRemote:FireServer("ready", true, {
						chocolate = 0,
						points = 0
					})
				end)
			end
		end
		return
	elseif action == "closed" then
		if activePartner and isAllowed(activePartner) then
			if hasStat("TimePoints") and lastPoints > 0 then
				sendWebhook("TimePoints", lastPoints, getHolding("TimePoints"))
			end
			if hasStat("Chocholate") and lastChocolate > 0 then
				sendWebhook("Chocholate", lastChocolate, getHolding("Chocholate"))
			end
		end
		activePartner = nil
		lastPoints = 0
		lastChocolate = 0
		sentReady = false
		return
	end

	-- Event selain "state" dan "closed" (misal invite / request masuk)
	print("[Receiver] Trade event masuk:", tostring(action), tostring(data), tostring(extra))
	local senderCandidate = (type(data) == "table" and (data.sender or data.from or data.partner or data.userId or data.player)) or data or action
	local senderPlayer = resolvePlayer(senderCandidate)

	if senderCandidate and not isAllowed(senderCandidate) then
		pcall(function()
			tradeRemote:FireServer("decline", senderPlayer or senderCandidate)
			tradeRemote:FireServer("cancel")
		end)
		return
	end

	if AUTO_ACCEPT then
		scanAndAcceptPopup()
		pcall(function()
			if senderPlayer then
				tradeRemote:FireServer("accept", senderPlayer)
				tradeRemote:FireServer("accept", senderPlayer.UserId)
			end
			if data ~= nil then
				tradeRemote:FireServer("accept", data)
			end
			tradeRemote:FireServer("accept")
		end)
	end
end)
