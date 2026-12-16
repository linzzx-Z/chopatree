-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local HttpService = game:GetService("HttpService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().ReceiverConfig or {}

local WEBHOOK_URL = Config.Webhook or ""
local AUTO_TRADE = Config.AutoTrade or { "TimePoints", "Chocholate" }
local ALLOWED_SENDERS = Config.AllowedSenders or {}
local AUTO_ACCEPT = (Config.AutoAccept ~= false)
local MAX_PLAYERS = Config.MaxPlayers or 3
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
	print(string.format("[Receiver] %s | JobId: %s | Players: %d/%d",
		prefix or "Aktif",
		jid,
		#Players:GetPlayers(),
		MAX_PLAYERS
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
	for _, item in ipairs(AUTO_TRADE) do
		if string.lower(tostring(item)) == string.lower(name) then
			return true
		end
	end
	return false
end

local function isAllowed(userId)
	if #ALLOWED_SENDERS == 0 then
		return true
	end
	local p = Players:GetPlayerByUserId(userId)
	local pName = p and string.lower(p.Name) or ""
	for _, entry in ipairs(ALLOWED_SENDERS) do
		local s = tostring(entry)
		if tonumber(s) == tonumber(userId) or (pName ~= "" and string.lower(s) == pName) then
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

local hopping = false
local function checkServerCount()
	if hopping or #Players:GetPlayers() <= MAX_PLAYERS then
		return false
	end
	hopping = true
	logJobId("Server penuh (> " .. tostring(MAX_PLAYERS) .. "), hop server")

	local candidates = {}
	local ok, res = pcall(function()
		local url = string.format("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100", game.PlaceId)
		return HttpService:JSONDecode(game:HttpGet(url))
	end)

	if ok and res and type(res.data) == "table" then
		for _, srv in ipairs(res.data) do
			local playing = tonumber(srv.playing) or 999
			local maxP = tonumber(srv.maxPlayers) or 99
			if srv.id ~= game.JobId and playing < maxP and playing < MAX_PLAYERS then
				table.insert(candidates, srv.id)
			end
		end
	end

	if #candidates > 0 then
		pcall(function()
			TeleportService:TeleportToPlaceInstance(game.PlaceId, candidates[math.random(1, #candidates)], LocalPlayer)
		end)
	else
		pcall(function()
			TeleportService:Teleport(game.PlaceId, LocalPlayer)
		end)
	end
	return true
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

if checkServerCount() then
	return
end

Players.PlayerAdded:Connect(function()
	task.wait()
	checkServerCount()
end)

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local activePartner = nil
local lastPoints = 0
local lastChocolate = 0
local sentReady = false

tradeRemote.OnClientEvent:Connect(function(action, data)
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
	end
end)
