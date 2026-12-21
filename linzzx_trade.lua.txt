--// LINZZX TRADE | Auto Trade to Buyer (Chop a Tree and Grow an Egg)
--// Responsive Landscape & Portrait | Multi-Mutation | Webhook | Persistent History | Discord Copy

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local LocalPlayer = Players.LocalPlayer
local Env = (typeof(getgenv) == "function" and getgenv()) or _G

-- Matikan instance lama jika script dieksekusi ulang
if Env.__LINZZX_TRADE_CLEANUP then
    pcall(Env.__LINZZX_TRADE_CLEANUP)
    Env.__LINZZX_TRADE_CLEANUP = nil
end

------------------------------------------------------------------------
-- KONFIGURASI UTAMA
------------------------------------------------------------------------
local SCRIPT_TITLE = "LINZZX TRADE"
local SCRIPT_SUBTITLE = "Auto Trade to Buyer | Chop a Tree"
local DISCORD_INVITE = "https://discord.gg/htSNZtjHd"
local LOGO_ASSET_ID = "" -- Opsional: isi "rbxassetid://ID_GAMBAR" kalau mau pakai gambar PNG sendiri
local MAX_BATCH_SIZE = 25
local FOLDER_NAME = "LINZZX_Trade"
local CONFIG_FILE = FOLDER_NAME .. "/config.json"
local HISTORY_FILE = FOLDER_NAME .. "/history.json"
local MAX_HISTORY_ENTRIES = 150

local MUTATIONS = {
    { key = "Divine", label = "Divine", color = Color3.fromRGB(250, 204, 21),  isGiant = false },
    { key = "Astral", label = "Astral", color = Color3.fromRGB(56, 189, 248),  isGiant = false },
    { key = "Nebula", label = "Nebula", color = Color3.fromRGB(192, 132, 252), isGiant = false },
    { key = "Glitch", label = "Glitch", color = Color3.fromRGB(52, 211, 153),  isGiant = false },
    { key = "Giant",  label = "Giant",  color = Color3.fromRGB(251, 146, 60),  isGiant = true  },
    { key = "Normal", label = "Normal", color = Color3.fromRGB(148, 163, 184), isGiant = false },
}

local Theme = {
    Bg         = Color3.fromRGB(12, 19, 29),
    Header     = Color3.fromRGB(16, 25, 38),
    Card       = Color3.fromRGB(20, 31, 46),
    CardActive = Color3.fromRGB(24, 41, 61),
    Input      = Color3.fromRGB(10, 16, 24),
    Border     = Color3.fromRGB(39, 58, 82),
    BorderSoft = Color3.fromRGB(30, 45, 65),
    Accent     = Color3.fromRGB(34, 211, 238),
    AccentDark = Color3.fromRGB(14, 116, 144),
    Text       = Color3.fromRGB(241, 245, 249),
    SubText    = Color3.fromRGB(148, 163, 184),
    Muted      = Color3.fromRGB(100, 116, 139),
    Green      = Color3.fromRGB(16, 185, 129),
    GreenDark  = Color3.fromRGB(5, 122, 85),
    Red        = Color3.fromRGB(239, 68, 68),
    RedDark    = Color3.fromRGB(153, 27, 27),
    Amber      = Color3.fromRGB(245, 158, 11),
    Discord    = Color3.fromRGB(88, 101, 242),
    DiscordDk  = Color3.fromRGB(64, 78, 214),
}

------------------------------------------------------------------------
-- STATE & CONFIG
------------------------------------------------------------------------
local DefaultConfig = {
    WebhookUrl = "",
    WebhookEnabled = true,
    NotifyPerBatch = true,
    NotifySummary = true,
    NotifyOnError = true,
    IncludeRemainingStock = true,
    PingId = "",
    AccountTag = "",
}

local State = {
    ActiveTab = "TRADE",
    Minimized = false,
    Trading = false,
    StopRequested = false,
    StatusText = "Ready",
    PillStatus = "Idle",
    SessionStart = nil,
    BuyerInput = "",
    AutoAccept = true,
    AutoFollow = false,
    Selection = {},
    Stock = {},
    Config = {},
    History = {},
    Alive = true,
    LastOrientationPortrait = nil,
}

for _, def in ipairs(MUTATIONS) do
    State.Selection[def.key] = { enabled = false, qty = 0, minPct = 0 }
    State.Stock[def.key] = 0
end
for k, v in pairs(DefaultConfig) do
    State.Config[k] = v
end

local Connections = {}
local function track(conn)
    if conn then
        table.insert(Connections, conn)
    end
    return conn
end

local UI = {
    MutationControls = {},
    TabButtons = {},
    TabIndicators = {},
    TabPages = {},
    WebhookToggles = {},
}

------------------------------------------------------------------------
-- CLIPBOARD HELPER
------------------------------------------------------------------------
local function copyToClipboard(text)
    local fn = setclipboard
        or toclipboard
        or set_clipboard
        or (Clipboard and Clipboard.set)
        or (syn and syn.write_clipboard)
    if typeof(fn) == "function" then
        local ok = pcall(fn, text)
        return ok
    end
    return false
end

------------------------------------------------------------------------
-- STORAGE (PERSISTEN SAAT REJOIN)
------------------------------------------------------------------------
local Storage = {}
do
    local hasFS = typeof(writefile) == "function"
        and typeof(readfile) == "function"
        and typeof(isfile) == "function"

    local function ensureFolder()
        if typeof(isfolder) == "function" and typeof(makefolder) == "function" then
            local ok, exists = pcall(isfolder, FOLDER_NAME)
            if ok and not exists then
                pcall(makefolder, FOLDER_NAME)
            end
        end
    end

    local function readJson(path, fallback)
        if not hasFS then return fallback end
        local okExists, exists = pcall(isfile, path)
        if not okExists or not exists then return fallback end
        local okRead, content = pcall(readfile, path)
        if not okRead or not content or content == "" then return fallback end
        local okDec, decoded = pcall(HttpService.JSONDecode, HttpService, content)
        if okDec and decoded ~= nil then
            return decoded
        end
        return fallback
    end

    local function writeJson(path, data)
        if not hasFS then return false end
        ensureFolder()
        local okEnc, encoded = pcall(HttpService.JSONEncode, HttpService, data)
        if not okEnc then return false end
        local okWrite = pcall(writefile, path, encoded)
        return okWrite
    end

    function Storage.loadAll()
        local savedCfg = readJson(CONFIG_FILE, nil)
        if typeof(savedCfg) == "table" then
            for k, defaultVal in pairs(DefaultConfig) do
                if typeof(savedCfg[k]) == typeof(defaultVal) then
                    State.Config[k] = savedCfg[k]
                end
            end
        end
        local savedHist = readJson(HISTORY_FILE, {})
        if typeof(savedHist) == "table" then
            State.History = savedHist
        end
    end

    function Storage.saveConfig()
        writeJson(CONFIG_FILE, State.Config)
    end

    function Storage.saveHistory()
        writeJson(HISTORY_FILE, State.History)
    end
end

Storage.loadAll()

