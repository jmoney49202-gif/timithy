-- Happy Time | Blox Raiders [BETA] | Safe Silent Aim + Drawing ESP + FOV Circle
-- All features OFF on load. Named configs. Visible-preferred aim.
--
-- FIX BUILD 3 (target acquisition lock-up):
--   * Real fix: a stale/nil target after the reload-triggering shot used to fall
--     through to a replay with the ORIGINAL ray, and FindPartOnRay* returned nil
--     for the part. hit.Instance.Parent threw before the reload timer was
--     scheduled. Every branch now either returns a real result or replays the
--     untouched original at the OUTER level, so no throw can escape the hook.
--   * getAimPosition resolves the aim BEFORE the hit roll, and returns
--     (position, bodyPart). The redirect hands back the enemy's real BasePart.
--   * The marker part is still positioned at the hit point and stays in
--     Workspace so the game's own follow-up ray does not retarget off the aim,
--     but it is no longer the instance reported as hit.
--   * Point-blank geometry probe: if the muzzle sits inside concrete the
--     redirect is abandoned and the original ray is replayed. No fabricated hits.
--   * Both line-of-sight gates demoted to a preference. Blocked targets cost
--     Config.SilentFOV * 0.75 of screen distance and the selection radius is
--     widened to Config.SilentFOV * 2.
--   * Redirect keeps the ORIGINAL direction's exact magnitude: same length,
--     different heading, so the game's own max-range trim still passes.
--   * Whole hook body is pcall'd and the message is printed to the executor
--     console instead of dying silently.
--   * All three namecall branches (Raycast, FindPartOnRay,
--     FindPartOnRayWithIgnoreList) carry fixes 1-5 identically. Legacy branches
--     rebuild the Ray; argument positions survive the rebuild and the replay.

local Rayfield = loadstring(game:HttpGet('https://sirius.menu/rayfield'))()

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local UIS = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

local MARK = "SILENT_HIT"

-- ============================================================
-- CONFIG — everything OFF on start
-- ============================================================
local Config = {
    SilentAim = false,
    SilentFOV = 45,
    SilentPart = "Head",
    Prediction = 0.05,
    HitMin = 55,
    HitMax = 80,
    ESP = false,
    ESPBox = false,
    ESPHealth = false,
    ESPName = false,
    ESPDist = false,
    ESPRange = 250,
    ESPColor = Color3.fromRGB(0, 255, 120),
    FOVCircle = false,
    WalkSpeed = 16,
    JumpPower = 50,
    InfiniteJump = false,
    Noclip = false,
    AntiKick = false,
    AntiAFK = false,
}

local hasDrawing = false
pcall(function()
    hasDrawing = Drawing ~= nil and Drawing.new ~= nil
end)

-- ============================================================
-- FILTERS
-- ============================================================
local function isModel(model)
    if not model:IsA("Model") then return false end
    if model == LocalPlayer.Character then return false end
    if Players:GetPlayerFromCharacter(model) then return false end
    return model:FindFirstChildOfClass("Humanoid") ~= nil
end

local function getRoot(model)
    return model:FindFirstChild("HumanoidRootPart")
        or model:FindFirstChild("UpperTorso")
        or model:FindFirstChild("Torso")
end

local function getTargetPart(model)
    if Config.SilentPart == "Head" then
        return model:FindFirstChild("Head") or getRoot(model)
    elseif Config.SilentPart == "HumanoidRootPart" then
        return getRoot(model)
    else
        return model:FindFirstChild("Torso")
            or model:FindFirstChild("UpperTorso")
            or getRoot(model)
    end
end

local function isAlive(model)
    local hum = model:FindFirstChildOfClass("Humanoid")
    return hum ~= nil and hum.Health > 0
end

local function isTeammate(model)
    local plr = Players:GetPlayerFromCharacter(model)
    if not plr or not LocalPlayer.Team then return false end
    return plr.Team == LocalPlayer.Team
