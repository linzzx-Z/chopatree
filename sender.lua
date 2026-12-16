-- ═══════════════════════════════════════════════════
-- AUTO TRADE SENDER
-- ═══════════════════════════════════════════════════

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local PathfindingService = game:GetService("PathfindingService")
local TeleportService = game:GetService("TeleportService")

local LocalPlayer = Players.LocalPlayer
local Config = getgenv().TradeConfig or {}

local RECEIVER_NAME = Config.Receiver or ""
local PLACE_ID = Config.PlaceId or game.PlaceId
local JOB_ID = Config.JobId or ""
local AUTO_TRADE = Config.AutoTrade or {}
local MAX_AMOUNT = Config.MaxAmount or 0
local FINISH_ON_DONE = (Config.FinishOnDone ~= false)
local FPS_CAP = Config.FpsCap or 5

if type(setfpscap) == "function" then
	pcall(setfpscap, FPS_CAP)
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

local function getAmount(attrName)
	local raw = LocalPlayer:GetAttribute(attrName)
	local num = tonumber(raw) or 0
	if num < 0 then num = 0 end
	if MAX_AMOUNT and MAX_AMOUNT > 0 then
		return math.min(num, MAX_AMOUNT)
	end
	return num
end

local function finishAccount(reason)
	if not FINISH_ON_DONE then
		return
	end
	local wService = rawget(getgenv(), "WService") or rawget(_G, "WService")
	if wService and type(wService.finish) == "function" then
		pcall(function()
			wService.finish(reason or "auto trade done")
		end)
	end
end

local teleportBusy = false

TeleportService.TeleportInitFailed:Connect(function(player, teleportResult, errorMessage)
	if player == LocalPlayer then
		teleportBusy = false
		warn(string.format("[Sender] Gagal teleport (%s): %s", tostring(teleportResult), tostring(errorMessage)))
	end
end)

local function ensureTargetServer()
	if PLACE_ID and PLACE_ID > 0 and game.PlaceId ~= PLACE_ID then
		if not teleportBusy then
			teleportBusy = true
			pcall(function()
				TeleportService:Teleport(PLACE_ID, LocalPlayer)
			end)
			task.delay(6, function()
				teleportBusy = false
			end)
		end
		return false
	end

	if JOB_ID ~= "" and game.JobId ~= JOB_ID then
		if not teleportBusy then
			teleportBusy = true
			pcall(function()
				TeleportService:TeleportToPlaceInstance(PLACE_ID > 0 and PLACE_ID or game.PlaceId, JOB_ID, LocalPlayer)
			end)
			task.delay(6, function()
				teleportBusy = false
			end)
		end
		return false
	end

	return true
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

local function triggerPrompt(targetPlayer)
	local targetChar = targetPlayer.Character
	if not targetChar or typeof(fireproximityprompt) ~= "function" then
		return false
	end
	for _, desc in ipairs(targetChar:GetDescendants()) do
		if desc:IsA("ProximityPrompt") then
			pcall(function()
				fireproximityprompt(desc)
			end)
			return true
		end
	end
	return false
end

local tradeRemote = ReplicatedStorage:WaitForChild("EggGame"):WaitForChild("Remotes"):WaitForChild("Trade")

local inTrade = false
local stateOpened = false
local done = false

tradeRemote.OnClientEvent:Connect(function(action)
	if action == "state" then
		stateOpened = true
	elseif action == "closed" then
		inTrade = false
		stateOpened = false
	end
end)

print("[Sender] Aktif")

while not done do
	if not ensureTargetServer() then
		task.wait(2)
		continue
	end

	local ptsVal = hasStat("TimePoints") and getAmount("TimePoints") or 0
	local chocVal = hasStat("Chocholate") and getAmount("Chocholate") or 0

	if ptsVal <= 0 and chocVal <= 0 then
		done = true
		finishAccount("TimePoints and Chocholate traded")
		break
	end

	local receiverPlayer = Players:FindFirstChild(RECEIVER_NAME)
	if receiverPlayer and not inTrade then
		if walkToPlayer(receiverPlayer) then
			stateOpened = false
			triggerPrompt(receiverPlayer)

			-- Tunggu maksimal 1.5 detik sampai event "state" terbuka, atau lanjut jika sudah terbuka
			local waitOpen = os.clock()
			while not stateOpened and (os.clock() - waitOpen) < 1.5 do
				task.wait(0.05)
			end

			inTrade = true
			local payload = {
				pets = {},
				chocolate = chocVal,
				fruits = {},
				points = ptsVal,
				eggs = {}
			}

			pcall(function()
				tradeRemote:FireServer("offer", payload)
			end)
			task.wait(0.15)
			pcall(function()
				tradeRemote:FireServer("ready", true, {
					chocolate = chocVal,
					points = ptsVal
				})
			end)

			local startTick = os.clock()
			while inTrade and (os.clock() - startTick) < 10 do
				task.wait(0.1)
			end
			inTrade = false
		end
	end

	task.wait(0.1)
end