------------------------------------------------------------------------
-- WEBHOOK MODULE (DISCORD)
------------------------------------------------------------------------
local Webhook = {}
do
    local httpRequest = request
        or http_request
        or (syn and syn.request)
        or (fluxus and fluxus.request)
        or (http and http.request)

    local function formatPing(raw)
        raw = tostring(raw or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if raw == "" then return nil end
        if raw:match("^<@") then return raw end
        if raw:match("^%d+$") then
            return "<@" .. raw .. ">"
        end
        return raw
    end

    function Webhook.isValidUrl(url)
        url = tostring(url or ""):gsub("^%s+", ""):gsub("%s+$", "")
        return url:match("^https://discord%.com/api/webhooks/") ~= nil
            or url:match("^https://discordapp%.com/api/webhooks/") ~= nil
            or url:match("^https://canary%.discord%.com/api/webhooks/") ~= nil
            or url:match("^https://ptb%.discord%.com/api/webhooks/") ~= nil
    end

    function Webhook.sendEmbed(title, description, colorHex, fields, pingAllowed)
        if not State.Config.WebhookEnabled then
            return false, "Webhook disabled"
        end
        local url = tostring(State.Config.WebhookUrl or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if not Webhook.isValidUrl(url) then
            return false, "Invalid URL"
        end
        if not httpRequest then
            return false, "Executor HTTP unavailable"
        end

        local senderName = LocalPlayer and LocalPlayer.Name or "Unknown"
        if State.Config.AccountTag ~= "" then
            senderName = senderName .. " [" .. State.Config.AccountTag .. "]"
        end

        local embed = {
            title = title,
            description = description,
            color = colorHex or 2282478,
            fields = fields or {},
            footer = { text = SCRIPT_TITLE .. " | " .. senderName },
            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        }

        local payload = {
            username = SCRIPT_TITLE,
            embeds = { embed },
        }
        if pingAllowed then
            local p = formatPing(State.Config.PingId)
            if p then
                payload.content = p
            end
        end

        local okEnc, body = pcall(HttpService.JSONEncode, HttpService, payload)
        if not okEnc then return false, "JSON error" end

        local okReq, res = pcall(httpRequest, {
            Url = url,
            Method = "POST",
            Headers = { ["Content-Type"] = "application/json" },
            Body = body,
        })
        if not okReq then
            return false, "Request error"
        end
        local code = res and (res.StatusCode or res.Status) or 0
        if code >= 200 and code < 300 then
            return true, "Sent"
        end
        return false, "HTTP " .. tostring(code)
    end

    function Webhook.sendBatch(buyerName, batchIndex, totalBatches, summaryText, count, stockSnapshot)
        if not State.Config.NotifyPerBatch then return end
        local fields = {
            { name = "Sender", value = "`" .. LocalPlayer.Name .. "`", inline = true },
            { name = "Buyer", value = "`" .. buyerName .. "`", inline = true },
            { name = "Batch", value = string.format("`%d / %d` (%d fruits)", batchIndex, totalBatches, count), inline = true },
            { name = "Items Sent", value = summaryText ~= "" and summaryText or "-", inline = false },
        }
        if State.Config.IncludeRemainingStock and stockSnapshot then
            local parts = {}
            for _, def in ipairs(MUTATIONS) do
                local n = stockSnapshot[def.key] or 0
                if n > 0 then
                    table.insert(parts, def.label .. ": " .. n)
                end
            end
            fields[#fields + 1] = {
                name = "Remaining Stock",
                value = #parts > 0 and table.concat(parts, " | ") or "Empty",
                inline = false,
            }
        end
        task.spawn(function()
            Webhook.sendEmbed("Trade Batch Completed", nil, 1096065, fields, false)
        end)
    end

    function Webhook.sendSummary(buyerName, totalSent, totalBatches, detailText, elapsedSec)
        if not State.Config.NotifySummary then return end
        local mins = math.floor(elapsedSec / 60)
        local secs = math.floor(elapsedSec % 60)
        local fields = {
            { name = "Buyer", value = "`" .. buyerName .. "`", inline = true },
            { name = "Total Delivered", value = string.format("`%d fruits` (%d batch)", totalSent, totalBatches), inline = true },
            { name = "Duration", value = string.format("`%02d:%02d`", mins, secs), inline = true },
            { name = "Breakdown", value = detailText ~= "" and detailText or "-", inline = false },
        }
        task.spawn(function()
            Webhook.sendEmbed("Auto Trade Finished", "Semua batch terjadwal sudah selesai diproses.", 2282478, fields, true)
        end)
    end

    function Webhook.sendError(buyerName, reason)
        if not State.Config.NotifyOnError then return end
        local fields = {
            { name = "Buyer", value = "`" .. tostring(buyerName ~= "" and buyerName or "N/A") .. "`", inline = true },
            { name = "Reason", value = tostring(reason or "Unknown error"), inline = false },
        }
        task.spawn(function()
            Webhook.sendEmbed("Trade Alert / Error", "Proses trade berhenti atau mengalami kendala.", 15680580, fields, true)
        end)
    end
end

------------------------------------------------------------------------
-- GAME ADAPTER (CHOP A TREE AND GROW AN EGG)
-- Jika urutan argumen Remote atau atribut Giant di autotrade.lua lamamu
-- berbeda, sesuaikan di fungsi parseGiantPercent & executeBatch.
------------------------------------------------------------------------
local GameAdapter = {}
do
    local function getTradeRemote()
        local eggGame = ReplicatedStorage:FindFirstChild("EggGame")
        if not eggGame then return nil end
        local remotes = eggGame:FindFirstChild("Remotes")
        if not remotes then return nil end
        return remotes:FindFirstChild("Trade")
    end

    local function parseMutation(tool)
        local attr = tool:GetAttribute("Mutation")
        if typeof(attr) == "string" and attr ~= "" then
            for _, def in ipairs(MUTATIONS) do
                if not def.isGiant and string.lower(attr) == string.lower(def.key) then
                    return def.key
                end
            end
            return attr
        end
        local mutChild = tool:FindFirstChild("Mutation")
        if mutChild and mutChild:IsA("StringValue") and mutChild.Value ~= "" then
            return mutChild.Value
        end
        local lower = string.lower(tool.Name)
        for _, name in ipairs({ "Divine", "Astral", "Nebula", "Glitch" }) do
            if lower:find(string.lower(name), 1, true) then
                return name
            end
        end
        return "Normal"
    end

    local function parseGiantPercent(tool)
        local giantKeys = { "GiantPercent", "GiantPct", "GiantSize", "GiantScale", "Giant", "SizePercent", "WeightPercent" }
        for _, k in ipairs(giantKeys) do
            local v = tool:GetAttribute(k)
            if typeof(v) == "number" then
                return v
            elseif typeof(v) == "boolean" and v == true then
                return tonumber(string.match(tool.Name, "(%d+%.?%d*)%%")) or 100
            elseif typeof(v) == "string" then
                local n = tonumber(string.match(v, "(%d+%.?%d*)"))
                if n then return n end
            end
        end
        for _, child in ipairs(tool:GetChildren()) do
            local low = string.lower(child.Name)
            if low:find("giant", 1, true) or low:find("percent", 1, true) or low:find("pct", 1, true) then
                if child:IsA("NumberValue") or child:IsA("IntValue") then
                    return child.Value
                elseif child:IsA("StringValue") then
                    local n = tonumber(string.match(child.Value, "(%d+%.?%d*)"))
                    if n then return n end
                end
            end
        end
        if string.lower(tool.Name):find("giant", 1, true) then
            return tonumber(string.match(tool.Name, "(%d+%.?%d*)%%")) or 100
        end
        return nil
    end

    local function isFruitTool(tool)
        if not tool:IsA("Tool") then return false end
        if tool:GetAttribute("IsFruit") == true
            or tool:GetAttribute("Mutation") ~= nil
            or tool:GetAttribute("Giant") ~= nil
            or tool:GetAttribute("GiantPercent") ~= nil
            or tool:GetAttribute("FruitName") ~= nil
        then
            return true
        end
        if tool:FindFirstChild("Mutation") or tool:FindFirstChild("FruitData") then
            return true
        end
        local low = string.lower(tool.Name)
        return low:find("fruit", 1, true) ~= nil
            or low:find("giant", 1, true) ~= nil
            or low:find("divine", 1, true) ~= nil
            or low:find("astral", 1, true) ~= nil
            or low:find("nebula", 1, true) ~= nil
            or low:find("glitch", 1, true) ~= nil
    end

    function GameAdapter.scanInventory()
        local items = {}
        local containers = {}
        local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
        if backpack then table.insert(containers, backpack) end
        if LocalPlayer.Character then table.insert(containers, LocalPlayer.Character) end

        for _, box in ipairs(containers) do
            for _, obj in ipairs(box:GetChildren()) do
                if isFruitTool(obj) then
                    local giantPct = parseGiantPercent(obj)
                    local mutation = parseMutation(obj)
                    table.insert(items, {
                        tool = obj,
                        name = obj.Name,
                        mutation = mutation,
                        isGiant = giantPct ~= nil,
                        giantPct = giantPct or 0,
                    })
                end
            end
        end
        return items
    end

    function GameAdapter.countStock()
        local counts = {}
        for _, def in ipairs(MUTATIONS) do
            counts[def.key] = 0
        end
        local items = GameAdapter.scanInventory()
        for _, it in ipairs(items) do
            if it.isGiant then
                local minPct = State.Selection.Giant and State.Selection.Giant.minPct or 0
                if it.giantPct >= minPct then
                    counts.Giant = counts.Giant + 1
                end
            end
            if counts[it.mutation] ~= nil then
                counts[it.mutation] = counts[it.mutation] + 1
            else
                counts.Normal = counts.Normal + 1
            end
        end
        return counts, items
    end

    function GameAdapter.findBuyer(query)
        query = tostring(query or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if query == "" then return nil end
        local lowQ = string.lower(query)
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                if string.lower(plr.Name) == lowQ or string.lower(plr.DisplayName) == lowQ then
                    return plr
                end
            end
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                if string.lower(plr.Name):sub(1, #lowQ) == lowQ
                    or string.lower(plr.DisplayName):sub(1, #lowQ) == lowQ
                then
                    return plr
                end
            end
        end
        return nil
    end

    function GameAdapter.buildBatches()
        local _, items = GameAdapter.countStock()
        local used = {}
        local picked = {}

        -- Giant diproses lebih dulu agar kuota Giant >= min% terisi akurat
        local order = { "Giant", "Divine", "Astral", "Nebula", "Glitch", "Normal" }
        for _, key in ipairs(order) do
            local sel = State.Selection[key]
            if sel and sel.enabled and sel.qty > 0 then
                local taken = 0
                for _, it in ipairs(items) do
                    if taken >= sel.qty then break end
                    if not used[it.tool] then
                        local match = false
                        if key == "Giant" then
                            match = it.isGiant and it.giantPct >= (sel.minPct or 0)
                        elseif key == "Normal" then
                            match = (not it.isGiant) and (it.mutation == "Normal" or it.mutation == "")
                        else
                            match = (string.lower(it.mutation) == string.lower(key))
                        end
                        if match then
                            used[it.tool] = true
                            taken = taken + 1
                            table.insert(picked, {
                                tool = it.tool,
                                category = key,
                                giantPct = it.giantPct,
                                minPct = sel.minPct or 0,
                            })
                        end
                    end
                end
            end
        end

        local batches = {}
        local idx = 1
        while idx <= #picked do
            local batch = {}
            for j = idx, math.min(idx + MAX_BATCH_SIZE - 1, #picked) do
                table.insert(batch, picked[j])
            end
            table.insert(batches, batch)
            idx = idx + MAX_BATCH_SIZE
        end
        return batches, #picked
    end

    function GameAdapter.formatBatchSummary(items)
        local tally = {}
        local minGiantUsed = nil
        for _, it in ipairs(items) do
            tally[it.category] = (tally[it.category] or 0) + 1
            if it.category == "Giant" and it.minPct and it.minPct > 0 then
                minGiantUsed = it.minPct
            end
        end
        local parts = {}
        for _, def in ipairs(MUTATIONS) do
            local n = tally[def.key]
            if n and n > 0 then
                if def.key == "Giant" and minGiantUsed then
                    table.insert(parts, string.format("%d Giant (>=%g%%)", n, minGiantUsed))
                else
                    table.insert(parts, string.format("%d %s", n, def.label))
                end
            end
        end
        return table.concat(parts, ", ")
    end

    local function fireTrade(remote, ...)
        return pcall(remote.FireServer, remote, ...)
    end

    function GameAdapter.executeBatch(buyerPlayer, batchItems)
        local remote = getTradeRemote()
        if not remote then
            return false, "Remote Trade tidak ditemukan"
        end
        if not buyerPlayer or not buyerPlayer.Parent then
            return false, "Buyer keluar dari server"
        end

        local okReq = fireTrade(remote, "request", buyerPlayer)
        if not okReq then
            fireTrade(remote, "invite", buyerPlayer)
        end

        task.wait(1.0)
        if State.StopRequested then
            fireTrade(remote, "cancel")
            return false, "Dihentikan user"
        end

        for _, it in ipairs(batchItems) do
            if State.StopRequested then
                fireTrade(remote, "cancel")
                return false, "Dihentikan user"
            end
            if it.tool and it.tool.Parent then
                fireTrade(remote, "offer", it.tool)
                task.wait(0.12)
            end
        end

        task.wait(0.45)

        fireTrade(remote, "ready", true)
        if State.AutoAccept then
            task.wait(0.55)
            fireTrade(remote, "accept")
        end

        task.wait(1.4)
        return true, "OK"
    end
end

------------------------------------------------------------------------
-- HELPER PEMBUAT UI
------------------------------------------------------------------------
local function make(className, props, parent)
    local inst = Instance.new(className)
    if props then
        for k, v in pairs(props) do
            inst[k] = v
        end
    end
    if parent then inst.Parent = parent end
    return inst
end

local function corner(parent, radius)
    return make("UICorner", { CornerRadius = UDim.new(0, radius or 8) }, parent)
end

local function stroke(parent, color, thickness, transparency)
    return make("UIStroke", {
        Color = color or Theme.Border,
        Thickness = thickness or 1,
        Transparency = transparency or 0,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
    }, parent)
end

local function padding(parent, l, r, t, b)
    return make("UIPadding", {
        PaddingLeft = UDim.new(0, l or 8),
        PaddingRight = UDim.new(0, r or l or 8),
        PaddingTop = UDim.new(0, t or l or 8),
        PaddingBottom = UDim.new(0, b or t or l or 8),
    }, parent)
end

-- Logo vektor LINZZX TRADE (2 panah diagonal menyilang cyan & silver)
local function createTradeLogo(parent, sizePx)
    local box = make("Frame", {
        Size = UDim2.fromOffset(sizePx, sizePx),
        BackgroundColor3 = Color3.fromRGB(16, 30, 48),
        BorderSizePixel = 0,
    }, parent)
    corner(box, math.max(6, math.floor(sizePx * 0.22)))
    stroke(box, Color3.fromRGB(45, 130, 175), 1, 0.25)

    if LOGO_ASSET_ID ~= "" then
        make("ImageLabel", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            Image = LOGO_ASSET_ID,
            ScaleType = Enum.ScaleType.Fit,
        }, box)
        return box
    end

    local holder = make("Frame", {
        Size = UDim2.fromScale(0.76, 0.76),
        Position = UDim2.fromScale(0.5, 0.5),
        AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundTransparency = 1,
    }, box)

    local thick = math.max(2, math.floor(sizePx * 0.095))

    local function drawArrow(color, isUpRight)
        local dir = make("Frame", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
        }, holder)

        local shaft = make("Frame", {
            Size = UDim2.new(0.86, 0, 0, thick),
            Position = UDim2.fromScale(0.5, 0.5),
            AnchorPoint = Vector2.new(0.5, 0.5),
            Rotation = isUpRight and -45 or 45,
            BackgroundColor3 = color,
            BorderSizePixel = 0,
        }, dir)
        corner(shaft, thick)

        local tipX = 0.82
        local tipY = isUpRight and 0.18 or 0.82
        local ap = isUpRight and Vector2.new(1, 0) or Vector2.new(1, 1)

        local hBar = make("Frame", {
            Size = UDim2.new(0.32, 0, 0, thick),
            Position = UDim2.fromScale(tipX, tipY),
            AnchorPoint = ap,
            BackgroundColor3 = color,
            BorderSizePixel = 0,
        }, dir)
        corner(hBar, thick)

        local vBar = make("Frame", {
            Size = UDim2.new(0, thick, 0.32, 0),
            Position = UDim2.fromScale(tipX, tipY),
            AnchorPoint = ap,
            BackgroundColor3 = color,
            BorderSizePixel = 0,
        }, dir)
        corner(vBar, thick)
    end

    drawArrow(Color3.fromRGB(226, 232, 240), false)
    drawArrow(Color3.fromRGB(34, 211, 238), true)
    return box
end

-- Ikon chevron bawah (untuk floating pill)
local function createChevronDown(parent, color, sizePx)
    local holder = make("Frame", {
        Size = UDim2.fromOffset(sizePx, sizePx),
        BackgroundTransparency = 1,
    }, parent)
    local len = math.floor(sizePx * 0.56)
    local b1 = make("Frame", {
        Size = UDim2.fromOffset(len, 2),
        Position = UDim2.new(0.5, -math.floor(len * 0.33), 0.5, 0),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Rotation = 42,
        BackgroundColor3 = color,
        BorderSizePixel = 0,
    }, holder)
    corner(b1, 2)
    local b2 = make("Frame", {
        Size = UDim2.fromOffset(len, 2),
        Position = UDim2.new(0.5, math.floor(len * 0.33), 0.5, 0),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Rotation = -42,
        BackgroundColor3 = color,
        BorderSizePixel = 0,
    }, holder)
    corner(b2, 2)
    return holder
end

-- Toggle Switch modern
local function createToggle(parent, labelText, initialValue, onChanged)
    local row = make("Frame", {
        Size = UDim2.new(1, 0, 0, 30),
        BackgroundTransparency = 1,
    }, parent)

    make("TextLabel", {
        Size = UDim2.new(1, -54, 1, 0),
        BackgroundTransparency = 1,
        Text = labelText,
        TextColor3 = Theme.Text,
        Font = Enum.Font.GothamMedium,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, row)

    local trackBtn = make("TextButton", {
        Size = UDim2.fromOffset(42, 22),
        Position = UDim2.new(1, 0, 0.5, 0),
        AnchorPoint = Vector2.new(1, 0.5),
        Text = "",
        AutoButtonColor = false,
        BackgroundColor3 = initialValue and Theme.Accent or Color3.fromRGB(45, 58, 76),
        BorderSizePixel = 0,
    }, row)
    corner(trackBtn, 11)

    local knob = make("Frame", {
        Size = UDim2.fromOffset(16, 16),
        Position = initialValue and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
        AnchorPoint = Vector2.new(0, 0.5),
        BackgroundColor3 = Color3.fromRGB(255, 255, 255),
        BorderSizePixel = 0,
    }, trackBtn)
    corner(knob, 8)

    local val = initialValue
    local function setVisual(newVal, silent)
        val = newVal and true or false
        TweenService:Create(trackBtn, TweenInfo.new(0.14), {
            BackgroundColor3 = val and Theme.Accent or Color3.fromRGB(45, 58, 76),
        }):Play()
        TweenService:Create(knob, TweenInfo.new(0.14), {
            Position = val and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
        }):Play()
        if not silent and onChanged then
            onChanged(val)
        end
    end

    trackBtn.Activated:Connect(function()
        setVisual(not val, false)
    end)

    return row, setVisual
end

local function clampFrameToViewport(frame, explicitW, explicitH)
    local cam = workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local insetTop = math.max(0, GuiService:GetGuiInset().Y)
    local w = explicitW or frame.AbsoluteSize.X
    local h = explicitH or frame.AbsoluteSize.Y
    local ap = frame.AnchorPoint
    local cx = frame.Position.X.Scale * vp.X + frame.Position.X.Offset
    local cy = frame.Position.Y.Scale * vp.Y + frame.Position.Y.Offset
    local minX = w * ap.X + 4
    local maxX = vp.X - w * (1 - ap.X) - 4
    local minY = h * ap.Y + insetTop + 4
    local maxY = vp.Y - h * (1 - ap.Y) - 4
    if maxX < minX then maxX = minX end
    if maxY < minY then maxY = minY end
    frame.Position = UDim2.fromOffset(
        math.floor(math.clamp(cx, minX, maxX)),
        math.floor(math.clamp(cy, minY, maxY))
    )
end

local function attachDrag(handle, target, onTap)
    local dragging = false
    local moved = false
    local dragInput, startInputPos, startTargetPos

    track(handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch
        then
            dragging = true
            moved = false
            startInputPos = input.Position
            startTargetPos = target.Position
            local conn
            conn = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    if conn then conn:Disconnect() end
                    if onTap and not moved then
                        onTap()
                    end
                end
            end)
        end
    end))

    track(handle.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch
        then
            dragInput = input
        end
    end))

    track(UserInputService.InputChanged:Connect(function(input)
        if dragging and input == dragInput then
            local delta = input.Position - startInputPos
            if delta.Magnitude > 8 then
                moved = true
            end
            if moved then
                target.Position = UDim2.new(
                    startTargetPos.X.Scale,
                    startTargetPos.X.Offset + delta.X,
                    startTargetPos.Y.Scale,
                    startTargetPos.Y.Offset + delta.Y
                )
                clampFrameToViewport(target)
            end
        end
    end))
end

------------------------------------------------------------------------
-- MEMBANGUN SCREENGUI
------------------------------------------------------------------------
local function getGuiParent()
    if typeof(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then return hui end
    end
    local okCore, coreGui = pcall(function()
        return game:GetService("CoreGui")
    end)
    if okCore and coreGui then return coreGui end
    return LocalPlayer:WaitForChild("PlayerGui")
end

local ScreenGui = make("ScreenGui", {
    Name = "LINZZX_TRADE_GUI",
    ResetOnSpawn = false,
    IgnoreGuiInset = true,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
}, getGuiParent())

------------------------------------------------------------------------
-- 1. FLOATING PILL BAR (MUNCUL SAAT DI-CLOSE / MINIMIZE)
------------------------------------------------------------------------
local MiniPill = make("Frame", {
    Name = "MiniPill",
    Size = UDim2.fromOffset(256, 52),
    AnchorPoint = Vector2.new(0.5, 0),
    Position = UDim2.new(0.5, 0, 0, math.max(10, GuiService:GetGuiInset().Y + 8)),
    BackgroundColor3 = Color3.fromRGB(13, 19, 28),
    BorderSizePixel = 0,
    Visible = false,
    Active = true,
}, ScreenGui)
corner(MiniPill, 14)
stroke(MiniPill, Color3.fromRGB(40, 72, 98), 1.2, 0.15)

local pillLogoHolder = make("Frame", {
    Size = UDim2.fromOffset(34, 34),
    Position = UDim2.new(0, 9, 0.5, 0),
    AnchorPoint = Vector2.new(0, 0.5),
    BackgroundTransparency = 1,
}, MiniPill)
createTradeLogo(pillLogoHolder, 34)

make("TextLabel", {
    Size = UDim2.new(1, -134, 0, 18),
    Position = UDim2.new(0, 52, 0, 9),
    BackgroundTransparency = 1,
    Text = SCRIPT_TITLE,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 13,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, MiniPill)

UI.PillStatusLabel = make("TextLabel", {
    Size = UDim2.new(1, -134, 0, 15),
    Position = UDim2.new(0, 52, 0, 27),
    BackgroundTransparency = 1,
    Text = "Idle",
    TextColor3 = Theme.SubText,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, MiniPill)

UI.PillTimerLabel = make("TextLabel", {
    Size = UDim2.fromOffset(48, 20),
    Position = UDim2.new(1, -34, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundTransparency = 1,
    Text = "00:00",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamSemibold,
    TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Right,
}, MiniPill)

local pillChevHolder = make("Frame", {
    Size = UDim2.fromOffset(18, 18),
    Position = UDim2.new(1, -10, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundTransparency = 1,
}, MiniPill)
createChevronDown(pillChevHolder, Theme.Accent, 18)

------------------------------------------------------------------------
-- 2. WINDOW UTAMA
------------------------------------------------------------------------
local MainFrame = make("Frame", {
    Name = "MainFrame",
    Size = UDim2.fromOffset(660, 440),
    AnchorPoint = Vector2.new(0.5, 0.5),
    Position = UDim2.fromScale(0.5, 0.52),
    BackgroundColor3 = Theme.Bg,
    BorderSizePixel = 0,
    ClipsDescendants = true,
    Active = true,
}, ScreenGui)
corner(MainFrame, 12)
stroke(MainFrame, Color3.fromRGB(45, 76, 104), 1.4, 0.1)

-- Header
local Header = make("Frame", {
    Name = "Header",
    Size = UDim2.new(1, 0, 0, 56),
    BackgroundColor3 = Theme.Header,
    BorderSizePixel = 0,
    Active = true,
}, MainFrame)
make("Frame", {
    Size = UDim2.new(1, 0, 0, 1),
    Position = UDim2.new(0, 0, 1, -1),
    BackgroundColor3 = Theme.BorderSoft,
    BorderSizePixel = 0,
}, Header)

local headerLogoHolder = make("Frame", {
    Size = UDim2.fromOffset(36, 36),
    Position = UDim2.new(0, 12, 0.5, 0),
    AnchorPoint = Vector2.new(0, 0.5),
    BackgroundTransparency = 1,
}, Header)
createTradeLogo(headerLogoHolder, 36)

local TitleLabel = make("TextLabel", {
    Size = UDim2.new(1, -142, 0, 22),
    Position = UDim2.new(0, 56, 0, 9),
    BackgroundTransparency = 1,
    Text = SCRIPT_TITLE,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 17,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, Header)

local SubtitleLabel = make("TextLabel", {
    Size = UDim2.new(1, -142, 0, 16),
    Position = UDim2.new(0, 56, 0, 31),
    BackgroundTransparency = 1,
    Text = SCRIPT_SUBTITLE,
    TextColor3 = Theme.SubText,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, Header)

local MinBtn = make("TextButton", {
    Size = UDim2.fromOffset(32, 30),
    Position = UDim2.new(1, -46, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundColor3 = Theme.Card,
    Text = "−",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 18,
    AutoButtonColor = true,
}, Header)
corner(MinBtn, 7)
stroke(MinBtn, Theme.Border, 1)

local CloseBtn = make("TextButton", {
    Size = UDim2.fromOffset(32, 30),
    Position = UDim2.new(1, -10, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundColor3 = Color3.fromRGB(48, 24, 30),
    Text = "×",
    TextColor3 = Color3.fromRGB(252, 165, 165),
    Font = Enum.Font.GothamBold,
    TextSize = 18,
    AutoButtonColor = true,
}, Header)
corner(CloseBtn, 7)
stroke(CloseBtn, Color3.fromRGB(100, 42, 50), 1)

-- Tab Bar (1 baris: TRADE | WEBHOOK | HISTORY)
local TabBar = make("Frame", {
    Name = "TabBar",
    Size = UDim2.new(1, 0, 0, 40),
    Position = UDim2.new(0, 0, 0, 56),
    BackgroundColor3 = Color3.fromRGB(14, 22, 34),
    BorderSizePixel = 0,
}, MainFrame)
make("Frame", {
    Size = UDim2.new(1, 0, 0, 1),
    Position = UDim2.new(0, 0, 1, -1),
    BackgroundColor3 = Theme.BorderSoft,
    BorderSizePixel = 0,
}, TabBar)

local TAB_LIST = { "TRADE", "WEBHOOK", "HISTORY" }
for i, tabName in ipairs(TAB_LIST) do
    local btn = make("TextButton", {
        Name = "Tab_" .. tabName,
        Size = UDim2.new(1 / #TAB_LIST, 0, 1, 0),
        Position = UDim2.new((i - 1) / #TAB_LIST, 0, 0, 0),
        BackgroundTransparency = 1,
        Text = tabName,
        TextColor3 = tabName == "TRADE" and Theme.Accent or Theme.SubText,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        AutoButtonColor = false,
    }, TabBar)

    local indicator = make("Frame", {
        Size = UDim2.new(0.86, 0, 0, 3),
        Position = UDim2.new(0.5, 0, 1, -3),
        AnchorPoint = Vector2.new(0.5, 0),
        BackgroundColor3 = Theme.Accent,
        BorderSizePixel = 0,
        Visible = (tabName == "TRADE"),
    }, btn)
    corner(indicator, 2)

    UI.TabButtons[tabName] = btn
    UI.TabIndicators[tabName] = indicator
end

-- Content Area (di bawah Header + TabBar = 96px)
local ContentArea = make("Frame", {
    Name = "ContentArea",
    Size = UDim2.new(1, 0, 1, -96),
    Position = UDim2.new(0, 0, 0, 96),
    BackgroundTransparency = 1,
    ClipsDescendants = true,
}, MainFrame)

local function makeScrollPage(name)
    local sc = make("ScrollingFrame", {
        Name = name,
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        ScrollBarImageColor3 = Theme.AccentDark,
        CanvasSize = UDim2.fromOffset(0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        Visible = false,
    }, ContentArea)
    padding(sc, 12, 12, 10, 12)
    make("UIListLayout", {
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, 10),
    }, sc)
    return sc
end

local TradePage = makeScrollPage("TradePage")
local WebhookPage = makeScrollPage("WebhookPage")
local HistoryPage = makeScrollPage("HistoryPage")
TradePage.Visible = true

UI.TabPages.TRADE = TradePage
UI.TabPages.WEBHOOK = WebhookPage
UI.TabPages.HISTORY = HistoryPage

local function setTab(tabName)
    State.ActiveTab = tabName
    for _, name in ipairs(TAB_LIST) do
        local active = (name == tabName)
        UI.TabPages[name].Visible = active
        UI.TabIndicators[name].Visible = active
        UI.TabButtons[name].TextColor3 = active and Theme.Accent or Theme.SubText
    end
end

for _, name in ipairs(TAB_LIST) do
    UI.TabButtons[name].Activated:Connect(function()
        setTab(name)
    end)
end

local function makeCard(parent, order)
    local card = make("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundColor3 = Theme.Card,
        BorderSizePixel = 0,
        LayoutOrder = order or 1,
    }, parent)
    corner(card, 10)
    stroke(card, Theme.Border, 1)
    padding(card, 12, 12, 10, 10)
    make("UIListLayout", {
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, 8),
    }, card)
    return card
end

local function makeSectionLabel(parent, text, order)
    return make("TextLabel", {
        Size = UDim2.new(1, 0, 0, 16),
        BackgroundTransparency = 1,
        Text = text,
        TextColor3 = Theme.Accent,
        Font = Enum.Font.GothamBold,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        LayoutOrder = order or 0,
    }, parent)
end

------------------------------------------------------------------------
-- TAB 1: TRADE
------------------------------------------------------------------------
local updateTradeSummary -- forward declare

local BuyerCard = makeCard(TradePage, 1)
makeSectionLabel(BuyerCard, "TARGET BUYER CONFIGURATION", 1)

local BuyerBox = make("TextBox", {
    Size = UDim2.new(1, 0, 0, 34),
    BackgroundColor3 = Theme.Input,
    Text = "",
    PlaceholderText = "Ketik Username atau Display Name buyer...",
    PlaceholderColor3 = Theme.Muted,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamMedium,
    TextSize = 13,
    TextXAlignment = Enum.TextXAlignment.Left,
    ClearTextOnFocus = false,
    ClipsDescendants = true,
    LayoutOrder = 2,
}, BuyerCard)
corner(BuyerBox, 8)
stroke(BuyerBox, Theme.Border, 1)
padding(BuyerBox, 10, 10, 0, 0)

UI.BuyerStatus = make("TextLabel", {
    Size = UDim2.new(1, 0, 0, 16),
    BackgroundTransparency = 1,
    Text = "Target: Belum diisi",
    TextColor3 = Theme.SubText,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
    LayoutOrder = 3,
}, BuyerCard)

local ToggleAutoAccept = createToggle(BuyerCard, "Auto-Accept Trade", State.AutoAccept, function(v)
    State.AutoAccept = v
end)
ToggleAutoAccept.LayoutOrder = 4

local ToggleAutoFollow = createToggle(BuyerCard, "Auto Re-check Buyer Saat Batch Jalan", State.AutoFollow, function(v)
    State.AutoFollow = v
end)
ToggleAutoFollow.LayoutOrder = 5

-- Multi-Mutation Card
local MutCard = makeCard(TradePage, 2)
makeSectionLabel(MutCard, "MULTI-MUTATION SELECTION (2+ SEKALIGUS)", 1)

local MutGridFrame = make("Frame", {
    Size = UDim2.new(1, 0, 0, 220),
    BackgroundTransparency = 1,
    LayoutOrder = 2,
}, MutCard)

local MutGridLayout = make("UIGridLayout", {
    CellSize = UDim2.fromOffset(190, 106),
    CellPadding = UDim2.fromOffset(8, 8),
    SortOrder = Enum.SortOrder.LayoutOrder,
}, MutGridFrame)

for idx, def in ipairs(MUTATIONS) do
    local key = def.key
    local cell = make("Frame", {
        Name = "Mut_" .. key,
        Size = UDim2.fromOffset(190, 106),
        BackgroundColor3 = Theme.Input,
        BorderSizePixel = 0,
        LayoutOrder = idx,
    }, MutGridFrame)
    corner(cell, 9)
    local cellStroke = stroke(cell, Theme.Border, 1)

    local topRow = make("Frame", {
        Size = UDim2.new(1, -16, 0, 24),
        Position = UDim2.fromOffset(8, 7),
        BackgroundTransparency = 1,
    }, cell)

    local checkBtn = make("TextButton", {
        Size = UDim2.fromOffset(20, 20),
        Position = UDim2.new(0, 0, 0.5, 0),
        AnchorPoint = Vector2.new(0, 0.5),
        BackgroundColor3 = Theme.Card,
        Text = "",
        TextColor3 = Theme.Bg,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        AutoButtonColor = false,
    }, topRow)
    corner(checkBtn, 5)
    local checkStroke = stroke(checkBtn, Theme.Border, 1.2)

    make("TextLabel", {
        Size = UDim2.new(1, -82, 1, 0),
        Position = UDim2.fromOffset(26, 0),
        BackgroundTransparency = 1,
        Text = def.label,
        TextColor3 = def.color,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, topRow)

    local stockLbl = make("TextLabel", {
        Size = UDim2.fromOffset(54, 18),
        Position = UDim2.new(1, 0, 0.5, 0),
        AnchorPoint = Vector2.new(1, 0.5),
        BackgroundColor3 = Theme.Card,
        Text = "Stok: 0",
        TextColor3 = Theme.SubText,
        Font = Enum.Font.GothamMedium,
        TextSize = 9,
        TextXAlignment = Enum.TextXAlignment.Center,
    }, topRow)
    corner(stockLbl, 5)

    local qtyRow = make("Frame", {
        Size = UDim2.new(1, -16, 0, 30),
        Position = UDim2.fromOffset(8, 38),
        BackgroundTransparency = 1,
    }, cell)

    local minusBtn = make("TextButton", {
        Size = UDim2.fromOffset(32, 28),
        Position = UDim2.new(0, 0, 0.5, 0),
        AnchorPoint = Vector2.new(0, 0.5),
        BackgroundColor3 = Theme.Card,
        Text = "−",
        TextColor3 = Theme.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 16,
    }, qtyRow)
    corner(minusBtn, 6)
    stroke(minusBtn, Theme.Border, 1)

    local qtyBox = make("TextBox", {
        Size = UDim2.new(1, -72, 0, 28),
        Position = UDim2.new(0.5, 0, 0.5, 0),
        AnchorPoint = Vector2.new(0.5, 0.5),
        BackgroundColor3 = Color3.fromRGB(16, 25, 38),
        Text = "0",
        PlaceholderText = "Qty",
        PlaceholderColor3 = Theme.Muted,
        TextColor3 = Theme.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        ClearTextOnFocus = false,
    }, qtyRow)
    corner(qtyBox, 6)
    stroke(qtyBox, Theme.BorderSoft, 1)

    local plusBtn = make("TextButton", {
        Size = UDim2.fromOffset(32, 28),
        Position = UDim2.new(1, 0, 0.5, 0),
        AnchorPoint = Vector2.new(1, 0.5),
        BackgroundColor3 = Theme.Card,
        Text = "+",
        TextColor3 = Theme.Text,
        Font = Enum.Font.GothamBold,
        TextSize = 16,
    }, qtyRow)
    corner(plusBtn, 6)
    stroke(plusBtn, Theme.Border, 1)

    local minPctBox = nil
    if def.isGiant then
        local pctRow = make("Frame", {
            Size = UDim2.new(1, -16, 0, 24),
            Position = UDim2.fromOffset(8, 74),
            BackgroundTransparency = 1,
        }, cell)

        make("TextLabel", {
            Size = UDim2.fromOffset(66, 24),
            BackgroundTransparency = 1,
            Text = "Min %:",
            TextColor3 = def.color,
            Font = Enum.Font.GothamSemibold,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, pctRow)

        minPctBox = make("TextBox", {
            Size = UDim2.new(1, -68, 0, 22),
            Position = UDim2.new(1, 0, 0.5, 0),
            AnchorPoint = Vector2.new(1, 0.5),
            BackgroundColor3 = Color3.fromRGB(16, 25, 38),
            Text = "0",
            PlaceholderText = "mis. 80",
            PlaceholderColor3 = Theme.Muted,
            TextColor3 = Theme.Text,
            Font = Enum.Font.GothamBold,
            TextSize = 11,
            ClearTextOnFocus = false,
        }, pctRow)
        corner(minPctBox, 5)
        stroke(minPctBox, def.color, 1, 0.45)

        minPctBox.FocusLost:Connect(function()
            local num = tonumber((minPctBox.Text:gsub("[^%d%.]", ""))) or 0
            num = math.max(0, num)
            State.Selection[key].minPct = num
            minPctBox.Text = tostring(num)
            updateTradeSummary()
        end)
    else
        make("TextLabel", {
            Size = UDim2.new(1, -16, 0, 18),
            Position = UDim2.fromOffset(8, 78),
            BackgroundTransparency = 1,
            Text = "Mutasi " .. def.label,
            TextColor3 = Theme.Muted,
            Font = Enum.Font.Gotham,
            TextSize = 10,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, cell)
    end

    local function syncCard()
        local sel = State.Selection[key]
        if sel.enabled then
            cell.BackgroundColor3 = Theme.CardActive
            cellStroke.Color = def.color
            checkBtn.BackgroundColor3 = def.color
            checkBtn.Text = "✓"
            checkStroke.Color = def.color
        else
            cell.BackgroundColor3 = Theme.Input
            cellStroke.Color = Theme.Border
            checkBtn.BackgroundColor3 = Theme.Card
            checkBtn.Text = ""
            checkStroke.Color = Theme.Border
        end
        qtyBox.Text = tostring(sel.qty)
        if minPctBox then
            minPctBox.Text = tostring(sel.minPct)
        end
    end

    checkBtn.Activated:Connect(function()
        local sel = State.Selection[key]
        sel.enabled = not sel.enabled
        syncCard()
        updateTradeSummary()
    end)

    minusBtn.Activated:Connect(function()
        local sel = State.Selection[key]
        sel.qty = math.max(0, sel.qty - 1)
        if sel.qty == 0 then sel.enabled = false end
        syncCard()
        updateTradeSummary()
    end)

    plusBtn.Activated:Connect(function()
        local sel = State.Selection[key]
        sel.qty = sel.qty + 1
        sel.enabled = true
        syncCard()
        updateTradeSummary()
    end)

    qtyBox.FocusLost:Connect(function()
        local num = math.floor(tonumber((qtyBox.Text:gsub("[^%d]", ""))) or 0)
        num = math.max(0, num)
        local sel = State.Selection[key]
        sel.qty = num
        if num > 0 then
            sel.enabled = true
        end
        syncCard()
        updateTradeSummary()
    end)

    UI.MutationControls[key] = {
        sync = syncCard,
        stockLbl = stockLbl,
    }
end

make("TextLabel", {
    Size = UDim2.new(1, 0, 0, 16),
    BackgroundTransparency = 1,
    Text = "Otomatis pecah batch maks 25 fruits per trade. Bisa gabung Divine + Nebula + Giant sekaligus.",
    TextColor3 = Theme.SubText,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextWrapped = true,
    AutomaticSize = Enum.AutomaticSize.Y,
    TextXAlignment = Enum.TextXAlignment.Left,
    LayoutOrder = 3,
}, MutCard)

-- Controls Card
local CtrlCard = makeCard(TradePage, 3)
makeSectionLabel(CtrlCard, "CONTROLS", 1)

local CtrlRow = make("Frame", {
    Size = UDim2.new(1, 0, 0, 42),
    BackgroundTransparency = 1,
    LayoutOrder = 2,
}, CtrlCard)
make("UIListLayout", {
    FillDirection = Enum.FillDirection.Horizontal,
    HorizontalAlignment = Enum.HorizontalAlignment.Center,
    Padding = UDim.new(0, 8),
    SortOrder = Enum.SortOrder.LayoutOrder,
}, CtrlRow)

local ClearTradeBtn = make("TextButton", {
    Size = UDim2.new(0.32, -6, 1, 0),
    BackgroundColor3 = Color3.fromRGB(48, 22, 28),
    Text = "CLEAR TRADE",
    TextColor3 = Color3.fromRGB(252, 165, 165),
    Font = Enum.Font.GothamBold,
    TextSize = 12,
    LayoutOrder = 1,
}, CtrlRow)
corner(ClearTradeBtn, 8)
stroke(ClearTradeBtn, Theme.Red, 1, 0.35)

local StartTradeBtn = make("TextButton", {
    Size = UDim2.new(0.38, -5, 1, 0),
    BackgroundColor3 = Theme.GreenDark,
    Text = "▶ START TRADE",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 12,
    LayoutOrder = 2,
}, CtrlRow)
corner(StartTradeBtn, 8)
stroke(StartTradeBtn, Theme.Green, 1, 0.25)

local StopTradeBtn = make("TextButton", {
    Size = UDim2.new(0.30, -5, 1, 0),
    BackgroundColor3 = Theme.RedDark,
    Text = "STOP",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 12,
    LayoutOrder = 3,
}, CtrlRow)
corner(StopTradeBtn, 8)
stroke(StopTradeBtn, Theme.Red, 1, 0.25)

UI.StatusBar = make("TextLabel", {
    Size = UDim2.new(1, 0, 0, 26),
    BackgroundColor3 = Theme.Input,
    Text = "Status: Ready | Selected: 0 Fruits (0 Batches)",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextWrapped = true,
    AutomaticSize = Enum.AutomaticSize.Y,
    LayoutOrder = 3,
}, CtrlCard)
corner(UI.StatusBar, 7)
stroke(UI.StatusBar, Theme.BorderSoft, 1)
padding(UI.StatusBar, 8, 8, 6, 6)

-- Server Discord Card (Tombol Copy)
local DiscordCard = makeCard(TradePage, 4)
local DiscordRow = make("Frame", {
    Size = UDim2.new(1, 0, 0, 38),
    BackgroundTransparency = 1,
    LayoutOrder = 1,
}, DiscordCard)

local DcBadge = make("Frame", {
    Size = UDim2.fromOffset(34, 34),
    Position = UDim2.new(0, 0, 0.5, 0),
    AnchorPoint = Vector2.new(0, 0.5),
    BackgroundColor3 = Theme.Discord,
    BorderSizePixel = 0,
}, DiscordRow)
corner(DcBadge, 8)
make("TextLabel", {
    Size = UDim2.fromScale(1, 1),
    BackgroundTransparency = 1,
    Text = "DC",
    TextColor3 = Color3.fromRGB(255, 255, 255),
    Font = Enum.Font.GothamBold,
    TextSize = 12,
}, DcBadge)

local DcInfo = make("Frame", {
    Size = UDim2.new(1, -142, 1, 0),
    Position = UDim2.fromOffset(42, 0),
    BackgroundTransparency = 1,
}, DiscordRow)

make("TextLabel", {
    Size = UDim2.new(1, 0, 0, 16),
    Position = UDim2.fromOffset(0, 1),
    BackgroundTransparency = 1,
    Text = "SERVER DISCORD",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, DcInfo)

local DiscordLinkBox = make("TextBox", {
    Size = UDim2.new(1, 0, 0, 18),
    Position = UDim2.fromOffset(0, 18),
    BackgroundTransparency = 1,
    Text = DISCORD_INVITE,
    TextColor3 = Color3.fromRGB(165, 180, 252),
    Font = Enum.Font.GothamMedium,
    TextSize = 10,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextEditable = false,
    ClearTextOnFocus = false,
    ClipsDescendants = true,
}, DcInfo)

local CopyDiscordBtn = make("TextButton", {
    Size = UDim2.fromOffset(92, 32),
    Position = UDim2.new(1, 0, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundColor3 = Theme.Discord,
    Text = "COPY LINK",
    TextColor3 = Color3.fromRGB(255, 255, 255),
    Font = Enum.Font.GothamBold,
    TextSize = 11,
}, DiscordRow)
corner(CopyDiscordBtn, 7)
stroke(CopyDiscordBtn, Color3.fromRGB(129, 140, 248), 1, 0.35)

local copyResetToken = 0
CopyDiscordBtn.Activated:Connect(function()
    copyResetToken = copyResetToken + 1
    local myToken = copyResetToken
    local ok = copyToClipboard(DISCORD_INVITE)
    if ok then
        CopyDiscordBtn.Text = "COPIED!"
        CopyDiscordBtn.BackgroundColor3 = Theme.GreenDark
    else
        CopyDiscordBtn.Text = "MANUAL COPY"
        CopyDiscordBtn.BackgroundColor3 = Theme.Amber
        DiscordLinkBox:CaptureFocus()
    end
    task.delay(2, function()
        if State.Alive and copyResetToken == myToken then
            CopyDiscordBtn.Text = "COPY LINK"
            CopyDiscordBtn.BackgroundColor3 = Theme.Discord
        end
    end)
end)

------------------------------------------------------------------------
-- TAB 2: WEBHOOK
------------------------------------------------------------------------
local HookCard = makeCard(WebhookPage, 1)
makeSectionLabel(HookCard, "DISCORD WEBHOOK URL", 1)

local WebhookBox = make("TextBox", {
    Size = UDim2.new(1, 0, 0, 34),
    BackgroundColor3 = Theme.Input,
    Text = State.Config.WebhookUrl,
    PlaceholderText = "https://discord.com/api/webhooks/...",
    PlaceholderColor3 = Theme.Muted,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamMedium,
    TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Left,
    ClearTextOnFocus = false,
    ClipsDescendants = true,
    LayoutOrder = 2,
}, HookCard)
corner(WebhookBox, 8)
stroke(WebhookBox, Theme.Border, 1)
padding(WebhookBox, 10, 10, 0, 0)

local HookBtnRow = make("Frame", {
    Size = UDim2.new(1, 0, 0, 34),
    BackgroundTransparency = 1,
    LayoutOrder = 3,
}, HookCard)
make("UIListLayout", {
    FillDirection = Enum.FillDirection.Horizontal,
    Padding = UDim.new(0, 8),
}, HookBtnRow)

local SaveHookBtn = make("TextButton", {
    Size = UDim2.new(0.5, -4, 1, 0),
    BackgroundColor3 = Theme.AccentDark,
    Text = "SAVE CONFIG",
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamBold,
    TextSize = 12,
}, HookBtnRow)
corner(SaveHookBtn, 7)
stroke(SaveHookBtn, Theme.Accent, 1, 0.35)

local TestHookBtn = make("TextButton", {
    Size = UDim2.new(0.5, -4, 1, 0),
    BackgroundColor3 = Color3.fromRGB(92, 60, 12),
    Text = "⚡ TEST WEBHOOK",
    TextColor3 = Color3.fromRGB(254, 240, 138),
    Font = Enum.Font.GothamBold,
    TextSize = 12,
}, HookBtnRow)
corner(TestHookBtn, 7)
stroke(TestHookBtn, Theme.Amber, 1, 0.35)

local HookStatusLbl = make("TextLabel", {
    Size = UDim2.new(1, 0, 0, 16),
    BackgroundTransparency = 1,
    Text = State.Config.WebhookUrl ~= "" and "Config dimuat dari penyimpanan lokal." or "Tempel webhook URL lalu klik Save / Test.",
    TextColor3 = Theme.SubText,
    Font = Enum.Font.GothamMedium,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextWrapped = true,
    AutomaticSize = Enum.AutomaticSize.Y,
    LayoutOrder = 4,
}, HookCard)

local HookOptsCard = makeCard(WebhookPage, 2)
makeSectionLabel(HookOptsCard, "NOTIFICATION OPTIONS", 1)

local optSpecs = {
    { key = "WebhookEnabled",        label = "Enable Webhook Notifications" },
    { key = "NotifyPerBatch",        label = "Notif per Batch (25 fruits user → user)" },
    { key = "NotifySummary",         label = "Kirim Ringkasan Akhir Saat Semua Selesai" },
    { key = "NotifyOnError",         label = "Notif Saat Buyer Leave / Error / Stop" },
    { key = "IncludeRemainingStock", label = "Sertakan Sisa Stok Fruits Setelah Batch" },
}
for i, spec in ipairs(optSpecs) do
    local row, setFn = createToggle(HookOptsCard, spec.label, State.Config[spec.key], function(v)
        State.Config[spec.key] = v
        Storage.saveConfig()
    end)
    row.LayoutOrder = i + 1
    UI.WebhookToggles[spec.key] = setFn
end

local HookExtraCard = makeCard(WebhookPage, 3)
makeSectionLabel(HookExtraCard, "PING & ACCOUNT LABEL (OPSIONAL)", 1)

local PingBox = make("TextBox", {
    Size = UDim2.new(1, 0, 0, 32),
    BackgroundColor3 = Theme.Input,
    Text = State.Config.PingId,
    PlaceholderText = "Discord User/Role ID (mis. <@&123...> atau angka)",
    PlaceholderColor3 = Theme.Muted,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamMedium,
    TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Left,
    ClearTextOnFocus = false,
    ClipsDescendants = true,
    LayoutOrder = 2,
}, HookExtraCard)
corner(PingBox, 7)
stroke(PingBox, Theme.Border, 1)
padding(PingBox, 10, 10, 0, 0)

local TagBox = make("TextBox", {
    Size = UDim2.new(1, 0, 0, 32),
    BackgroundColor3 = Theme.Input,
    Text = State.Config.AccountTag,
    PlaceholderText = "Label Bot/Akun (mis. BOT-01) untuk multi-account",
    PlaceholderColor3 = Theme.Muted,
    TextColor3 = Theme.Text,
    Font = Enum.Font.GothamMedium,
    TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Left,
    ClearTextOnFocus = false,
    ClipsDescendants = true,
    LayoutOrder = 3,
}, HookExtraCard)
corner(TagBox, 7)
stroke(TagBox, Theme.Border, 1)
padding(TagBox, 10, 10, 0, 0)

local UnloadBtn = make("TextButton", {
    Size = UDim2.new(1, 0, 0, 34),
    BackgroundColor3 = Color3.fromRGB(38, 18, 24),
    Text = "UNLOAD / HAPUS SCRIPT DARI LAYAR",
    TextColor3 = Color3.fromRGB(252, 165, 165),
    Font = Enum.Font.GothamBold,
    TextSize = 11,
    LayoutOrder = 4,
}, WebhookPage)
corner(UnloadBtn, 8)
stroke(UnloadBtn, Color3.fromRGB(110, 42, 50), 1)

------------------------------------------------------------------------
-- TAB 3: HISTORY (PERSISTEN SAAT REJOIN)
------------------------------------------------------------------------
local HistHeaderCard = makeCard(HistoryPage, 1)
local histTopRow = make("Frame", {
    Size = UDim2.new(1, 0, 0, 30),
    BackgroundTransparency = 1,
    LayoutOrder = 1,
}, HistHeaderCard)

UI.HistoryCountLabel = make("TextLabel", {
    Size = UDim2.new(1, -124, 1, 0),
    BackgroundTransparency = 1,
    Text = "TRADE HISTORY (0 records)",
    TextColor3 = Theme.Accent,
    Font = Enum.Font.GothamBold,
    TextSize = 11,
    TextXAlignment = Enum.TextXAlignment.Left,
    TextTruncate = Enum.TextTruncate.AtEnd,
}, histTopRow)

local ClearHistoryBtn = make("TextButton", {
    Size = UDim2.fromOffset(116, 28),
    Position = UDim2.new(1, 0, 0.5, 0),
    AnchorPoint = Vector2.new(1, 0.5),
    BackgroundColor3 = Color3.fromRGB(48, 22, 28),
    Text = "CLEAR HISTORY",
    TextColor3 = Color3.fromRGB(252, 165, 165),
    Font = Enum.Font.GothamBold,
    TextSize = 11,
}, histTopRow)
corner(ClearHistoryBtn, 7)
stroke(ClearHistoryBtn, Theme.Red, 1, 0.35)

local HistoryListContainer = make("Frame", {
    Size = UDim2.new(1, 0, 0, 0),
    AutomaticSize = Enum.AutomaticSize.Y,
    BackgroundTransparency = 1,
    LayoutOrder = 2,
}, HistoryPage)
make("UIListLayout", {
    SortOrder = Enum.SortOrder.LayoutOrder,
    Padding = UDim.new(0, 7),
}, HistoryListContainer)

local function renderHistory()
    for _, ch in ipairs(HistoryListContainer:GetChildren()) do
        if ch:IsA("Frame") or ch:IsA("TextLabel") then
            ch:Destroy()
        end
    end

    local total = #State.History
    UI.HistoryCountLabel.Text = string.format("TRADE HISTORY (%d | Saves on Rejoin)", total)

    if total == 0 then
        local emptyLbl = make("TextLabel", {
            Size = UDim2.new(1, 0, 0, 48),
            BackgroundColor3 = Theme.Card,
            Text = "Belum ada riwayat trade tersimpan.",
            TextColor3 = Theme.SubText,
            Font = Enum.Font.GothamMedium,
            TextSize = 12,
        }, HistoryListContainer)
        corner(emptyLbl, 8)
        stroke(emptyLbl, Theme.BorderSoft, 1)
        return
    end

    for i = total, 1, -1 do
        local rec = State.History[i]
        local row = make("Frame", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundColor3 = Theme.Card,
            BorderSizePixel = 0,
            LayoutOrder = total - i + 1,
        }, HistoryListContainer)
        corner(row, 8)
        stroke(row, Theme.BorderSoft, 1)
        padding(row, 10, 10, 8, 8)
        make("UIListLayout", {
            SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 3),
        }, row)

        local top = make("Frame", {
            Size = UDim2.new(1, 0, 0, 18),
            BackgroundTransparency = 1,
            LayoutOrder = 1,
        }, row)

        make("TextLabel", {
            Size = UDim2.new(1, -86, 1, 0),
            BackgroundTransparency = 1,
            Text = string.format("%s  |  To: %s", tostring(rec.time or "--:--"), tostring(rec.buyer or "?")),
            TextColor3 = Theme.Text,
            Font = Enum.Font.GothamBold,
            TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, top)

        local statusStr = tostring(rec.status or "SUCCESS")
        local badgeColor = Theme.Green
        if statusStr == "FAILED" then
            badgeColor = Theme.Red
        elseif statusStr == "CANCELLED" or statusStr == "STOPPED" then
            badgeColor = Theme.Amber
        end

        local badge = make("TextLabel", {
            Size = UDim2.fromOffset(78, 18),
            Position = UDim2.new(1, 0, 0.5, 0),
            AnchorPoint = Vector2.new(1, 0.5),
            BackgroundColor3 = Theme.Input,
            Text = statusStr,
            TextColor3 = badgeColor,
            Font = Enum.Font.GothamBold,
            TextSize = 10,
        }, top)
        corner(badge, 5)
        stroke(badge, badgeColor, 1, 0.45)

        make("TextLabel", {
            Size = UDim2.new(1, 0, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
            BackgroundTransparency = 1,
            Text = tostring(rec.items or "-") .. (rec.batch and rec.batch ~= "" and ("  •  " .. rec.batch) or ""),
            TextColor3 = Theme.SubText,
            Font = Enum.Font.GothamMedium,
            TextSize = 11,
            TextWrapped = true,
            TextXAlignment = Enum.TextXAlignment.Left,
            LayoutOrder = 2,
        }, row)
    end
end

local function addHistory(buyer, itemsText, batchText, status)
    table.insert(State.History, {
        time = os.date("%H:%M:%S"),
        date = os.date("%d/%m"),
        buyer = tostring(buyer or "?"),
        items = tostring(itemsText or "-"),
        batch = tostring(batchText or ""),
        status = tostring(status or "SUCCESS"),
    })
    while #State.History > MAX_HISTORY_ENTRIES do
        table.remove(State.History, 1)
    end
    Storage.saveHistory()
    renderHistory()
end

------------------------------------------------------------------------
-- UPDATE LOGIC & CLEAR TERPISAH
------------------------------------------------------------------------
local function setStatus(text, pillText)
    State.StatusText = text
    if pillText then State.PillStatus = pillText end
    UI.PillStatusLabel.Text = State.PillStatus
    updateTradeSummary()
end

updateTradeSummary = function()
    local totalReq = 0
    local activeMuts = 0
    for _, def in ipairs(MUTATIONS) do
        local sel = State.Selection[def.key]
        if sel and sel.enabled and sel.qty > 0 then
            totalReq = totalReq + sel.qty
            activeMuts = activeMuts + 1
        end
    end
    local batches = totalReq > 0 and math.ceil(totalReq / MAX_BATCH_SIZE) or 0
    local targetTxt = State.BuyerInput ~= "" and State.BuyerInput or "None"
    UI.StatusBar.Text = string.format(
        "Status: %s | Selected: %d Fruits (%d Mutasi, %d Batch) | Target: %s",
        State.StatusText, totalReq, activeMuts, batches, targetTxt
    )
end

local function refreshStockAndBuyer()
    local counts = GameAdapter.countStock()
    State.Stock = counts
    for _, def in ipairs(MUTATIONS) do
        local ctrl = UI.MutationControls[def.key]
        if ctrl then
            ctrl.stockLbl.Text = "Stok: " .. tostring(counts[def.key] or 0)
        end
    end
    if State.BuyerInput == "" then
        UI.BuyerStatus.Text = "Target: Belum diisi"
        UI.BuyerStatus.TextColor3 = Theme.SubText
    else
        local plr = GameAdapter.findBuyer(State.BuyerInput)
        if plr then
            UI.BuyerStatus.Text = string.format("Target ditemukan: %s (@%s)", plr.DisplayName, plr.Name)
            UI.BuyerStatus.TextColor3 = Theme.Green
        else
            UI.BuyerStatus.Text = "Target belum ditemukan di server ini"
            UI.BuyerStatus.TextColor3 = Theme.Amber
        end
    end
end

-- CLEAR TRADE: HANYA reset tab Trade (TIDAK menyentuh Webhook, History, maupun Discord)
local function clearTradeOnly()
    State.BuyerInput = ""
    BuyerBox.Text = ""
    for _, def in ipairs(MUTATIONS) do
        State.Selection[def.key].enabled = false
        State.Selection[def.key].qty = 0
        State.Selection[def.key].minPct = 0
        UI.MutationControls[def.key].sync()
    end
    State.StatusText = "Cleared"
    if not State.Trading then
        State.PillStatus = "Idle"
        UI.PillStatusLabel.Text = "Idle"
    end
    refreshStockAndBuyer()
    updateTradeSummary()
end

BuyerBox:GetPropertyChangedSignal("Text"):Connect(function()
    State.BuyerInput = BuyerBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
    refreshStockAndBuyer()
    updateTradeSummary()
end)

ClearTradeBtn.Activated:Connect(clearTradeOnly)

ClearHistoryBtn.Activated:Connect(function()
    State.History = {}
    Storage.saveHistory()
    renderHistory()
end)

local function persistWebhookFields()
    State.Config.WebhookUrl = WebhookBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
    State.Config.PingId = PingBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
    State.Config.AccountTag = TagBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
    Storage.saveConfig()
end

WebhookBox.FocusLost:Connect(persistWebhookFields)
PingBox.FocusLost:Connect(persistWebhookFields)
TagBox.FocusLost:Connect(persistWebhookFields)

SaveHookBtn.Activated:Connect(function()
    persistWebhookFields()
    HookStatusLbl.Text = "Tersimpan! Tidak akan hilang saat rejoin."
    HookStatusLbl.TextColor3 = Theme.Green
end)

TestHookBtn.Activated:Connect(function()
    persistWebhookFields()
    HookStatusLbl.Text = "Mengirim test embed..."
    HookStatusLbl.TextColor3 = Theme.Amber
    task.spawn(function()
        local ok, msg = Webhook.sendEmbed(
            "Webhook Connected",
            "Notifikasi dari **" .. SCRIPT_TITLE .. "** aktif dan siap mengirim log per batch.",
            2282478,
            {
                { name = "Player", value = "`" .. LocalPlayer.Name .. "`", inline = true },
                { name = "Time", value = "`" .. os.date("%H:%M:%S") .. "`", inline = true },
            },
            false
        )
        if not State.Alive then return end
        if ok then
            HookStatusLbl.Text = "Test webhook berhasil terkirim!"
            HookStatusLbl.TextColor3 = Theme.Green
        else
            HookStatusLbl.Text = "Test gagal: " .. tostring(msg)
            HookStatusLbl.TextColor3 = Theme.Red
        end
    end)
end)

------------------------------------------------------------------------
-- START / STOP AUTO TRADE
------------------------------------------------------------------------
local function getStartLabel()
    local cam = workspace.CurrentCamera
    local small = cam and (cam.ViewportSize.X < 380) or false
    return small and "▶ START" or "▶ START TRADE"
end

StartTradeBtn.Activated:Connect(function()
    if State.Trading then return end
    local buyerPlayer = GameAdapter.findBuyer(State.BuyerInput)
    if not buyerPlayer then
        setStatus("Buyer tidak ditemukan di server!", "No Buyer")
        Webhook.sendError(State.BuyerInput, "Buyer tidak ditemukan di server")
        return
    end

    local batches, totalPicked = GameAdapter.buildBatches()
    if totalPicked == 0 then
        setStatus("Belum ada fruit yang cocok / dipilih!", "No Items")
        return
    end

    State.Trading = true
    State.StopRequested = false
    State.SessionStart = os.clock()
    StartTradeBtn.Text = "RUNNING..."
    StartTradeBtn.BackgroundColor3 = Color3.fromRGB(22, 101, 52)

    task.spawn(function()
        local deliveredTotal = 0
        local allSummaryParts = {}
        local totalBatches = #batches

        for i, batch in ipairs(batches) do
            if State.StopRequested or not State.Alive then
                addHistory(buyerPlayer.Name, GameAdapter.formatBatchSummary(batch), string.format("Batch %d/%d", i, totalBatches), "STOPPED")
                break
            end

            if State.AutoFollow and not buyerPlayer.Parent then
                buyerPlayer = GameAdapter.findBuyer(State.BuyerInput)
            end
            if not buyerPlayer or not buyerPlayer.Parent then
                setStatus("Buyer keluar server!", "Buyer Left")
                addHistory(State.BuyerInput, GameAdapter.formatBatchSummary(batch), string.format("Batch %d/%d", i, totalBatches), "FAILED")
                Webhook.sendError(State.BuyerInput, "Buyer keluar server sebelum Batch " .. i)
                break
            end

            local bSummary = GameAdapter.formatBatchSummary(batch)
            setStatus(string.format("Sending Batch %d/%d (%d fruits)...", i, totalBatches, #batch), string.format("Batch %d/%d", i, totalBatches))

            local ok, err = GameAdapter.executeBatch(buyerPlayer, batch)
            if ok then
                deliveredTotal = deliveredTotal + #batch
                table.insert(allSummaryParts, string.format("B%d: %s", i, bSummary))
                addHistory(buyerPlayer.Name, bSummary, string.format("Batch %d/%d", i, totalBatches), "SUCCESS")
                local stockNow = GameAdapter.countStock()
                Webhook.sendBatch(buyerPlayer.Name, i, totalBatches, bSummary, #batch, stockNow)
            else
                local st = (err == "Dihentikan user") and "STOPPED" or "FAILED"
                addHistory(buyerPlayer.Name, bSummary, string.format("Batch %d/%d", i, totalBatches), st)
                if st == "FAILED" then
                    Webhook.sendError(buyerPlayer.Name, err)
                end
                setStatus("Berhenti: " .. tostring(err), st)
                break
            end

            if i < totalBatches and not State.StopRequested then
                setStatus(string.format("Menunggu batch %d/%d...", i + 1, totalBatches), "Cooldown")
                task.wait(1.2)
            end
        end

        local elapsed = State.SessionStart and (os.clock() - State.SessionStart) or 0
        if deliveredTotal > 0 and not State.StopRequested then
            setStatus(string.format("Selesai! Terkirim %d fruits (%d batch).", deliveredTotal, totalBatches), "Done")
            Webhook.sendSummary(buyerPlayer and buyerPlayer.Name or State.BuyerInput, deliveredTotal, totalBatches, table.concat(allSummaryParts, "\n"), elapsed)
        elseif State.StopRequested then
            setStatus("Auto Trade dihentikan.", "Stopped")
        end

        State.Trading = false
        State.StopRequested = false
        StartTradeBtn.Text = getStartLabel()
        StartTradeBtn.BackgroundColor3 = Theme.GreenDark
        refreshStockAndBuyer()
    end)
end)

StopTradeBtn.Activated:Connect(function()
    if State.Trading then
        State.StopRequested = true
        setStatus("Menghentikan...", "Stopping")
    else
        setStatus("Ready", "Idle")
    end
end)

------------------------------------------------------------------------
-- MINIMIZE / RESTORE KE FLOATING PILL
------------------------------------------------------------------------
local function setMinimized(flag)
    State.Minimized = flag
    MainFrame.Visible = not flag
    MiniPill.Visible = flag
    if flag then
        clampFrameToViewport(MiniPill)
    else
        clampFrameToViewport(MainFrame)
    end
end

MinBtn.Activated:Connect(function()
    setMinimized(true)
end)

CloseBtn.Activated:Connect(function()
    setMinimized(true)
end)

attachDrag(Header, MainFrame, nil)
attachDrag(MiniPill, MiniPill, function()
    setMinimized(false)
end)

------------------------------------------------------------------------
-- RESPONSIVE LAYOUT (LANDSCAPE & PORTRAIT ANTI-KEPOTONG)
------------------------------------------------------------------------
local function applyResponsiveLayout()
    local cam = workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    if vp.X <= 0 or vp.Y <= 0 then return end
    local insetTop = math.max(0, GuiService:GetGuiInset().Y)

    local isPortrait = (vp.Y > vp.X) or (vp.X < 620)
    local winW, winH
    if isPortrait then
        winW = math.floor(math.clamp(vp.X - 16, 286, 480))
        winH = math.floor(math.clamp(vp.Y - insetTop - 26, 360, 620))
    else
        winW = math.floor(math.clamp(vp.X - 40, 520, 740))
        winH = math.floor(math.clamp(vp.Y - insetTop - 28, 320, 480))
    end

    MainFrame.Size = UDim2.fromOffset(winW, winH)

    if State.LastOrientationPortrait ~= nil and State.LastOrientationPortrait ~= isPortrait then
        MainFrame.Position = UDim2.fromOffset(
            math.floor(vp.X * 0.5),
            math.floor((vp.Y + insetTop) * 0.5)
        )
    end
    State.LastOrientationPortrait = isPortrait
    clampFrameToViewport(MainFrame, winW, winH)

    local pillW = math.floor(math.clamp(vp.X - 24, 224, 272))
    MiniPill.Size = UDim2.fromOffset(pillW, 52)
    clampFrameToViewport(MiniPill, pillW, 52)

    -- Hitung kolom & tinggi grid mutasi secara eksplisit (anti-kepotong di semua executor)
    local innerGridW = winW - 54
    local cols = 1
    if innerGridW >= 540 then
        cols = 3
    elseif innerGridW >= 340 then
        cols = 2
    end
    local gap = 8
    local cellH = 106
    local cellW = math.max(130, math.floor((innerGridW - gap * (cols - 1)) / cols))
    local rows = math.ceil(#MUTATIONS / cols)
    MutGridLayout.CellSize = UDim2.fromOffset(cellW, cellH)
    MutGridFrame.Size = UDim2.new(1, 0, 0, rows * cellH + (rows - 1) * gap)

    local small = (winW < 380)
    ClearTradeBtn.Text = small and "CLEAR" or "CLEAR TRADE"
    if not State.Trading then
        StartTradeBtn.Text = small and "▶ START" or "▶ START TRADE"
    end
    ClearTradeBtn.TextSize = small and 11 or 12
    StartTradeBtn.TextSize = small and 11 or 12
    StopTradeBtn.TextSize = small and 11 or 12
    TitleLabel.TextSize = small and 15 or 17
    SubtitleLabel.TextSize = small and 10 or 11
    for _, tabName in ipairs(TAB_LIST) do
        UI.TabButtons[tabName].TextSize = small and 11 or 13
    end
end

local camConn
local function bindCamera()
    if camConn then camConn:Disconnect() end
    local cam = workspace.CurrentCamera
    if cam then
        camConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
    end
end

bindCamera()
track(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
    bindCamera()
    applyResponsiveLayout()
end))

------------------------------------------------------------------------
-- UNLOAD / CLEANUP
------------------------------------------------------------------------
local function destroyScript()
    State.Alive = false
    State.StopRequested = true
    State.Trading = false
    if camConn then
        camConn:Disconnect()
        camConn = nil
    end
    for _, c in ipairs(Connections) do
        pcall(function() c:Disconnect() end)
    end
    table.clear(Connections)
    if ScreenGui and ScreenGui.Parent then
        ScreenGui:Destroy()
    end
    Env.__LINZZX_TRADE_CLEANUP = nil
end

UnloadBtn.Activated:Connect(destroyScript)
Env.__LINZZX_TRADE_CLEANUP = destroyScript

------------------------------------------------------------------------
-- INISIALISASI AWAL & BACKGROUND REFRESH
------------------------------------------------------------------------
applyResponsiveLayout()
renderHistory()
refreshStockAndBuyer()
updateTradeSummary()

task.spawn(function()
    local tickCount = 0
    while State.Alive do
        if State.Trading and State.SessionStart then
            local sec = math.max(0, math.floor(os.clock() - State.SessionStart))
            UI.PillTimerLabel.Text = string.format("%02d:%02d", math.floor(sec / 60), sec % 60)
        end
        tickCount = tickCount + 1
        if tickCount >= 2 then
            tickCount = 0
            pcall(refreshStockAndBuyer)
        end
        task.wait(1)
    end
end)