end

-- ============================================================
-- VISIBILITY — preference, not veto
-- ============================================================
local function clearLine(pos, ignoreParent)
    local origin = Camera.CFrame.Position
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { LocalPlayer.Character, ignoreParent }
    return Workspace:Raycast(origin, pos - origin, params) == nil
end

local function inFrontCone(pos)
    local to = pos - Camera.CFrame.Position
    if to.Magnitude < 1 then return true end
    return Camera.CFrame.LookVector:Dot(to.Unit) > math.cos(math.rad(35))
end

-- ============================================================
-- CANDIDATES
-- ============================================================
local candidates = {}
local lastScan = 0

local function collectModels(parent, out)
    for _, obj in ipairs(parent:GetChildren()) do
        if obj:IsA("Model") then
            if obj ~= LocalPlayer.Character and obj:FindFirstChildOfClass("Humanoid") then
                table.insert(out, obj)
            end
        elseif obj:IsA("Folder") then
            collectModels(obj, out)
        end
    end
end

local function refreshCandidates()
    local now = tick()
    if now - lastScan < 0.25 then return end
    lastScan = now
    local list = {}
    collectModels(Workspace, list)
    candidates = list
end

-- ============================================================
-- TARGETING
-- ============================================================
local currentTarget = nil
local lastTargetScan = 0

local function updateTarget()
    if not Config.SilentAim then
        currentTarget = nil
        return
    end
    local now = tick()
    if now - lastTargetScan < 0.05 then return end
    lastTargetScan = now

    local best, bestDist = nil, Config.SilentFOV * 2
    local center = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)

    for _, model in ipairs(candidates) do
        if model.Parent and isAlive(model) and not isTeammate(model) then
            local part = getTargetPart(model)
            if part then
                local pos = part.Position
                if inFrontCone(pos) then
                    local sp, onScreen = Camera:WorldToViewportPoint(pos)
                    if onScreen and sp.Z > 0 then
                        local d = (Vector2.new(sp.X, sp.Y) - center).Magnitude
                        if not clearLine(pos, part.Parent) then
                            d = d + Config.SilentFOV * 0.75
                        end
                        if d < bestDist then
                            best, bestDist = model, d
                        end
                    end
                end
            end
        end
    end
    currentTarget = best
end

local function rollHit()
    local lo = math.clamp(math.floor(Config.HitMin), 1, 100)
    local hi = math.clamp(math.floor(Config.HitMax), lo, 100)
    return math.random(1, 100) <= math.random(lo, hi)
end

local aimMarker = nil

local function markerFor()
    if aimMarker and aimMarker.Parent then return aimMarker end
    local m = Instance.new("Part")
    m.Name = MARK
    m.Anchored = true
    m.CanCollide = false
    m.CanTouch = false
    m.CanQuery = true
    m.Transparency = 1
    m.Size = Vector3.new(0.2, 0.2, 0.2)
    m.Parent = Workspace
    aimMarker = m
    return m
end

local function getAimPosition()
    local model = currentTarget
    if not model or not model.Parent then return nil end
    if not isAlive(model) or isTeammate(model) then return nil end
    local part = getTargetPart(model)
    if not part then return nil end

    local basePos = part.Position
    if not inFrontCone(basePos) then return nil end

    local pos = basePos
    if Config.Prediction > 0 and part:IsA("BasePart") then
        local lead = basePos + part.AssemblyLinearVelocity * Config.Prediction
        if inFrontCone(lead) then
            pos = lead
        end
    end
    return pos, part
end

-- ============================================================
-- FIRING GATE (never blocks a shot outright)
-- ============================================================
local lastMouseDown = 0

UIS.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        lastMouseDown = tick()
    end
end)

local function isMouseOverGui()
    -- GetGuiObjectsAtPosition takes inset-adjusted coords, GetMouseLocation does not.
    local m = UIS:GetMouseLocation()
    local inset = GuiService:GetGuiInset()
    local gui = GuiService:GetGuiObjectsAtPosition(m.X - inset.X, m.Y - inset.Y)
    return gui ~= nil and #gui > 0
