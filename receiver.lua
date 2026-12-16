-- ═══════════════════════════════════════════════════
-- AUTO TRADE RECEIVER (WALK TO PLAYERS & SEND TRADE)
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
	local myChar = LocalPlayer.Character or LocalPlayer.CharacterAdded:Wait()
	local myHum = myChar:WaitForChild("Humanoid")
	local myRoot = getRoot(myChar)
	local targetChar = targetPlayer.Character
	local targetRoot = targetChar and getRoot(targetChar)

	if not myRoot or not targetRoot then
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

	if ok and path.Status == Enum.PathStatus.Success then
		for _, wp in ipairs(path:GetWaypoints()) do
			if not targetPlayer.Parent then
				return false
			end
			targetChar = targetPlayer.Character
			targetRoot = targetChar and getRoot(targetChar)
			if not targetRoot then
				return false
			end
			if (myRoot.Position - targetRoot.Position).Magnitude <= 6 then
				return true
			end

			myHum:MoveTo(wp.Position)
			if wp.Action == Enum.PathWaypointAction.Jump then
				myHum.Jump = true
			end
			myHum.MoveToFinished:Wait()
		end
	else
		myHum:MoveTo(targetRoot.Position)
		myHum.MoveToFinished:Wait()
	end

	myRoot = getRoot(LocalPlayer.Character)
	targetRoot = getRoot(targetPlayer.Character)
	return (myRoot and targetRoot and (myRoot.Position - targetRoot.Position).Magnitude <= 8) or false
end

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local function sendTradeRequestTo(targetPlayer)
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

	if not triggeredPrompt then
		pcall(function()
			tradeRemote:FireServer("request", targetPlayer)
			tradeRemote:FireServer("request", targetPlayer.UserId)
			tradeRemote:FireServer("invite", targetPlayer)
		end)
	end
end

local inTrade = false
local activePartner = nil
local lastPoints = 0
local lastChocolate = 0
local sentReady = false

tradeRemote.OnClientEvent:Connect(function(action, data)
	if action == "state" and type(data) == "table" then
		inTrade = true
		activePartner = data.partner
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
		if activePartner then
			local partnerPlayer = resolvePlayer(activePartner)
			local senderName = partnerPlayer and partnerPlayer.Name or tostring(activePartner)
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
		lastPoints = 0
		lastChocolate = 0
		sentReady = false
	end
end)

local triedCooldown = {}

task.spawn(function()
	while true do
		if not inTrade then
			for _, plr in ipairs(Players:GetPlayers()) do
				if inTrade then break end
				if isTargetAllowed(plr) then
					local lastTry = triedCooldown[plr.UserId] or 0
					if (os.clock() - lastTry) > 6 then
						triedCooldown[plr.UserId] = os.clock()
						if walkToPlayer(plr) then
							sendTradeRequestTo(plr)
							local waitStart = os.clock()
							while not inTrade and (os.clock() - waitStart) < 3 do
								task.wait(0.1)
							end
							while inTrade do
								task.wait(0.1)
							end
						end
					end
				end
			end
		end
		task.wait(0.2)
	end
end)
