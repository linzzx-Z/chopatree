-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER (START/STOP GUI + WALK & TRADE)
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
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

local autoTradeRunning = false
local inTrade = false
local activePartner = nil
local activePartnerName = nil
local lastPoints = 0
local lastChocolate = 0
local sentReady = false
local triedCooldown = {}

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

local function createReceiverGui()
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
	frame.Size = UDim2.new(0, 276, 0, 104)
	frame.Position = UDim2.new(0, 12, 0.5, -52)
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
	title.Size = UDim2.new(1, -16, 0, 18)
	title.Position = UDim2.new(0, 8, 0, 4)
	title.BackgroundTransparency = 1
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Font = Enum.Font.GothamBold
	title.TextSize = 11
	title.TextColor3 = Color3.fromRGB(156, 163, 175)
	title.Text = "JOB ID: " .. (game.JobId ~= "" and game.JobId or "N/A")
	title.Parent = frame

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Name = "ToggleAutoTradeBtn"
	toggleBtn.Size = UDim2.new(1, -16, 0, 28)
	toggleBtn.Position = UDim2.new(0, 8, 0, 26)
	toggleBtn.BackgroundColor3 = Color3.fromRGB(22, 163, 74)
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 12
	toggleBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	toggleBtn.Text = "START AUTO TRADE"
	toggleBtn.Parent = frame

	local toggleCorner = Instance.new("UICorner")
	toggleCorner.CornerRadius = UDim.new(0, 6)
	toggleCorner.Parent = toggleBtn

	local copyBtn = Instance.new("TextButton")
	copyBtn.Name = "CopyJobIdBtn"
	copyBtn.Size = UDim2.new(1, -16, 0, 28)
	copyBtn.Position = UDim2.new(0, 8, 0, 60)
	copyBtn.BackgroundColor3 = Color3.fromRGB(37, 99, 235)
	copyBtn.BorderSizePixel = 0
	copyBtn.Font = Enum.Font.GothamBold
	copyBtn.TextSize = 12
	copyBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	copyBtn.Text = "Copy Job ID"
	copyBtn.Parent = frame

	local copyCorner = Instance.new("UICorner")
	copyCorner.CornerRadius = UDim.new(0, 6)
	copyCorner.Parent = copyBtn

	local function refreshToggleVisual()
		if autoTradeRunning then
			toggleBtn.Text = "STOP AUTO TRADE (RUNNING)"
			toggleBtn.BackgroundColor3 = Color3.fromRGB(220, 38, 38)
		else
			toggleBtn.Text = "START AUTO TRADE"
			toggleBtn.BackgroundColor3 = Color3.fromRGB(22, 163, 74)
		end
	end

	toggleBtn.MouseButton1Click:Connect(function()
		autoTradeRunning = not autoTradeRunning
		table.clear(triedCooldown)
		if not autoTradeRunning then
			inTrade = false
			local char = LocalPlayer.Character
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			local root = char and char:FindFirstChild("HumanoidRootPart")
			if hum and root then
				pcall(function()
					hum:MoveTo(root.Position)
				end)
			end
		end
		refreshToggleVisual()
		print("[Receiver] Auto Trade:", autoTradeRunning and "STARTED" or "STOPPED")
	end)

	copyBtn.MouseButton1Click:Connect(function()
		local jid = tostring(game.JobId)
		if type(copyFunc) == "function" and jid ~= "" then
			pcall(copyFunc, jid)
			copyBtn.Text = "Copied!"
			copyBtn.BackgroundColor3 = Color3.fromRGB(22, 163, 74)
			print("[Receiver] Copied JobId: " .. jid)
		else
			copyBtn.Text = "Clipboard N/A"
			copyBtn.BackgroundColor3 = Color3.fromRGB(185, 28, 28)
		end
		task.wait(1.2)
		copyBtn.Text = "Copy Job ID"
		copyBtn.BackgroundColor3 = Color3.fromRGB(37, 99, 235)
	end)

	game:GetPropertyChangedSignal("JobId"):Connect(function()
		title.Text = "JOB ID: " .. (game.JobId ~= "" and game.JobId or "N/A")
		logJobId("JobId berubah")
	end)
end

createReceiverGui()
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

