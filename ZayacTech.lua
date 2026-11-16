local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local player = Players.LocalPlayer

assert(player, "ZayacTech reconstruction must run as a client LocalScript")

local SETTINGS = {
    AnimationIds = {"10503381238", "13379003796"},
    AnimationDelay = 0.4,
    MinimumActivationGap = 0.3,
    CooldownSeconds = 4,
    TargetRange = 20,
    TrackDuration = 0.5,
    OffsetBehindTarget = 0.3,
    PitchDegrees = 60,
    SendDashEvent = true,
    MoveCharacter = true,
    Debug = true,
}

local enabled = true
local busy = false
local pending = false
local lastActivation = -math.huge
local version = 0
local cooldownVersion = 0

local activeCharacter = nil
local animationConnection = nil
local deathConnection = nil
local moveConnection = nil
local movementSnapshot = nil
local characterAddedConnection = nil
local shuttingDown = false

local function log(message)
    if SETTINGS.Debug then
        print("[Zayac diagnostics] " .. message)
    end
end

local playerGui = player:WaitForChild("PlayerGui")

for _, gui in ipairs(playerGui:GetChildren()) do
    if gui:IsA("ScreenGui") then
        local controls = gui:FindFirstChild("CompactControls")
        local stopEvent = gui:FindFirstChild("ShutdownSignal")
        if controls and controls:FindFirstChild("Toggle")
            and stopEvent and stopEvent:IsA("BindableEvent") then
            stopEvent:Fire()
            gui:Destroy()
        end
    end
end

local screen = Instance.new("ScreenGui")
screen.Name = "ZayacTechReadable"
screen.ResetOnSpawn = false
screen.IgnoreGuiInset = true
screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screen.Parent = playerGui

local shutdownSignal = Instance.new("BindableEvent")
shutdownSignal.Name = "ShutdownSignal"
shutdownSignal.Parent = screen

local frame = Instance.new("Frame")
frame.Name = "CompactControls"
frame.AnchorPoint = Vector2.new(0, 1)
frame.Position = UDim2.new(0, 134, 1, -90)
frame.Size = UDim2.fromOffset(132, 26)
frame.BackgroundTransparency = 1
frame.Parent = screen

local function makePill(name, text, x, width)
    local button = Instance.new("TextButton")
    button.Name = name
    button.Position = UDim2.fromOffset(x, 0)
    button.Size = UDim2.fromOffset(width, 25)
    button.BackgroundColor3 = Color3.fromRGB(237, 237, 237)
    button.BackgroundTransparency = 0.1
    button.BorderSizePixel = 0
    button.Font = Enum.Font.ArialBold
    button.TextSize = 14
    button.TextColor3 = Color3.fromRGB(18, 18, 18)
    button.Text = text
    button.AutoButtonColor = true
    button.Parent = frame
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 6)
    corner.Parent = button
    return button
end

local toggle = makePill("Toggle", "Zayac Tech : On", 0, 132)

local cooldownLabel = Instance.new("TextLabel")
cooldownLabel.Name = "CooldownLabel"
cooldownLabel.Position = UDim2.fromOffset(0, -26)
cooldownLabel.Size = UDim2.fromOffset(132, 22)
cooldownLabel.BackgroundColor3 = Color3.fromRGB(237, 237, 237)
cooldownLabel.BackgroundTransparency = 0.14
cooldownLabel.BorderSizePixel = 0
cooldownLabel.Font = Enum.Font.ArialBold
cooldownLabel.TextSize = 13
cooldownLabel.TextColor3 = Color3.fromRGB(18, 18, 18)
cooldownLabel.Text = "Cooldown: 4"
cooldownLabel.Visible = false
cooldownLabel.Parent = frame
local cooldownCorner = Instance.new("UICorner")
cooldownCorner.CornerRadius = UDim.new(0, 6)
cooldownCorner.Parent = cooldownLabel

local function updateToggle()
    toggle.Text = enabled and "Zayac Tech : On" or "Zayac Tech : Off"
    toggle.BackgroundColor3 = enabled
        and Color3.fromRGB(237, 237, 237)
        or Color3.fromRGB(193, 193, 193)
end