end

local function isFiring()
    if UIS:GetFocusedTextBox() then return false end
    if GuiService.MenuIsOpen then return false end
    if isMouseOverGui() then return false end
    if UIS:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return true end
    return tick() - lastMouseDown < 0.35
end

-- ============================================================
-- SHOT RAY CHECK
-- ============================================================
-- The origin only has to sit near the camera (head-height, first-person,
-- over-the-shoulder and part-based origins all land inside this sphere).
-- Deliberately not keyed to the firing gate: a shot the game started is a shot.
local function isShotRay(origin, magnitude)
    if not Config.SilentAim then return false end
    if magnitude < 0.001 then return false end
    if (origin - Camera.CFrame.Position).Magnitude > 6 then return false end
    return true
end

-- ============================================================
-- GEOMETRY PROBE — point blank, the muzzle can be inside concrete
-- ============================================================
local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Exclude
probeParams.FilterDescendantsInstances = { LocalPlayer.Character }

local function probeAhead(origin, direction)
    local probe = Workspace:Raycast(origin, direction.Unit * 1.5, probeParams)
    if not probe then return true end
    return (probe.Position - origin).Magnitude > 0.6
end

-- ============================================================
-- REDIRECT — resolves target first, returns the REAL body part
-- ============================================================
-- Returns origin, direction, bodyPart. nil means "replay the untouched call".
-- The dose keeps the original direction's exact magnitude so the game's own
-- max-range trim and hit test still pass.
local function redirectShot(origin, direction)
    local aim, part = getAimPosition()
    if not aim or not part then return nil end
    local delta = aim - origin
    if delta.Magnitude < 0.05 then return nil end
    if not probeAhead(origin, delta) then return nil end
    if not rollHit() then return nil end

    local okM, marker = pcall(markerFor)
    if not okM or not marker then return nil end
    pcall(function() marker.CFrame = CFrame.new(aim) end)

    return origin, delta.Unit * direction.Magnitude, part
end

-- ============================================================
-- HOOKS — only the raycast methods the game actually shoots with
-- ============================================================
if hookmetamethod then
    local oldNamecall
    oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
        local okBody, a, b, c = pcall(function(...)
            local method = getnamecallmethod()

            if Config.AntiKick and method == "Kick" and self == LocalPlayer then
                return false
            end

            if Config.SilentAim and not checkcaller() and typeof(self) == "Instance" then
                if method == "Raycast" then
                    local args = { ... }
                    local origin, direction = args[1], args[2]
                    if typeof(origin) == "Vector3" and typeof(direction) == "Vector3"
                        and isShotRay(origin, direction.Magnitude)
                    then
                        local o, nd, part = redirectShot(origin, direction)
                        if o then
                            args[1] = o
                            args[2] = nd
                            local hit = oldNamecall(self, table.unpack(args))
                            if hit and hit.Instance then return true, hit end
                        end
                        return true, oldNamecall(self, table.unpack(args))
                    end
                elseif method == "FindPartOnRay"
                    or method == "FindPartOnRayWithIgnoreList"
                    or method == "FindPartOnRayWithWhitelist"
                then
                    local args = { ... }
                    local ray = args[1]
                    if typeof(ray) == "Ray" and isShotRay(ray.Origin, ray.Direction.Magnitude) then
                        local o, nd, part = redirectShot(ray.Origin, ray.Direction)
                        if o then
                            args[1] = Ray.new(o, nd)
                            -- legacy call returns (part, position): if it comes
                            -- back with no part, restore the Ray and replay
                            local hitPart, hitPos = oldNamecall(self, table.unpack(args))
                            if hitPart then return true, hitPart, hitPos end
                        end
                        args[1] = ray
                        return true, oldNamecall(self, table.unpack(args))
                    end
                end
            end
            return true, oldNamecall(self, ...)
        end, ...)

        if not okBody then
            print("[Happy Time] namecall error: " .. tostring(a))
            return oldNamecall(self, ...)
        end
        if a == false then return end
        return b, c
    end)