local function isTargetAllowed(player)
	if not player or player == LocalPlayer then
		return false
	end
	if #ALLOWED_SENDERS == 0 then
		return true
	end
	for _, entry in ipairs(ALLOWED_SENDERS) do
		local s = tostring(entry)
		if tonumber(s) == player.UserId or string.lower(s) == string.lower(player.Name) then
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

local function sendWebhook(titleLabel, amount, holding, senderName)
	if WEBHOOK_URL == "" or amount <= 0 or not requestFunc then
		return
	end

	local payload = {
		["embeds"] = {{
			["title"] = "📥 TRADE RECEIVED: " .. titleLabel .. "!",
			["color"] = 3066993,
			["description"] = string.format(
				"**Sender:** `%s`\n**Receiver:** `%s`\n**Received:** `%s (x%s)`\n**Now Holding:** `%s`",
				senderName or "Unknown",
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

local function getRoot(char)
	return char and (char:FindFirstChild("HumanoidRootPart") or char:FindFirstChildWhichIsA("BasePart"))
end

local function walkToPlayer(targetPlayer)
	if not autoTradeRunning or not targetPlayer or not targetPlayer.Parent then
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
			if not autoTradeRunning or inTrade or not targetPlayer.Parent then
				return false
			end
			if os.clock() > deadline then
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
			while not moved and (os.clock() - stepStart) < 2.5 and autoTradeRunning and not inTrade do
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
		while not moved and (os.clock() - stepStart) < 3 and autoTradeRunning and not inTrade do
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
		if activePartner or activePartnerName then
			local partnerPlayer = resolvePlayer(activePartner)
			local senderName = (partnerPlayer and partnerPlayer.Name) or activePartnerName or tostring(activePartner)
			if not partnerPlayer or isTargetAllowed(partnerPlayer) then
				if hasStat("TimePoints") and lastPoints > 0 then
					sendWebhook("TimePoints", lastPoints, getHolding("TimePoints"), senderName)
				end
				if hasStat("Chocholate") and lastChocolate > 0 then
					sendWebhook("Chocholate", lastChocolate, getHolding("Chocholate"), senderName)
				end
			end
		end
		inTrade = false
		activePartner = nil
		activePartnerName = nil
		lastPoints = 0
		lastChocolate = 0
		sentReady = false
	end
end)

Players.PlayerRemoving:Connect(function(plr)
	triedCooldown[plr.UserId] = nil
	if activePartner == plr.UserId or activePartner == plr or activePartnerName == plr.Name then
		inTrade = false
		activePartner = nil
		activePartnerName = nil
		lastPoints = 0
		lastChocolate = 0
		sentReady = false
	end
end)

task.spawn(function()
	while true do
		if autoTradeRunning and not inTrade then
			local foundCandidate = false
			for _, plr in ipairs(Players:GetPlayers()) do
				if not autoTradeRunning or inTrade then break end
				if isTargetAllowed(plr) then
					foundCandidate = true
					local lastTry = triedCooldown[plr.UserId] or 0
					if (os.clock() - lastTry) > 3 then
						triedCooldown[plr.UserId] = os.clock()
						if walkToPlayer(plr) and autoTradeRunning and not inTrade then
							sendTradeRequestTo(plr)
							local waitStart = os.clock()
							while autoTradeRunning and not inTrade and (os.clock() - waitStart) < 2.5 do
								task.wait(0.1)
							end
							local tradeStart = os.clock()
							while autoTradeRunning and inTrade and (os.clock() - tradeStart) < 20 do
								task.wait(0.1)
							end
							if inTrade and (os.clock() - tradeStart) >= 20 then
								inTrade = false
								sentReady = false
							end
						end
					end
				end
			end

			-- Jika semua player baru saja dicoba dalam siklus singkat, reset cooldown agar tidak diem menunggu lama
			if not foundCandidate then
				task.wait(0.5)
			else
				local anyReady = false
				for _, plr in ipairs(Players:GetPlayers()) do
					if isTargetAllowed(plr) and (os.clock() - (triedCooldown[plr.UserId] or 0)) <= 3 then
						anyReady = true
						break
					end
				end
				if anyReady then
					table.clear(triedCooldown)
				end
			end
		end
		task.wait(0.2)
	end
end)