local function characterParts(character)
    if not character or not character.Parent then
        return nil, nil
    end
    return character:FindFirstChildOfClass("Humanoid"),
        character:FindFirstChild("HumanoidRootPart")
end

local function restoreMovement()
    if moveConnection then
        moveConnection:Disconnect()
        moveConnection = nil
    end

    local snapshot = movementSnapshot
    movementSnapshot = nil
    if not snapshot then
        return
    end

    local hum = snapshot.Humanoid
    if hum and hum.Parent then
        pcall(function()
            hum.WalkSpeed = snapshot.WalkSpeed
            hum.JumpPower = snapshot.JumpPower
            hum.PlatformStand = snapshot.PlatformStand
            hum.AutoRotate = snapshot.AutoRotate
        end)
    end
end

local function rememberAndFreeze(humanoid)
    restoreMovement()
    movementSnapshot = {
        Humanoid = humanoid,
        WalkSpeed = humanoid.WalkSpeed,
        JumpPower = humanoid.JumpPower,
        PlatformStand = humanoid.PlatformStand,
        AutoRotate = humanoid.AutoRotate,
    }

    humanoid.WalkSpeed = 0
    humanoid.JumpPower = 0
    humanoid.PlatformStand = true
    humanoid.AutoRotate = false
end

local function nearestTargetRoot(origin, ownCharacter)
    local nearestRoot = nil
    local nearestDistance = SETTINGS.TargetRange

    for _, descendant in ipairs(workspace:GetDescendants()) do
        if descendant:IsA("Model")
            and descendant ~= ownCharacter
            and not descendant:IsDescendantOf(ownCharacter) then

            local candidate = descendant:FindFirstChild("HumanoidRootPart")
            if candidate and candidate:IsA("BasePart") then
                local distance = (origin.Position - candidate.Position).Magnitude
                if distance < nearestDistance then
                    nearestDistance = distance
                    nearestRoot = candidate
                end
            end
        end
    end

    return nearestRoot
end

local function sendDash(character)
    if not SETTINGS.SendDashEvent then
        return false
    end

    local communicate = character:FindFirstChild("Communicate")
        or (character:FindFirstChild("HumanoidRootPart")
            and character.HumanoidRootPart:FindFirstChild("Communicate"))

    if not communicate or not communicate:IsA("RemoteEvent") then
        warn("[Zayac diagnostics] Communicate RemoteEvent not found in character/root")
        return false
    end

    local ok, err = pcall(function()
        communicate:FireServer({
            Dash = Enum.KeyCode.W,
            Key = Enum.KeyCode.Q,
            Goal = "KeyPress",
        })
    end)
    if not ok then
        warn("[Zayac diagnostics] FireServer error: " .. tostring(err))
    end
    return ok
end

local function trackTarget(character, humanoid, root, targetRoot)
    if not SETTINGS.MoveCharacter then
        return
    end

    local pitch = CFrame.Angles(math.rad(SETTINGS.PitchDegrees), 0, 0)
    local duration = SETTINGS.TrackDuration
    local function targetCFrame()
        local targetFrame = targetRoot.CFrame
        return CFrame.new(
            targetRoot.Position - targetFrame.LookVector * SETTINGS.OffsetBehindTarget
        ) * pitch
    end

    restoreMovement()
    root.CFrame = targetCFrame()
    local remoteOk = sendDash(character)
    rememberAndFreeze(humanoid)
    local startTime = time()
    local frameCount = 0
    log(string.format("dash=%s, track=%.1f s, target=%s", tostring(remoteOk), duration, targetRoot.Parent and targetRoot.Parent.Name or "unknown"))

    moveConnection = RunService.Heartbeat:Connect(function()
        if time() - startTime >= duration
            or activeCharacter ~= character
            or not root.Parent
            or not targetRoot.Parent then
            log(string.format("tracking ended after %.3f s / %d frames", time() - startTime, frameCount))
            restoreMovement()
            return
        end

        frameCount += 1
        root.CFrame = targetCFrame()
    end)
end