end

-- ============================================================
-- WALKSPEED / JUMP / NOCLIP / IJK
-- ============================================================
RunService.Heartbeat:Connect(function()
    local char = LocalPlayer.Character
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum then
        if hum.WalkSpeed ~= Config.WalkSpeed then hum.WalkSpeed = Config.WalkSpeed end
        if hum.JumpPower ~= Config.JumpPower then hum.JumpPower = Config.JumpPower end
    end
end)

UIS.JumpRequest:Connect(function()
    if Config.InfiniteJump then
        local hum = LocalPlayer.Character
            and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
        if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
    end
end)

RunService.Stepped:Connect(function()
    if Config.Noclip then
        local char = LocalPlayer.Character
        if char then
            for _, v in ipairs(char:GetDescendants()) do
                if v:IsA("BasePart") and v.CanCollide then v.CanCollide = false end
            end
        end
    end
end)

LocalPlayer.Idled:Connect(function()
    if Config.AntiAFK then
        local vu = game:GetService("VirtualUser")
        vu:CaptureController()
        vu:ClickButton2(Vector2.new())
    end
end)

-- ============================================================
-- DRAWING ESP
-- ============================================================
local espCache = {}

local function newDrawing(class, props)
    local d = Drawing.new(class)
    for k, v in pairs(props) do
        pcall(function() d[k] = v end)
    end
    return d
end

local function getSet()
    return {
        box  = newDrawing("Square", { Color = Config.ESPColor, Thickness = 1.5, Filled = false }),
        hpBg = newDrawing("Square", { Color = Color3.fromRGB(15, 15, 15), Thickness = 0, Filled = true }),
        hp   = newDrawing("Square", { Color = Config.ESPColor, Thickness = 0, Filled = true }),
        name = newDrawing("Text",   { Color = Color3.new(1, 1, 1), Size = 13, Center = true, Outline = true }),
        dist = newDrawing("Text",   { Color = Color3.new(1, 1, 1), Size = 11, Center = true, Outline = true }),
    }
end

local function hideSet(set)
    for _, d in pairs(set) do pcall(function() d.Visible = false end) end
end

local function destroySet(set)
    for _, d in pairs(set) do pcall(function() d:Remove() end) end
end

local function updateESP()
    for model, set in pairs(espCache) do
        if not model.Parent or not isAlive(model) then
            destroySet(set)
            espCache[model] = nil
        end
    end

    for _, model in ipairs(candidates) do
        if model.Parent and isAlive(model) and not isTeammate(model) then
            local root = getRoot(model)
            local hum = model:FindFirstChildOfClass("Humanoid")
            if root and hum then
                local dist = (Camera.CFrame.Position - root.Position).Magnitude
                local set = espCache[model]
                if dist <= Config.ESPRange then
                    if not set then
                        set = getSet()
                        espCache[model] = set
                    end
                    local top = Camera:WorldToViewportPoint(root.Position + Vector3.new(0, 3, 0))
                    local bot = Camera:WorldToViewportPoint(root.Position - Vector3.new(0, 3, 0))
                    local rp  = Camera:WorldToViewportPoint(root.Position)
                    if rp.Z > 0 then
                        local h = math.max(math.abs(bot.Y - top.Y), 8)
                        local w = h * 0.55
                        local x, y = rp.X - w / 2, top.Y

                        set.box.Visible = Config.ESP and Config.ESPBox
                        set.box.Position = Vector2.new(x, y)
                        set.box.Size = Vector2.new(w, h)
                        set.box.Color = Config.ESPColor

                        local ratio = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
                        set.hpBg.Visible = Config.ESP and Config.ESPHealth
                        set.hpBg.Position = Vector2.new(x - 5, y)
                        set.hpBg.Size = Vector2.new(3, h)
                        set.hp.Visible = Config.ESP and Config.ESPHealth
                        set.hp.Position = Vector2.new(x - 5, y + h * (1 - ratio))
                        set.hp.Size = Vector2.new(3, h * ratio)
                        set.hp.Color = Color3.fromRGB(255, 60, 60):Lerp(
                            Color3.fromRGB(60, 255, 60), ratio)

                        set.name.Visible = Config.ESP and Config.ESPName
                        set.name.Text = Config.ESPName and model.Name or ""
                        set.name.Position = Vector2.new(rp.X, y - 14)
                        set.dist.Visible = Config.ESP and Config.ESPDist
                        set.dist.Text = Config.ESPDist and (math.floor(dist) .. "m") or ""
                        set.dist.Position = Vector2.new(rp.X, y + h + 2)
                    else
                        hideSet(set)
                    end
                elseif set then
                    hideSet(set)
                end
            end
        end
    end
end

-- FOV circle
local fovCircle = nil
if hasDrawing then
    fovCircle = Drawing.new("Circle")
    fovCircle.Thickness = 1
    fovCircle.NumSides = 64
    fovCircle.Radius = Config.SilentFOV
    fovCircle.Color = Color3.fromRGB(0, 255, 120)
    fovCircle.Transparency = 0.5
    fovCircle.Filled = false
    fovCircle.Visible = false
end

local function updateFOV()
    if not fovCircle then return end
    fovCircle.Visible = Config.SilentAim and Config.FOVCircle
    fovCircle.Position = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y / 2)
    fovCircle.Radius = Config.SilentFOV
end

-- ============================================================
-- NAMED CONFIG SAVE / LOAD
-- ============================================================
local CONFIG_DIR = "HappyTime_Configs"
local uiRefs = {}

local function ensureDir()
    pcall(function()
        if makefolder then makefolder(CONFIG_DIR) end
    end)
end

local function sanitize(name)
    return (tostring(name):gsub("[^%w_%-]", "_"))
end

local function encodeConfig()
    local out = {}
    for k, v in pairs(Config) do
        if typeof(v) == "Color3" then
            out[k] = { v.R * 255, v.G * 255, v.B * 255 }
        else
            out[k] = v
        end
    end
    return out
end

local function decodeConfig(tbl)
    for k, v in pairs(tbl) do
        if Config[k] ~= nil then
            if typeof(Config[k]) == "Color3" and type(v) == "table" and #v == 3 then
                Config[k] = Color3.fromRGB(v[1], v[2], v[3])
            elseif type(v) == typeof(Config[k]) then
                Config[k] = v
            end
        end
    end
end

local function applyToUI()
    for key, ref in pairs(uiRefs) do
        if ref and ref.Set then
            pcall(function() ref:Set(Config[key]) end)
        end
    end
end

local function notify(title, content)
    pcall(function()
        Rayfield:Notify({ Title = title, Content = content, Duration = 3 })
    end)
end

local function saveNamedConfig(name)
    if not writefile then
        notify("Happy Time", "Executor has no writefile")
        return
    end
    ensureDir()
    local path = CONFIG_DIR .. "/" .. sanitize(name) .. ".json"
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode(encodeConfig())
    end)
    if ok and encoded then
        pcall(writefile, path, encoded)
        notify("Happy Time", "Saved config: " .. name)
    end
end

local function loadNamedConfig(name)
    if not isfile or not readfile then
        notify("Happy Time", "Executor has no readfile")
        return
    end
    ensureDir()
    local path = CONFIG_DIR .. "/" .. sanitize(name) .. ".json"
    if not isfile(path) then
        notify("Happy Time", "No config named: " .. name)
        return
    end
    local ok, raw = pcall(readfile, path)
    if not ok or not raw then return end
    local ok2, tbl = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if ok2 and type(tbl) == "table" then
        decodeConfig(tbl)
        applyToUI()
        notify("Happy Time", "Loaded config: " .. name)
    end