local function beginCooldown()
    busy = true
    cooldownVersion += 1
    local myCooldown = cooldownVersion

    task.spawn(function()
        for seconds = SETTINGS.CooldownSeconds, 1, -1 do
            if myCooldown ~= cooldownVersion then
                return
            end
            cooldownLabel.Text = "Cooldown: " .. tostring(seconds)
            cooldownLabel.Visible = enabled
            task.wait(1)
        end

        if myCooldown ~= cooldownVersion then
            return
        end
        busy = false
        cooldownLabel.Visible = false
    end)
end

local function activate(character)
    if not enabled or busy or activeCharacter ~= character then
        return
    end
    if time() - lastActivation < SETTINGS.MinimumActivationGap then
        return
    end

    local humanoid, root = characterParts(character)
    if not humanoid or not root or humanoid.Health <= 0 then
        return
    end

    local targetRoot = nearestTargetRoot(root, character)
    if not targetRoot then
        log("no target within 20 studs at activation; cancelling")
        return
    end

    lastActivation = time()
    beginCooldown()

    log(string.format("animation trigger delay %.1f s, target distance %.2f studs", SETTINGS.AnimationDelay, (root.Position - targetRoot.Position).Magnitude))
    local ok, err = pcall(trackTarget, character, humanoid, root, targetRoot)
    if not ok then
        restoreMovement()
        warn("ZayacTech reconstruction: movement failed: " .. tostring(err))
    end
end

local function matchesAnimation(track)
    local animationId = ""
    local ok, result = pcall(function()
        local animation = track.Animation
        return animation and animation.AnimationId or ""
    end)
    if ok then
        animationId = tostring(result)
    end

    for _, id in ipairs(SETTINGS.AnimationIds) do
        if string.find(animationId, id, 1, true) then
            return true
        end
    end
    return false
end

local function onAnimationPlayed(track)
    if not enabled or busy or pending then
        return
    end
    if not matchesAnimation(track) then
        return
    end

    pending = true
    local requestVersion = version
    local requestCharacter = activeCharacter

    local delayForThisActivation = SETTINGS.AnimationDelay
    log(string.format("recognized animation; scheduling in %.1f s", delayForThisActivation))
    task.delay(delayForThisActivation, function()
        if requestVersion ~= version then
            return
        end
        pending = false
        activate(requestCharacter)
    end)
end

local function connectCharacter(character)
    if shuttingDown then return end
    version += 1
    cooldownVersion += 1

    if animationConnection then
        animationConnection:Disconnect()
        animationConnection = nil
    end
    if deathConnection then
        deathConnection:Disconnect()
        deathConnection = nil
    end

    restoreMovement()
    activeCharacter = character
    pending = false
    busy = false
    cooldownLabel.Visible = false

    local humanoid = character:WaitForChild("Humanoid", 10)
    if not humanoid or activeCharacter ~= character or shuttingDown then
        return
    end

    local animator = humanoid:FindFirstChildOfClass("Animator")
        or humanoid:WaitForChild("Animator", 5)
    local animationSource = animator or humanoid

    animationConnection = animationSource.AnimationPlayed:Connect(onAnimationPlayed)
    deathConnection = humanoid.Died:Connect(function()
        version += 1
        cooldownVersion += 1
        pending = false
        busy = false
        cooldownLabel.Visible = false
        restoreMovement()
    end)
end

toggle.MouseButton1Click:Connect(function()
    enabled = not enabled
    version += 1
    pending = false
    if not enabled then
        cooldownLabel.Visible = false
        restoreMovement()
    end
    updateToggle()
end)

local function cleanup()
    if shuttingDown then return end
    shuttingDown = true
    enabled = false
    version += 1
    cooldownVersion += 1
    pending = false
    busy = false
    if animationConnection then
        animationConnection:Disconnect()
        animationConnection = nil
    end
    if deathConnection then
        deathConnection:Disconnect()
        deathConnection = nil
    end
    if characterAddedConnection then
        characterAddedConnection:Disconnect()
        characterAddedConnection = nil
    end
    restoreMovement()
end

shutdownSignal.Event:Connect(cleanup)
screen.Destroying:Connect(cleanup)
characterAddedConnection = player.CharacterAdded:Connect(connectCharacter)
if player.Character then
    task.spawn(connectCharacter, player.Character)
end

updateToggle()