end

local function deleteNamedConfig(name)
    if not delfile then return end
    ensureDir()
    local path = CONFIG_DIR .. "/" .. sanitize(name) .. ".json"
    if isfile and isfile(path) then
        pcall(delfile, path)
        notify("Happy Time", "Deleted config: " .. name)
    end
end

-- ============================================================
-- UI
-- ============================================================
local Window = Rayfield:CreateWindow({
    Name = "Happy Time",
    LoadingTitle = "Happy Time",
    LoadingSubtitle = "Blox Raiders [BETA]",
    ConfigurationSaving = {
        Enabled = false,
        FolderName = "HappyTime",
        FileName = "Unused",
    },
    KeySystem = false,
})

local Combat = Window:CreateTab("Combat", nil)
local Visuals = Window:CreateTab("Visuals", nil)
local PlayerTab = Window:CreateTab("Player", nil)
local Misc = Window:CreateTab("Misc", nil)
local ConfigTab = Window:CreateTab("Config", nil)

Combat:CreateSection("Silent Aim — visible-preferred")
uiRefs.SilentAim = Combat:CreateToggle({
    Name = "Silent Aim",
    CurrentValue = Config.SilentAim,
    Callback = function(v) Config.SilentAim = v end,
})
uiRefs.SilentPart = Combat:CreateDropdown({
    Name = "Target Part",
    Options = { "Head", "HumanoidRootPart", "Torso" },
    CurrentOption = Config.SilentPart,
    Callback = function(v) Config.SilentPart = v end,
})
uiRefs.SilentFOV = Combat:CreateSlider({
    Name = "FOV",
    Range = { 10, 90 },
    Increment = 5,
    CurrentValue = Config.SilentFOV,
    Callback = function(v) Config.SilentFOV = v end,
})
uiRefs.Prediction = Combat:CreateSlider({
    Name = "Prediction",
    Range = { 0, 0.2 },
    Increment = 0.01,
    CurrentValue = Config.Prediction,
    Callback = function(v) Config.Prediction = v end,
})
uiRefs.HitMin = Combat:CreateSlider({
    Name = "Hit Chance Min %",
    Range = { 20, 90 },
    Increment = 5,
    CurrentValue = Config.HitMin,
    Callback = function(v) Config.HitMin = v end,
})
uiRefs.HitMax = Combat:CreateSlider({
    Name = "Hit Chance Max %",
    Range = { 30, 100 },
    Increment = 5,
    CurrentValue = Config.HitMax,
    Callback = function(v) Config.HitMax = v end,
})

Visuals:CreateSection("Drawing ESP")
uiRefs.ESP = Visuals:CreateToggle({ Name = "ESP Master", CurrentValue = Config.ESP, Callback = function(v) Config.ESP = v end })
uiRefs.ESPBox = Visuals:CreateToggle({ Name = "Box", CurrentValue = Config.ESPBox, Callback = function(v) Config.ESPBox = v end })
uiRefs.ESPHealth = Visuals:CreateToggle({ Name = "Health Bar", CurrentValue = Config.ESPHealth, Callback = function(v) Config.ESPHealth = v end })
uiRefs.ESPName = Visuals:CreateToggle({ Name = "Name", CurrentValue = Config.ESPName, Callback = function(v) Config.ESPName = v end })
uiRefs.ESPDist = Visuals:CreateToggle({ Name = "Distance", CurrentValue = Config.ESPDist, Callback = function(v) Config.ESPDist = v end })
uiRefs.ESPRange = Visuals:CreateSlider({ Name = "Max Distance", Range = { 50, 600 }, Increment = 50, CurrentValue = Config.ESPRange, Callback = function(v) Config.ESPRange = v end })
uiRefs.ESPColor = Visuals:CreateColorPicker({ Name = "ESP Color", Color = Config.ESPColor, Callback = function(v) Config.ESPColor = v end })

Visuals:CreateSection("FOV")
uiRefs.FOVCircle = Visuals:CreateToggle({ Name = "FOV Circle", CurrentValue = Config.FOVCircle, Callback = function(v) Config.FOVCircle = v end })

PlayerTab:CreateSection("Movement")
uiRefs.WalkSpeed = PlayerTab:CreateSlider({ Name = "WalkSpeed", Range = { 16, 80 }, Increment = 1, CurrentValue = Config.WalkSpeed, Callback = function(v) Config.WalkSpeed = v end })
uiRefs.JumpPower = PlayerTab:CreateSlider({ Name = "JumpPower", Range = { 50, 120 }, Increment = 1, CurrentValue = Config.JumpPower, Callback = function(v) Config.JumpPower = v end })
uiRefs.InfiniteJump = PlayerTab:CreateToggle({ Name = "Infinite Jump", CurrentValue = Config.InfiniteJump, Callback = function(v) Config.InfiniteJump = v end })
uiRefs.Noclip = PlayerTab:CreateToggle({ Name = "Noclip", CurrentValue = Config.Noclip, Callback = function(v) Config.Noclip = v end })

Misc:CreateSection("Session")
uiRefs.AntiKick = Misc:CreateToggle({ Name = "Anti-Kick", CurrentValue = Config.AntiKick, Callback = function(v) Config.AntiKick = v end })
uiRefs.AntiAFK = Misc:CreateToggle({ Name = "Anti-AFK", CurrentValue = Config.AntiAFK, Callback = function(v) Config.AntiAFK = v end })

ConfigTab:CreateSection("Named Configs")
local configName = "default"
ConfigTab:CreateInput({
    Name = "Config Name",
    PlaceholderText = "Type a config name...",
    CurrentValue = configName,
    RemoveTextAfterFocusLost = false,
    Callback = function(text)
        configName = (text ~= "" and text) or "default"
    end,
})
ConfigTab:CreateButton({ Name = "Save Config", Callback = function() saveNamedConfig(configName) end })
ConfigTab:CreateButton({ Name = "Load Config", Callback = function() loadNamedConfig(configName) end })
ConfigTab:CreateButton({ Name = "Delete Config", Callback = function() deleteNamedConfig(configName) end })
ConfigTab:CreateButton({
    Name = "Reset Defaults (all OFF)",
    Callback = function()
        Config.SilentAim = false
        Config.SilentFOV = 45
        Config.SilentPart = "Head"
        Config.Prediction = 0.05
        Config.HitMin = 55
        Config.HitMax = 80
        Config.ESP = false
        Config.ESPBox = false
        Config.ESPHealth = false
        Config.ESPName = false
        Config.ESPDist = false
        Config.ESPRange = 250
        Config.ESPColor = Color3.fromRGB(0, 255, 120)
        Config.FOVCircle = false
        Config.WalkSpeed = 16
        Config.JumpPower = 50
        Config.InfiniteJump = false
        Config.Noclip = false
        Config.AntiKick = false
        Config.AntiAFK = false
        applyToUI()
    end,
})

-- ============================================================
-- MAIN LOOP
-- ============================================================
Camera = Workspace.CurrentCamera
Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
    if Workspace.CurrentCamera then Camera = Workspace.CurrentCamera end
end)

RunService.RenderStepped:Connect(function()
    refreshCandidates()
    updateTarget()
    if hasDrawing then
        updateESP()
        updateFOV()
    end
end)

LocalPlayer.OnTeleport:Connect(function()
    for _, set in pairs(espCache) do destroySet(set) end
    espCache = {}
end)

if not hasDrawing then
    warn("Happy Time: executor has no Drawing API — ESP and FOV circle disabled.")
end

print("Happy Time loaded — fixed build 3. All features OFF.")
