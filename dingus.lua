--[[
  dingus  -  merged build

  one script, one window, two panes:
    left  : ESP, hunter aimbot, speed, noclip
    right : torture devices, victim pinning, emote

  keys:   RightShift  hide / show the window
          Delete      unload everything

  Structure of this game:
    Character
      Model "Rig"                 Head, Torso, HumanoidRootPart, Humanoid
                                  (hunters also carry MeshPart "Revolver")
      MeshPart "ControllerRootPart"   <- the part that actually moves
    Role = Character attribute "HighlightTag": Hunter / Hider / Spectator

  Notes:
    * speed uses a LinearVelocity because the game ignores Humanoid.WalkSpeed
    * aimbot turns the real camera + sends a real click, then checks health
    * the torment rig and the "pin" are local to your screen. your emote is not.
]]--

--[[
  dingus v3

  RightShift = show/hide panel.  Delete = unload.

  Real structure of this game:
    Character
      Model "Rig"            -> Head, Torso, HumanoidRootPart, Humanoid
                                  (hunters also have MeshPart "Revolver")
      MeshPart "ControllerRootPart"  <- the part that actually moves
      BillboardGui "NameDisplay"

  Role lives on Character attribute "HighlightTag": Hunter / Hider / Spectator.

  Movement: this game ignores Humanoid.WalkSpeed - the rig is pushed by a
  VectorForce on ControllerRootPart. So the speed slider drives a
  LinearVelocity on that same part instead. 0 = stock speed.

  The aimbot does not touch remotes. It turns the real camera, then sends a
  real mouse click, so the server handles it exactly like a human shot.
  It then watches the target's health to tell you whether the shot landed.
]]--

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")

local LP = Players.LocalPlayer
local CAM = workspace.CurrentCamera

local VIM
pcall(function() VIM = game:GetService("VirtualInputManager") end)

-- ================= helpers =================
local function rigOf(c) return c and c:FindFirstChild("Rig") end
local function humOf(c)
	local r = rigOf(c)
	return r and r:FindFirstChildOfClass("Humanoid")
end
local function partOf(c)
	if not c then return nil end
	return c:FindFirstChild("ControllerRootPart") or (rigOf(c) and rigOf(c):FindFirstChild("HumanoidRootPart"))
end
local function headOf(c)
	local r = rigOf(c)
	return r and r:FindFirstChild("Head")
end

-- "HunterSpectator" style transitional values happen, so match loosely
local function normRole(char)
	if not char then return "None" end
	local raw = char:GetAttribute("HighlightTag")
	local s = tostring(raw or "?")
	if s:find("Hunter") then return "Hunter" end
	if s:find("Hider") then return "Hider" end
	if s:find("Spectator") then return "Spectator" end
	return s
end

-- the game briefly reports "?" while a character loads, so remember the last real role
local cachedRole = "?"
local function myRole()
	local r = normRole(LP.Character)
	if r ~= "?" and r ~= "None" then cachedRole = r end
	if r == "?" or r == "None" then return cachedRole end
	return r
end

local function hasRevolver(char)
	local r = rigOf(char)
	return r ~= nil and r:FindFirstChild("Revolver") ~= nil
end

local function isTarget(p)
	if p == LP then return nil end
	local c = p.Character
	if not c or not c.Parent then return nil end
	local hum = humOf(c)
	local part = partOf(c)
	if not hum or not part then return nil end
	if hum.Health <= 0 then return nil end
	local role = normRole(c)
	if role == "Spectator" or role == "None" then return nil end
	return { player = p, char = c, part = part, hum = hum, role = role }
end

local function targets()
	local out = {}
	for _, p in ipairs(Players:GetPlayers()) do
		local t = isTarget(p)
		if t then table.insert(out, t) end
	end
	return out
end

local S = {
	esp = true,
	autokill = true,
	noclip = false,
	boost = 0,
	range = 500,
	visible = true,
	onlyHunters = false,
	focus = nil,
	killAllUntil = 0,
	pick = nil,
}

-- exposed so tweaks survive: getgenv().DingusS.boost = 40
pcall(function() getgenv().DingusS = S end)

-- ================= movement =================
-- this game does NOT use Humanoid.WalkSpeed. the rig is pushed around by a
-- VectorForce on ControllerRootPart, so WalkSpeed stays 16 no matter what you
-- write. instead we bolt a LinearVelocity onto the same part: it enforces a
-- target velocity and out-muscles the game's force, so speed actually changes.
local lv, lvAttach

local function ensureLV(c)
	local crp = c and c:FindFirstChild("ControllerRootPart")
	if not crp then return nil end
	if lv and lv.Parent == crp then return lv end
	if lv then lv:Destroy() end
	if lvAttach then lvAttach:Destroy() end
	lvAttach = Instance.new("Attachment")
	lvAttach.Name = "DV3_Attach"
	lvAttach.Parent = crp
	lv = Instance.new("LinearVelocity")
	lv.Name = "DV3_Speed"
	lv.Attachment0 = lvAttach
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	pcall(function() lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector end)
	pcall(function()
		lv.ForceLimitMode = Enum.ForceLimitMode.PerAxis
		lv.MaxAxesForce = Vector3.new(1e5, 1e5, 1e5)
	end)
	pcall(function() lv.MaxForce = 1e6 end)
	lv.Enabled = false
	lv.Parent = crp
	return lv
end

-- keyboard first (pc), then the humanoid's move vector (mobile thumbstick)
local function wantDir()
	local f, r = 0, 0
	if UIS:IsKeyDown(Enum.KeyCode.W) then f = f + 1 end
	if UIS:IsKeyDown(Enum.KeyCode.S) then f = f - 1 end
	if UIS:IsKeyDown(Enum.KeyCode.D) then r = r + 1 end
	if UIS:IsKeyDown(Enum.KeyCode.A) then r = r - 1 end
	if f == 0 and r == 0 then
		local hum = humOf(LP.Character)
		local md = hum and hum.MoveDirection or Vector3.zero
		if md.Magnitude > 0.05 then return Vector3.new(md.X, 0, md.Z).Unit end
		return nil
	end
	local look = CAM.CFrame.LookVector
	local fwd = Vector3.new(look.X, 0, look.Z)
	if fwd.Magnitude < 0.01 then fwd = Vector3.new(0, 0, -1) end
	fwd = fwd.Unit
	local right = Vector3.new(-fwd.Z, 0, fwd.X)
	return (fwd * f + right * r).Unit
end

RunService.Heartbeat:Connect(function()
	local c = LP.Character
	if not c or not c.Parent then return end
	local v = ensureLV(c)
	if not v then return end
	if S.boost <= 0 then
		v.Enabled = false
		return
	end
	local dir = wantDir()
	local crp = c:FindFirstChild("ControllerRootPart")
	if not dir or not crp then
		v.Enabled = false
		return
	end
	local speed = 16 + S.boost
	local cur = crp.AssemblyLinearVelocity
	-- keep the vertical component so gravity and falls still work
	local target = Vector3.new(dir.X * speed, cur.Y, dir.Z * speed)
	local okv = pcall(function() v.VectorVelocity = target end)
	if not okv then pcall(function() v.Velocity = target end) end
	local mass = crp.AssemblyMass or 5
	local force = math.clamp(mass * 3000, 3000, 120000)
	local okf = pcall(function() v.MaxAxesForce = Vector3.new(1, 1, 1) * force end)
	if not okf then pcall(function() v.MaxForce = force end) end
	v.Enabled = true
end)

-- ================= GUI parent =================
local function pickParent()
	if gethui then
		local ok, h = pcall(gethui)
		if ok and h then return h end
	end
	local ok, cg = pcall(function() return game:GetService("CoreGui") end)
	if ok and cg then return cg end
	return LP:WaitForChild("PlayerGui")
end

local PARENT = pickParent()

local _tormentUnload, _tormentGui
for _, old in ipairs(PARENT:GetChildren()) do
	if old.Name == "DingusAll" or old.Name == "DingusV3" or old.Name == "DV_Window" then
		old:Destroy()
	end
end
-- kill leftovers from older builds so they don't stack
for _, old in ipairs(PARENT:GetChildren()) do
	if old.Name == "DingusV2" or old.Name == "DingusKill" or old.Name == "DingusTorment" then
		old:Destroy()
	end
end

-- ================= ESP =================
local COLORS = {
	Hunter = Color3.fromRGB(255, 60, 60),
	Hider = Color3.fromRGB(70, 200, 255),
	Default = Color3.fromRGB(140, 220, 255),
}
local hl, tag = {}, {}

local function clearESP()
	for c, h in pairs(hl) do if h and h.Parent then h:Destroy() end hl[c] = nil end
	for c, t in pairs(tag) do if t and t.Parent then t:Destroy() end tag[c] = nil end
end

local function addESP(t)
	local c = t.char
	local color = COLORS[t.role] or Color3.fromRGB(255, 255, 255)

	if not hl[c] or not hl[c].Parent then
		local h = Instance.new("Highlight")
		h.Name = "DV3_HL"
		h.FillColor = color
		h.OutlineColor = Color3.fromRGB(255, 255, 255)
		h.FillTransparency = 0.42
		h.OutlineTransparency = 0
		h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		h.Adornee = c
		h.Parent = c
		hl[c] = h
	else
		hl[c].FillColor = color
	end

	if not tag[c] or not tag[c].Parent then
		local head = headOf(c)
		if head then
			local bb = Instance.new("BillboardGui")
			bb.Name = "DV3_TAG"
			bb.Size = UDim2.fromOffset(200, 34)
			bb.AlwaysOnTop = true
			bb.StudsOffset = Vector3.new(0, 1.2, 0)
			bb.Adornee = head
			bb.Parent = head
			local l = Instance.new("TextLabel")
			l.Size = UDim2.fromScale(1, 1)
			l.BackgroundTransparency = 1
			l.Font = Enum.Font.GothamBold
			l.TextSize = 13
			l.TextColor3 = color
			l.TextStrokeTransparency = 0
			l.Text = t.player.Name
			l.Parent = bb
			tag[c] = bb
		end
	end
end

-- ================= aim =================
-- three independent ways to fire, because different executor builds land
-- differently. first one that the game reacts to wins.
local function clickVIM(x, y)
	if not VIM then return false end
	return pcall(function()
		VIM:SendMouseMoveEvent(x, y, game)
		VIM:SendMouseButtonEvent(x, y, 0, true, game, 1)
		task.wait(0.02)
		VIM:SendMouseButtonEvent(x, y, 0, false, game, 1)
	end)
end

local function clickExec(x, y)
	if not (mousemoveabs and mouse1press) then return false end
	return pcall(function()
		mousemoveabs(x, y)
		mouse1press()
		task.wait(0.02)
		mouse1release()
	end)
end

local function click(x, y)
	if clickVIM(x, y) then return true end
	return clickExec(x, y)
end

local function visible(t)
	local from = CAM.CFrame.Position
	local to = t.part.Position + Vector3.new(0, 0.8, 0)
	local d = to - from
	local dist = d.Magnitude
	if dist > S.range then return false, dist end
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { LP.Character }
	rp.IgnoreWater = true
	local hit = workspace:Raycast(from, d, rp)
	if not hit then return false, dist end
	if not hit.Instance:IsDescendantOf(t.char) then return false, dist end
	return true, dist
end

-- some builds expose the gun as a real Tool even when it looks like a mesh in
-- the rig; Activate() is a genuine shot, not a fake animation
local function activateTool()
	local c = LP.Character
	if not c then return false end
	local tool = c:FindFirstChildOfClass("Tool")
		or (rigOf(c) and rigOf(c):FindFirstChildOfClass("Tool"))
	if not tool then return false end
	return pcall(function() tool:Activate() end)
end

-- returns fired, distance, note
local function shoot(t)
	local ok, dist = visible(t)
	if not ok then return false, dist, "no line of sight" end
	if not t.hum or t.hum.Health <= 0 then return false, dist, "already dead" end

	local aimAt = t.part.Position + Vector3.new(0, 0.8, 0)
	local hpBefore = t.hum.Health

	local sp, onScreen = CAM:WorldToViewportPoint(aimAt)
	if onScreen then
		click(sp.X, sp.Y)
	else
		CAM.CFrame = CFrame.lookAt(CAM.CFrame.Position, aimAt)
		task.wait(0.04)
		click(CAM.ViewportSize.X / 2, CAM.ViewportSize.Y / 2)
	end

	task.wait(0.07)
	if t.hum.Health < hpBefore then return true, dist, "hit" end

	-- attempt 2: the gun as a Tool
	if activateTool() then
		task.wait(0.1)
		if t.hum.Health < hpBefore then return true, dist, "hit (tool)" end
	end

	-- attempt 3: face them dead centre and fire again
	CAM.CFrame = CFrame.lookAt(CAM.CFrame.Position, aimAt)
	task.wait(0.03)
	local sp2, on2 = CAM:WorldToViewportPoint(aimAt)
	if sp2 and on2 then
		click(sp2.X, sp2.Y)
		task.wait(0.12)
		if t.hum.Health < hpBefore then return true, dist, "hit (retry)" end
	end
	return true, dist, "clicked, no damage"
end

-- ================= UI =================
local gui = Instance.new("ScreenGui")
gui.Name = "DingusAll"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 999
gui.Parent = PARENT

-- ================= shared window =================
-- one window, two panes: dingus on the left, torment on the right.
-- RightShift hides the whole window, Delete unloads everything.
local BOX = Instance.new("Frame")
BOX.Name = "DV_Window"
BOX.Size = UDim2.fromOffset(600, 568)
BOX.Position = UDim2.new(0, 20, 0, 60)
BOX.BackgroundTransparency = 1
BOX.Active = true
BOX.Draggable = true
BOX.Parent = gui

local main = Instance.new("Frame")
main.Size = UDim2.fromOffset(272, 560)
main.Position = UDim2.new(0, 0, 0, 0)
main.BackgroundColor3 = Color3.fromRGB(15, 16, 20)
main.BorderSizePixel = 0
main.Active = true
main.Draggable = true
main.Parent = BOX
local mc = Instance.new("UICorner")
mc.CornerRadius = UDim.new(0, 10)
mc.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -20, 0, 28)
title.Position = UDim2.new(0, 14, 0, 6)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBold
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = Color3.fromRGB(242, 242, 248)
title.Text = "dingus"
title.Parent = main

local roleLbl = Instance.new("TextLabel")
roleLbl.Size = UDim2.new(1, -20, 0, 16)
roleLbl.Position = UDim2.new(0, 14, 0, 34)
roleLbl.BackgroundTransparency = 1
roleLbl.Font = Enum.Font.Gotham
roleLbl.TextSize = 11
roleLbl.TextXAlignment = Enum.TextXAlignment.Left
roleLbl.TextColor3 = Color3.fromRGB(152, 152, 164)
roleLbl.Text = "role: ?"
roleLbl.Parent = main

local list = Instance.new("Frame")
list.Size = UDim2.new(1, -28, 0, 244)
list.Position = UDim2.new(0, 14, 0, 54)
list.BackgroundTransparency = 1
list.Parent = main
local lay = Instance.new("UIListLayout")
lay.Padding = UDim.new(0, 6)
lay.Parent = list

local status = Instance.new("TextLabel")
status.Size = UDim2.new(1, -20, 0, 34)
status.Position = UDim2.new(0, 14, 0, 524)
status.BackgroundTransparency = 1
status.Font = Enum.Font.Gotham
status.TextSize = 10
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Top
status.TextWrapped = true
status.TextColor3 = Color3.fromRGB(140, 140, 152)
status.Text = "starting..."
status.Parent = main

local function toggle(text, key, hot)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1, 0, 0, 30)
	b.BackgroundColor3 = Color3.fromRGB(27, 28, 34)
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.Font = Enum.Font.Gotham
	b.TextSize = 12
	b.TextXAlignment = Enum.TextXAlignment.Left
	b.Text = "  " .. text .. ": " .. (S[key] and "ON" or "OFF")
	b.TextColor3 = S[key] and (hot or Color3.fromRGB(120, 220, 150)) or Color3.fromRGB(200, 200, 210)
	b.Parent = list
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = b
	b.MouseButton1Click:Connect(function()
		S[key] = not S[key]
		b.Text = "  " .. text .. ": " .. (S[key] and "ON" or "OFF")
		b.TextColor3 = S[key] and (hot or Color3.fromRGB(120, 220, 150)) or Color3.fromRGB(200, 200, 210)
		if key == "esp" and not S.esp then clearESP() end
	end)
	return b
end

local function slider(label, key, min, max, step)
	local holder = Instance.new("Frame")
	holder.Size = UDim2.new(1, 0, 0, 44)
	holder.BackgroundColor3 = Color3.fromRGB(27, 28, 34)
	holder.BorderSizePixel = 0
	holder.Parent = list
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = holder

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -70, 0, 18)
	lbl.Position = UDim2.new(0, 8, 0, 3)
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.TextColor3 = Color3.fromRGB(188, 188, 198)
	lbl.Text = label .. ": " .. tostring(S[key])
	lbl.Parent = holder

	local function mkBtn(txt, xoff)
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(24, 18)
		b.Position = UDim2.new(1, xoff, 0, 3)
		b.BackgroundColor3 = Color3.fromRGB(42, 43, 52)
		b.BorderSizePixel = 0
		b.Text = txt
		b.Font = Enum.Font.GothamBold
		b.TextSize = 12
		b.TextColor3 = Color3.fromRGB(232, 232, 238)
		b.Parent = holder
		return b
	end
	local minus, plus = mkBtn("-", -58), mkBtn("+", -30)

	local bar = Instance.new("Frame")
	bar.Size = UDim2.new(1, -16, 0, 5)
	bar.Position = UDim2.new(0, 8, 1, -11)
	bar.BackgroundColor3 = Color3.fromRGB(42, 43, 52)
	bar.BorderSizePixel = 0
	bar.Parent = holder
	local bc = Instance.new("UICorner")
	bc.CornerRadius = UDim.new(1, 0)
	bc.Parent = bar
	local fill = Instance.new("Frame")
	fill.Size = UDim2.new(0, 0, 1, 0)
	fill.BackgroundColor3 = Color3.fromRGB(90, 170, 255)
	fill.BorderSizePixel = 0
	fill.Parent = bar
	local fc = Instance.new("UICorner")
	fc.CornerRadius = UDim.new(1, 0)
	fc.Parent = fill

	local function refresh()
		lbl.Text = label .. ": " .. tostring(S[key])
		fill.Size = UDim2.new(math.clamp((S[key] - min) / (max - min), 0, 1), 0, 1, 0)
	end
	minus.MouseButton1Click:Connect(function() S[key] = math.clamp(S[key] - step, min, max) refresh() end)
	plus.MouseButton1Click:Connect(function() S[key] = math.clamp(S[key] + step, min, max) refresh() end)
	refresh()
end

toggle("Player ESP", "esp")
toggle("Only hunters", "onlyHunters")
toggle("Auto kill (hunter only)", "autokill", Color3.fromRGB(255, 130, 130))
toggle("Noclip", "noclip")
slider("Range", "range", 50, 1500, 50)
slider("Speed  (+studs/s)", "boost", 0, 150, 5)

-- ================= players =================
-- click a name, then act on that one person
local pick = nil
local rowButtons = {}

local tgtHead = Instance.new("TextLabel")
tgtHead.Size = UDim2.new(1, -20, 0, 14)
tgtHead.Position = UDim2.new(0, 14, 0, 306)
tgtHead.BackgroundTransparency = 1
tgtHead.Font = Enum.Font.GothamBold
tgtHead.TextSize = 10
tgtHead.TextXAlignment = Enum.TextXAlignment.Left
tgtHead.TextColor3 = Color3.fromRGB(150, 150, 162)
tgtHead.Text = "PLAYERS  -  click a name, then act on him"
tgtHead.Parent = main

local tscroll = Instance.new("ScrollingFrame")
tscroll.Size = UDim2.new(1, -28, 0, 74)
tscroll.Position = UDim2.new(0, 14, 0, 322)
tscroll.BackgroundColor3 = Color3.fromRGB(20, 21, 26)
tscroll.BorderSizePixel = 0
tscroll.ScrollBarThickness = 3
tscroll.CanvasSize = UDim2.new(0, 0, 0, 0)
tscroll.Parent = main
local tsc = Instance.new("UICorner")
tsc.CornerRadius = UDim.new(0, 6)
tsc.Parent = tscroll
local tsl = Instance.new("UIListLayout")
tsl.Padding = UDim.new(0, 3)
tsl.Parent = tscroll
local tsp = Instance.new("UIPadding")
tsp.PaddingTop = UDim.new(0, 3)
tsp.PaddingLeft = UDim.new(0, 3)
tsp.PaddingRight = UDim.new(0, 3)
tsp.Parent = tscroll

local function repaintRows()
	for p, b in pairs(rowButtons) do
		if b and b.Parent then
			local role = p.Character and normRole(p.Character) or "?"
			b.Text = "  " .. p.Name .. "  [" .. role .. "]"
			if p == pick then
				b.BackgroundColor3 = Color3.fromRGB(58, 72, 108)
				b.TextColor3 = Color3.fromRGB(240, 244, 255)
			else
				b.BackgroundColor3 = Color3.fromRGB(29, 30, 37)
				b.TextColor3 = Color3.fromRGB(205, 205, 215)
			end
		end
	end
end

local function buildRows()
	for _, b in pairs(rowButtons) do
		if b and b.Parent then b:Destroy() end
	end
	rowButtons = {}
	local people = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LP then table.insert(people, p) end
	end
	table.sort(people, function(a, b) return a.Name:lower() < b.Name:lower() end)
	if pick and not pick.Parent then
		pick = nil
		S.pick = nil
	end
	for _, p in ipairs(people) do
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, -24, 0, 22)
		b.BackgroundColor3 = Color3.fromRGB(29, 30, 37)
		b.BorderSizePixel = 0
		b.AutoButtonColor = false
		b.Font = Enum.Font.Gotham
		b.TextSize = 11
		b.TextXAlignment = Enum.TextXAlignment.Left
		b.Text = "  " .. p.Name
		b.TextColor3 = Color3.fromRGB(205, 205, 215)
		b.Parent = tscroll
		local bc = Instance.new("UICorner")
		bc.CornerRadius = UDim.new(0, 4)
		bc.Parent = b
		rowButtons[p] = b
		b.MouseButton1Click:Connect(function()
			pick = p
			S.pick = p
			repaintRows()
			status.Text = "selected: " .. p.Name
			status.TextColor3 = Color3.fromRGB(150, 170, 220)
		end)
	end
	tscroll.CanvasSize = UDim2.new(0, 0, 0, #people * 25 + 6)
	repaintRows()
end

local function teleportTo(p)
	local c = p and p.Character
	local part = partOf(c)
	if not part then return false, "no character" end
	local me = LP.Character
	local crp = me and me:FindFirstChild("ControllerRootPart")
	if not crp then return false, "you have no character" end
	local back = part.CFrame.LookVector * -3
	local dest = part.Position + Vector3.new(back.X, 0, back.Z) + Vector3.new(0, 1.5, 0)
	crp.CFrame = CFrame.new(dest) * (crp.CFrame - crp.CFrame.Position)
	return true
end

local function hasGun()
	return myRole() == "Hunter" or hasRevolver(LP.Character)
end

local function mkAct(text, x, w, bg, size)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, w, 0, size or 30)
	b.Position = UDim2.new(0, x, 0, 404)
	b.BackgroundColor3 = bg
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.Font = Enum.Font.GothamBold
	b.TextSize = 11
	b.Text = text
	b.TextColor3 = Color3.fromRGB(240, 236, 240)
	b.Parent = main
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 6)
	c.Parent = b
	return b
end

local killBtn = mkAct("Kill", 14, 116, Color3.fromRGB(132, 38, 44))
local tpBtn = mkAct("Teleport", 142, 116, Color3.fromRGB(44, 70, 110))
local killAllBtn = mkAct("KILL EVERYONE", 14, 244, Color3.fromRGB(92, 26, 34), 32)
killAllBtn.Position = UDim2.new(0, 14, 0, 440)

killBtn.MouseButton1Click:Connect(function()
	if not pick then
		status.Text = "click a name first"
		status.TextColor3 = Color3.fromRGB(230, 180, 120)
		return
	end
	if not hasGun() then
		status.Text = "no gun - hiders cannot kill in this game"
		status.TextColor3 = Color3.fromRGB(230, 180, 120)
		return
	end
	S.focus = pick
	status.Text = "hunting " .. pick.Name
	status.TextColor3 = Color3.fromRGB(255, 130, 130)
end)

tpBtn.MouseButton1Click:Connect(function()
	if not pick then
		status.Text = "click a name first"
		status.TextColor3 = Color3.fromRGB(230, 180, 120)
		return
	end
	local okTp, why = teleportTo(pick)
	status.Text = okTp and ("teleported to " .. pick.Name) or ("cannot teleport: " .. tostring(why))
	status.TextColor3 = okTp and Color3.fromRGB(120, 220, 150) or Color3.fromRGB(230, 180, 120)
end)

killAllBtn.MouseButton1Click:Connect(function()
	if not hasGun() then
		status.Text = "no gun - hiders cannot kill in this game"
		status.TextColor3 = Color3.fromRGB(230, 180, 120)
		return
	end
	S.killAllUntil = os.clock() + 60
	status.Text = "kill everyone: started"
	status.TextColor3 = Color3.fromRGB(255, 120, 120)
end)

Players.PlayerAdded:Connect(function() task.defer(buildRows) end)
Players.PlayerRemoving:Connect(function() task.defer(buildRows) end)
buildRows()

-- ================= loop =================
local lastShot = 0
local lastRows = 0

task.spawn(function()
	while gui.Parent do
		task.wait(0.15)

		local role = myRole()
		local list_ = targets()
		local hunters, others = 0, 0
		for _, t in ipairs(list_) do
			if t.role == "Hunter" then hunters = hunters + 1 else others = others + 1 end
		end

		if S.esp then
			for _, t in ipairs(list_) do
				if not S.onlyHunters or t.role == "Hunter" then
					addESP(t)
					local bb = tag[t.char]
					if bb then
						local l = bb:FindFirstChildOfClass("TextLabel")
						if l then
							local d = (t.part.Position - CAM.CFrame.Position).Magnitude
							l.Text = string.format("%s %s  %dm", t.role, t.player.Name, math.floor(d))
						end
					end
				end
			end
			for c, h in pairs(hl) do
				if not c.Parent then
					if h and h.Parent then h:Destroy() end
					if tag[c] and tag[c].Parent then tag[c]:Destroy() end
					hl[c] = nil
					tag[c] = nil
				elseif S.onlyHunters and normRole(c) ~= "Hunter" then
					if h and h.Parent then h:Destroy() end
					if tag[c] and tag[c].Parent then tag[c]:Destroy() end
					hl[c] = nil
					tag[c] = nil
				end
			end
		end

		local c = LP.Character
		local hum = humOf(c)
		roleLbl.Text = string.format("you: %s  |  hunters: %d  |  hiders: %d", role, hunters, others)
		if c then
			if S.noclip then
				for _, d in ipairs(c:GetDescendants()) do
					if d:IsA("BasePart") and d.CanCollide then d.CanCollide = false end
				end
			end
			-- walk speed is handled by the LinearVelocity above, not the humanoid
		end

		if os.clock() - lastRows > 0.5 then
			lastRows = os.clock()
			pcall(repaintRows)
		end

		local canShoot = hasGun()
		local focus = S.focus
		if focus and (not focus.Parent or not focus.Character) then
			S.focus = nil
			focus = nil
		end
		local allMode = S.killAllUntil > 0 and os.clock() < S.killAllUntil
		if S.killAllUntil > 0 and not allMode then S.killAllUntil = 0 end

		if focus or allMode or S.autokill then
			if not canShoot then
				status.Text = string.format("armed - waiting for a gun (you are %s)", role)
				status.TextColor3 = Color3.fromRGB(140, 140, 152)
			elseif os.clock() - lastShot > (allMode and 0.12 or 0.25) then
				local best, bestD
				for _, t in ipairs(list_) do
					if not focus or t.player == focus then
						local okv, d = visible(t)
						if okv and (not bestD or d < bestD) then best, bestD = t, d end
					end
				end
				if best then
					local fired, d, note = shoot(best)
					lastShot = os.clock()
					if fired then
						status.Text = string.format("%s: %s (%s) %dm", note, best.player.Name, best.role, math.floor(d or 0))
						if note:find("hit") then
							status.TextColor3 = Color3.fromRGB(120, 220, 150)
							if focus and best.player == focus and best.hum and best.hum.Health <= 0 then
								S.focus = nil
							end
						else
							status.TextColor3 = Color3.fromRGB(230, 180, 120)
						end
					end
				else
					if focus then
						status.Text = "hunting " .. focus.Name .. ": no clear shot yet"
					else
						status.Text = "no target with clear line of sight"
					end
					status.TextColor3 = Color3.fromRGB(160, 160, 172)
				end

				if allMode then
					local alive = 0
					for _, t in ipairs(list_) do
						if t.hum and t.hum.Health > 0 then alive = alive + 1 end
					end
					if alive == 0 then
						S.killAllUntil = 0
						status.Text = "kill everyone: nobody left alive"
						status.TextColor3 = Color3.fromRGB(120, 220, 150)
					end
				end
			end
		else
			local near, nearD
			for _, t in ipairs(list_) do
				if t.role == "Hunter" then
					local d = (t.part.Position - CAM.CFrame.Position).Magnitude
					if not nearD or d < nearD then near, nearD = t, d end
				end
			end
			if nearD and nearD < 80 then
				status.Text = string.format("HUNTER %s is %dm away", near.player.Name, math.floor(nearD))
				status.TextColor3 = Color3.fromRGB(255, 110, 110)
			elseif nearD then
				status.Text = string.format("nearest hunter: %s %dm", near.player.Name, math.floor(nearD))
				status.TextColor3 = Color3.fromRGB(140, 140, 152)
			else
				status.Text = "no hunters alive"
				status.TextColor3 = Color3.fromRGB(120, 220, 150)
			end
		end
	end
end)

UIS.InputBegan:Connect(function(i, gp)
	if gp then return end
	if i.KeyCode == Enum.KeyCode.RightShift then
		S.visible = not S.visible
		BOX.Visible = S.visible
	elseif i.KeyCode == Enum.KeyCode.Delete then
		clearESP()
		if _tormentUnload then pcall(_tormentUnload, "unloaded") end
		if _tormentGui then pcall(function() _tormentGui:Destroy() end) end
		if lv then pcall(function() lv:Destroy() end) lv = nil end
		if lvAttach then pcall(function() lvAttach:Destroy() end) lvAttach = nil end
		gui:Destroy()
	end
end)

print("[dingus v3] loaded - RightShift panel, Delete unload")


-- ================= torment pane =================
do
--[[
  dingus torment  -  strap a friend into a device and be horrible about it

  F2     show / hide panel
  Delete unload

  Honest split of what happens:
    * the device (chair, straps, tank, water, bees) is built client-side,
      so only YOU see it. that is how Roblox works: a local script cannot
      create objects on other people's screens.
    * your own character's animation DOES replicate, so everyone sees you
      doing the emote at them. that part is real.

  Nothing here fires remotes, so it cannot get anyone kicked by the game
  itself. It is a pantomime: you perform, they wonder what you are doing.

  "Pin them in place" is the closest thing to stopping them. a client cannot
  really hold another player - their movement belongs to them. so instead we
  hide their real body on your screen and drop an anchored copy of them into
  the chair. to you they are strapped down. to them nothing happened.
]]--

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")

local LP = Players.LocalPlayer

-- ============================================================
-- helpers
-- ============================================================
local function pickParent()
	if gethui then
		local ok, h = pcall(gethui)
		if ok and h then return h end
	end
	local ok, cg = pcall(function() return game:GetService("CoreGui") end)
	if ok and cg then return cg end
	return LP:WaitForChild("PlayerGui")
end

local PARENT = pickParent()
for _, old in ipairs(PARENT:GetChildren()) do
	if old.Name == "DingusTorment" then old:Destroy() end
end

local function rigOf(c) return c and c:FindFirstChild("Rig") end
local function rootOf(c)
	if not c then return nil end
	return c:FindFirstChild("ControllerRootPart")
		or (rigOf(c) and rigOf(c):FindFirstChild("HumanoidRootPart"))
end
local function humOf(c)
	local r = rigOf(c)
	return r and r:FindFirstChildOfClass("Humanoid")
end
local function headOf(c)
	local r = rigOf(c)
	return r and r:FindFirstChild("Head")
end
local function roleOf(c)
	if not c then return "None" end
	local s = tostring(c:GetAttribute("HighlightTag") or "?")
	if s:find("Hunter") then return "Hunter" end
	if s:find("Hider") then return "Hider" end
	if s:find("Spectator") then return "Spectator" end
	return s
end

local S = {
	victim = nil,
	mode = "water",
	active = false,
	freeze = true,
	emoteName = "Point",
	emoteId = 128853357,
}

local EMOTES = {
	{ "Point", 128853357 },
	{ "Wave", 128777973 },
	{ "Laugh", 129423131 },
	{ "Cheer", 129967390 },
	{ "Dance", 182435998 },
}

-- ============================================================
-- device construction
-- ============================================================
local deviceFolder = nil
local nodes = {}          -- { part, offset } or { part, fn }
local savedNeck = nil
local victimChar = nil

local function clearDevice()
	for _, n in ipairs(nodes) do
		if n.part and n.part.Parent then n.part:Destroy() end
	end
	nodes = {}
	if deviceFolder then
		deviceFolder:Destroy()
		deviceFolder = nil
	end
end

-- ============================================================
-- "freeze"  -  the closest thing a client script can do to stopping someone
--
-- you cannot actually stop another player. their movement is theirs, and the
-- server rewrites their position for you every frame. what you CAN do is stop
-- them on your own screen: hide the real body, then strap an anchored copy of
-- them into the chair. from your seat they are pinned. from theirs they are
-- running around wondering why you are pointing at a wall.
-- ============================================================
local freezeOrigin = nil
local statue = nil
local hiddenParts = {}
local hiddenGuis = {}

local function restoreVictim()
	for part, t in pairs(hiddenParts) do
		if part.Parent then pcall(function() part.Transparency = t end) end
	end
	hiddenParts = {}
	for gui, enabled in pairs(hiddenGuis) do
		if gui.Parent then pcall(function() gui.Enabled = enabled end) end
	end
	hiddenGuis = {}
	if statue then pcall(function() statue:Destroy() end) statue = nil end
	freezeOrigin = nil
end

local function hideRealBody(c)
	for _, d in ipairs(c:GetDescendants()) do
		if d:IsA("BasePart") then
			hiddenParts[d] = d.Transparency
			d.Transparency = 1
		elseif d:IsA("BillboardGui") or d:IsA("Highlight") then
			hiddenGuis[d] = d.Enabled
			d.Enabled = false
		end
	end
end

local function buildStatue(c, cf)
	local rig = rigOf(c)
	if not rig then return end
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	local ok, clone = pcall(function() return rig:Clone() end)
	if not ok or not clone then return end

	local rel = cf * hrp.CFrame:Inverse()

	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.Massless = true
		end
	end
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("Humanoid") or d:IsA("Script") or d:IsA("LocalScript")
			or d:IsA("BillboardGui") or d:IsA("Highlight") or d:IsA("Constraint")
			or d:IsA("Force") or d:IsA("Attachment") then
			d:Destroy()
		end
	end
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.CFrame = rel * d.CFrame
		end
	end

	local head = clone:FindFirstChild("Head")
	if head then
		head.CFrame = head.CFrame * CFrame.Angles(math.rad(24), 0, 0)
	end

	clone.Name = "DV_Statue"
	clone.Parent = deviceFolder
	statue = clone
end

local function mkPart(props)
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CastShadow = false
	p.Material = Enum.Material.Wood
	p.Color = Color3.fromRGB(122, 84, 54)
	p.Size = Vector3.new(1, 1, 1)
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	for k, v in pairs(props) do
		p[k] = v
	end
	p.Parent = deviceFolder
	return p
end

local function addRigid(part, offset)
	table.insert(nodes, { part = part, offset = offset })
end
local function addLive(part, fn)
	table.insert(nodes, { part = part, fn = fn })
end

local WOOD = Color3.fromRGB(122, 84, 54)
local DARK = Color3.fromRGB(58, 40, 26)
local METAL = Color3.fromRGB(150, 154, 162)
local ROPE = Color3.fromRGB(186, 146, 96)
local WATER = Color3.fromRGB(120, 190, 255)

local function buildChairBase()
	local seat = mkPart({ Size = Vector3.new(2.2, 0.28, 2.1), Color = WOOD })
	addRigid(seat, CFrame.new(0, -1.45, 1.05))

	local back = mkPart({ Size = Vector3.new(2.3, 2.3, 0.26), Color = WOOD })
	addRigid(back, CFrame.new(0, -0.15, 2.05))

	for i, x in ipairs({ -0.85, 0.85 }) do
		for j, z in ipairs({ 0.25, 1.85 }) do
			local leg = mkPart({ Size = Vector3.new(0.24, 1.7, 0.24), Color = DARK })
			addRigid(leg, CFrame.new(x, -2.3, z))
		end
	end

	-- torso straps
	for _, y in ipairs({ 0.25, -0.55 }) do
		local strap = mkPart({ Size = Vector3.new(2.35, 0.2, 1.9), Color = ROPE, Material = Enum.Material.Fabric })
		addRigid(strap, CFrame.new(0, y, 0.05))
	end
	-- arm straps
	for _, x in ipairs({ -1.15, 1.15 }) do
		local strap = mkPart({ Size = Vector3.new(0.32, 0.2, 1.9), Color = ROPE, Material = Enum.Material.Fabric })
		addRigid(strap, CFrame.new(x, -0.15, 0.05))
	end
end

local function buildWater()
	buildChairBase()

	-- tank above the head
	local tank = mkPart({
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(1.7, 1.5, 1.5),
		Color = METAL,
		Material = Enum.Material.Metal,
	})
	addRigid(tank, CFrame.new(0, 3.2, 0.2) * CFrame.Angles(0, 0, math.rad(90)))

	local spout = mkPart({ Size = Vector3.new(0.26, 0.26, 0.26), Color = METAL, Material = Enum.Material.Metal })
	addRigid(spout, CFrame.new(0, 2.35, 0.2))

	-- falling water column
	local beam = mkPart({
		Size = Vector3.new(0.16, 2.3, 0.16),
		Color = WATER,
		Material = Enum.Material.Neon,
		Transparency = 0.35,
	})
	addLive(beam, function(n, base, headPos, t)
		n.part.CFrame = base * CFrame.new(0, 1.2, 0.2)
		n.part.Transparency = 0.4 + math.sin(t * 14) * 0.14
	end)

	-- growing puddle
	local puddle = mkPart({
		Shape = Enum.PartType.Cylinder,
		Size = Vector3.new(0.08, 0.6, 0.6),
		Color = WATER,
		Material = Enum.Material.Glass,
		Transparency = 0.35,
	})
	addLive(puddle, function(n, base, headPos, t)
		local d = 0.6 + math.min(4.2, (t % 40) * 0.14)
		n.part.Size = Vector3.new(0.08, d, d)
		n.part.CFrame = base * CFrame.new(0, -2.62, 0.2) * CFrame.Angles(0, 0, math.rad(90))
	end)

	-- drips
	for i = 1, 6 do
		local drop = mkPart({
			Size = Vector3.new(0.14, 0.14, 0.14),
			Shape = Enum.PartType.Ball,
			Color = WATER,
			Material = Enum.Material.Neon,
			Transparency = 0.15,
		})
		local phase = (i / 6)
		addLive(drop, function(n, base, headPos, t)
			local f = (t * 0.9 + phase) % 1
			local y = 2.2 - f * 3.4
			n.part.CFrame = base * CFrame.new(0, y, 0.2)
			n.part.Transparency = 0.15 + f * 0.6
		end)
	end
end

local function buildChair()
	buildChairBase()
	local bar = mkPart({ Size = Vector3.new(0.2, 0.2, 2.0), Color = METAL, Material = Enum.Material.Metal })
	addRigid(bar, CFrame.new(0, 1.15, 1.4))
	local bell = mkPart({ Size = Vector3.new(0.7, 0.7, 0.7), Color = Color3.fromRGB(220, 190, 90), Material = Enum.Material.Neon })
	addLive(bell, function(n, base, headPos, t)
		n.part.CFrame = base * CFrame.new(0, 1.75, 1.0) * CFrame.Angles(math.sin(t * 6) * 0.2, 0, math.cos(t * 5) * 0.15)
	end)
end

local function buildBees()
	for i = 1, 16 do
		local bee = mkPart({
			Size = Vector3.new(0.22, 0.22, 0.22),
			Shape = Enum.PartType.Ball,
			Color = Color3.fromRGB(255, 214, 70),
			Material = Enum.Material.Neon,
		})
		local phase = i * 0.42
		local radius = 0.9 + (i % 4) * 0.28
		addLive(bee, function(n, base, headPos, t)
			local hp = headPos
			n.part.CFrame = CFrame.new(hp + Vector3.new(
				math.cos(t * 2.6 + phase) * radius,
				0.5 + math.sin(t * 4.2 + phase) * 0.4,
				math.sin(t * 2.6 + phase) * radius
			))
		end)
	end
end

-- ============================================================
-- emote on your own character (this one replicates)
-- ============================================================
local track = nil

local function stopEmote()
	if track then
		pcall(function() track:Stop() end)
		track = nil
	end
end

local function playEmote()
	stopEmote()
	local c = LP.Character
	local hum = humOf(c)
	if not hum then return false end
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator then
		animator = Instance.new("Animator")
		animator.Parent = hum
	end
	local a = Instance.new("Animation")
	a.AnimationId = "rbxassetid://" .. tostring(S.emoteId)
	local ok, t = pcall(function()
		return animator:LoadAnimation(a)
	end)
	if ok and t then
		t.Looped = true
		pcall(function() t:Play() end)
		track = t
		return true
	end
	return false
end

-- ============================================================
-- start / stop
-- ============================================================
local statusLbl

local function stopTorment(note)
	S.active = false
	restoreVictim()
	if savedNeck and victimChar then
		local rig = rigOf(victimChar)
		local torso = rig and rig:FindFirstChild("Torso")
		local neck = torso and torso:FindFirstChild("Neck")
		if neck and neck:IsA("Motor6D") then
			pcall(function() neck.C0 = savedNeck end)
		end
	end
	savedNeck = nil
	victimChar = nil
	clearDevice()
	stopEmote()
	if statusLbl and note then statusLbl.Text = note end
end

local function startTorment()
	if not S.victim then
		if statusLbl then statusLbl.Text = "pick a victim first" end
		return
	end
	local c = S.victim.Character
	if not c or not rootOf(c) then
		if statusLbl then statusLbl.Text = "that player has no character right now" end
		return
	end

	stopTorment()

	deviceFolder = Instance.new("Folder")
	deviceFolder.Name = "DV_Torment"
	deviceFolder.Parent = workspace

	local cs = rootOf(c)
	if S.freeze then
		freezeOrigin = cs.CFrame
	end

	if S.mode == "water" then
		buildWater()
	elseif S.mode == "chair" then
		buildChair()
	elseif S.mode == "bees" then
		buildBees()
	end

	if S.freeze then
		-- statue first (it copies their current look), then vanish the real one
		buildStatue(c, freezeOrigin)
		hideRealBody(c)
		victimChar = c
	else
		-- head tipped back, staring at the ceiling
		local rig = rigOf(c)
		local torso = rig and rig:FindFirstChild("Torso")
		local neck = torso and torso:FindFirstChild("Neck")
		if neck and neck:IsA("Motor6D") then
			victimChar = c
			savedNeck = neck.C0
			neck.C0 = neck.C0 * CFrame.Angles(math.rad(26), 0, 0)
		end
	end

	local emoted = playEmote()
	S.active = true
	if statusLbl then
		local label = S.mode == "water" and "water torture" or (S.mode == "chair" and "the chair" or "bee swarm")
		statusLbl.Text = "tormenting " .. S.victim.Name .. " (" .. label .. ")"
			.. (S.freeze and "  - pinned on your screen" or "")
			.. (emoted and "" or "  [emote id failed]")
	end
end

-- ============================================================
-- UI
-- ============================================================
local gui = Instance.new("ScreenGui")
gui.Name = "DingusTorment"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 998
gui.Parent = PARENT

local main = Instance.new("Frame")
main.Size = UDim2.fromOffset(300, 512)
main.Position = UDim2.new(0, 210, 0, 70)
main.BackgroundColor3 = Color3.fromRGB(18, 14, 16)
main.BorderSizePixel = 0
main.Active = true
main.Draggable = true
main.Parent = gui
local mc = Instance.new("UICorner")
mc.CornerRadius = UDim.new(0, 10)
mc.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -20, 0, 30)
title.Position = UDim2.new(0, 14, 0, 6)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBold
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = Color3.fromRGB(250, 220, 220)
title.Text = "dingus torment"
title.Parent = main

local sub = Instance.new("TextLabel")
sub.Size = UDim2.new(1, -20, 0, 14)
sub.Position = UDim2.new(0, 14, 0, 34)
sub.BackgroundTransparency = 1
sub.Font = Enum.Font.Gotham
sub.TextSize = 10
sub.TextXAlignment = Enum.TextXAlignment.Left
sub.TextColor3 = Color3.fromRGB(150, 120, 125)
sub.Text = "F2 to hide. the rig is local only, your emote is not."
sub.Parent = main

local pickLbl = Instance.new("TextLabel")
pickLbl.Size = UDim2.new(1, -20, 0, 16)
pickLbl.Position = UDim2.new(0, 14, 0, 52)
pickLbl.BackgroundTransparency = 1
pickLbl.Font = Enum.Font.GothamBold
pickLbl.TextSize = 10
pickLbl.TextXAlignment = Enum.TextXAlignment.Left
pickLbl.TextColor3 = Color3.fromRGB(200, 160, 165)
pickLbl.Text = "VICTIM"
pickLbl.Parent = main

local scroll = Instance.new("ScrollingFrame")
scroll.Size = UDim2.new(1, -28, 0, 108)
scroll.Position = UDim2.new(0, 14, 0, 70)
scroll.BackgroundColor3 = Color3.fromRGB(26, 20, 23)
scroll.BorderSizePixel = 0
scroll.ScrollBarThickness = 4
scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
scroll.Parent = main
local sc = Instance.new("UICorner")
sc.CornerRadius = UDim.new(0, 6)
sc.Parent = scroll
local sl = Instance.new("UIListLayout")
sl.Padding = UDim.new(0, 3)
sl.Parent = scroll
local sp = Instance.new("UIPadding")
sp.PaddingTop = UDim.new(0, 4)
sp.PaddingLeft = UDim.new(0, 4)
sp.PaddingRight = UDim.new(0, 4)
sp.Parent = scroll

local buttons = {}

local function refreshPlayers()
	local list = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LP then table.insert(list, p) end
	end
	table.sort(list, function(a, b) return a.Name:lower() < b.Name:lower() end)

	for _, b in pairs(buttons) do
		if b and b.Parent then b:Destroy() end
	end
	buttons = {}

	for _, p in ipairs(list) do
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 22)
		b.BackgroundColor3 = Color3.fromRGB(34, 26, 30)
		b.BorderSizePixel = 0
		b.AutoButtonColor = false
		b.Font = Enum.Font.Gotham
		b.TextSize = 11
		b.TextXAlignment = Enum.TextXAlignment.Left
		b.Text = "  " .. p.Name
		b.TextColor3 = Color3.fromRGB(215, 205, 208)
		b.Parent = scroll
		local bc = Instance.new("UICorner")
		bc.CornerRadius = UDim.new(0, 4)
		bc.Parent = b
		buttons[p] = b

		local function paint()
			local role = p.Character and roleOf(p.Character) or "?"
			b.Text = "  " .. p.Name .. "  [" .. role .. "]"
			if S.victim == p then
				b.BackgroundColor3 = Color3.fromRGB(120, 40, 48)
				b.TextColor3 = Color3.fromRGB(255, 235, 235)
			else
				b.BackgroundColor3 = Color3.fromRGB(34, 26, 30)
				b.TextColor3 = Color3.fromRGB(215, 205, 208)
			end
		end
		paint()

		b.MouseButton1Click:Connect(function()
			S.victim = p
			for _, other in pairs(buttons) do
				if other and other.Parent then
					other.BackgroundColor3 = Color3.fromRGB(34, 26, 30)
					other.TextColor3 = Color3.fromRGB(215, 205, 208)
				end
			end
			paint()
			statusLbl.Text = "victim: " .. p.Name
		end)
	end

	scroll.CanvasSize = UDim2.new(0, 0, 0, #list * 25 + 6)
end

local modeLbl = Instance.new("TextLabel")
modeLbl.Size = UDim2.new(1, -20, 0, 16)
modeLbl.Position = UDim2.new(0, 14, 0, 186)
modeLbl.BackgroundTransparency = 1
modeLbl.Font = Enum.Font.GothamBold
modeLbl.TextSize = 10
modeLbl.TextXAlignment = Enum.TextXAlignment.Left
modeLbl.TextColor3 = Color3.fromRGB(200, 160, 165)
modeLbl.Text = "DEVICE"
modeLbl.Parent = main

local modeRow = Instance.new("Frame")
modeRow.Size = UDim2.new(1, -28, 0, 26)
modeRow.Position = UDim2.new(0, 14, 0, 204)
modeRow.BackgroundTransparency = 1
modeRow.Parent = main
local mrl = Instance.new("UIListLayout")
mrl.FillDirection = Enum.FillDirection.Horizontal
mrl.Padding = UDim.new(0, 4)
mrl.Parent = modeRow

local modeButtons = {}
local function mkMode(key, label)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, 88, 1, 0)
	b.BackgroundColor3 = key == S.mode and Color3.fromRGB(120, 40, 48) or Color3.fromRGB(34, 26, 30)
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.Font = Enum.Font.Gotham
	b.TextSize = 10
	b.Text = label
	b.TextColor3 = Color3.fromRGB(225, 215, 218)
	b.Parent = modeRow
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 5)
	c.Parent = b
	modeButtons[key] = b
	b.MouseButton1Click:Connect(function()
		S.mode = key
		for k, b2 in pairs(modeButtons) do
			b2.BackgroundColor3 = (k == S.mode) and Color3.fromRGB(120, 40, 48) or Color3.fromRGB(34, 26, 30)
		end
	end)
end
mkMode("water", "Water")
mkMode("chair", "The Chair")
mkMode("bees", "Bee Swarm")

local emoteLbl = Instance.new("TextLabel")
emoteLbl.Size = UDim2.new(1, -20, 0, 16)
emoteLbl.Position = UDim2.new(0, 14, 0, 238)
emoteLbl.BackgroundTransparency = 1
emoteLbl.Font = Enum.Font.GothamBold
emoteLbl.TextSize = 10
emoteLbl.TextXAlignment = Enum.TextXAlignment.Left
emoteLbl.TextColor3 = Color3.fromRGB(200, 160, 165)
emoteLbl.Text = "YOUR EMOTE  (this one everyone sees)"
emoteLbl.Parent = main

local emoteRow = Instance.new("Frame")
emoteRow.Size = UDim2.new(1, -28, 0, 26)
emoteRow.Position = UDim2.new(0, 14, 0, 256)
emoteRow.BackgroundTransparency = 1
emoteRow.Parent = main
local erl = Instance.new("UIListLayout")
erl.FillDirection = Enum.FillDirection.Horizontal
erl.Padding = UDim.new(0, 4)
erl.Parent = emoteRow

local emoteButtons = {}
for _, e in ipairs(EMOTES) do
	local name, id = e[1], e[2]
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, 44, 1, 0)
	b.BackgroundColor3 = (S.emoteName == name) and Color3.fromRGB(60, 90, 130) or Color3.fromRGB(34, 26, 30)
	b.BorderSizePixel = 0
	b.AutoButtonColor = false
	b.Font = Enum.Font.Gotham
	b.TextSize = 9
	b.Text = name
	b.TextColor3 = Color3.fromRGB(225, 215, 218)
	b.Parent = emoteRow
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 5)
	c.Parent = b
	emoteButtons[name] = b
	b.MouseButton1Click:Connect(function()
		S.emoteName = name
		S.emoteId = id
		for k, b2 in pairs(emoteButtons) do
			b2.BackgroundColor3 = (k == S.emoteName) and Color3.fromRGB(60, 90, 130) or Color3.fromRGB(34, 26, 30)
		end
		if S.active then playEmote() end
	end)
end

local freezeBtn = Instance.new("TextButton")
freezeBtn.Size = UDim2.new(1, -28, 0, 26)
freezeBtn.Position = UDim2.new(0, 14, 0, 288)
freezeBtn.BackgroundColor3 = S.freeze and Color3.fromRGB(60, 90, 130) or Color3.fromRGB(34, 26, 30)
freezeBtn.BorderSizePixel = 0
freezeBtn.AutoButtonColor = false
freezeBtn.Font = Enum.Font.Gotham
freezeBtn.TextSize = 10
freezeBtn.Text = ""
freezeBtn.TextColor3 = Color3.fromRGB(225, 215, 218)
freezeBtn.Parent = main
local fbc = Instance.new("UICorner")
fbc.CornerRadius = UDim.new(0, 5)
fbc.Parent = freezeBtn

local function paintFreeze()
	freezeBtn.Text = string.format("  Pin them in place (hide their real body): %s", S.freeze and "ON" or "OFF")
	freezeBtn.BackgroundColor3 = S.freeze and Color3.fromRGB(60, 90, 130) or Color3.fromRGB(34, 26, 30)
end
paintFreeze()
freezeBtn.MouseButton1Click:Connect(function()
	S.freeze = not S.freeze
	paintFreeze()
	if S.active then stopTorment("settings changed - hit START again") end
end)

local startBtn = Instance.new("TextButton")
startBtn.Size = UDim2.new(1, -28, 0, 34)
startBtn.Position = UDim2.new(0, 14, 0, 322)
startBtn.BackgroundColor3 = Color3.fromRGB(130, 38, 44)
startBtn.BorderSizePixel = 0
startBtn.AutoButtonColor = false
startBtn.Font = Enum.Font.GothamBold
startBtn.TextSize = 13
startBtn.Text = "START"
startBtn.TextColor3 = Color3.fromRGB(255, 232, 232)
startBtn.Parent = main
local sbc = Instance.new("UICorner")
sbc.CornerRadius = UDim.new(0, 7)
sbc.Parent = startBtn

local stopBtn = Instance.new("TextButton")
stopBtn.Size = UDim2.new(1, -28, 0, 30)
stopBtn.Position = UDim2.new(0, 14, 0, 362)
stopBtn.BackgroundColor3 = Color3.fromRGB(34, 26, 30)
stopBtn.BorderSizePixel = 0
stopBtn.AutoButtonColor = false
stopBtn.Font = Enum.Font.Gotham
stopBtn.TextSize = 11
stopBtn.Text = "stop / clean up"
stopBtn.TextColor3 = Color3.fromRGB(220, 210, 213)
stopBtn.Parent = main
local stc = Instance.new("UICorner")
stc.CornerRadius = UDim.new(0, 7)
stc.Parent = stopBtn

statusLbl = Instance.new("TextLabel")
statusLbl.Size = UDim2.new(1, -28, 0, 40)
statusLbl.Position = UDim2.new(0, 14, 0, 398)
statusLbl.BackgroundTransparency = 1
statusLbl.Font = Enum.Font.Gotham
statusLbl.TextSize = 10
statusLbl.TextWrapped = true
statusLbl.TextXAlignment = Enum.TextXAlignment.Left
statusLbl.TextYAlignment = Enum.TextYAlignment.Top
statusLbl.TextColor3 = Color3.fromRGB(170, 140, 145)
statusLbl.Text = "pick a victim, pick a device, hit START"
statusLbl.Parent = main

local note = Instance.new("TextLabel")
note.Size = UDim2.new(1, -28, 0, 44)
note.Position = UDim2.new(0, 14, 0, 448)
note.BackgroundTransparency = 1
note.Font = Enum.Font.Gotham
note.TextSize = 9
note.TextWrapped = true
note.TextXAlignment = Enum.TextXAlignment.Left
note.TextYAlignment = Enum.TextYAlignment.Top
note.TextColor3 = Color3.fromRGB(110, 95, 100)
note.Text = "F2 hides the panel. Delete unloads. Your avatar plays the emote for real; the rig and the pinning are your private cinema."
note.Parent = main

startBtn.MouseButton1Click:Connect(function()
	startTorment()
end)

stopBtn.MouseButton1Click:Connect(function()
	stopTorment("stopped, everything cleaned up")
end)

-- ============================================================
-- per-frame device follow
-- ============================================================
task.spawn(function()
	while gui.Parent do
		task.wait(1 / 30)
		if S.active then
			local c = S.victim and S.victim.Character
			local root = rootOf(c)
			local head = headOf(c)

			if victimChar and c ~= victimChar then
				stopTorment("victim died or respawned")
			elseif not root and not freezeOrigin then
				stopTorment("victim left or died")
			else
				local baseCF = freezeOrigin or root.CFrame
				local headPos
				if freezeOrigin then
					headPos = (freezeOrigin * CFrame.new(0, 1.5, 0)).Position
				else
					headPos = (head and head.Position) or (baseCF.Position + Vector3.new(0, 1.5, 0))
				end

				local t = os.clock()
				for _, n in ipairs(nodes) do
					if n.part and n.part.Parent then
						if n.fn then
							pcall(n.fn, n, baseCF, headPos, t)
						else
							n.part.CFrame = baseCF * n.offset
						end
					end
				end

				-- the server keeps telling us where they really are; keep them
				-- invisible anyway so the illusion holds
				if freezeOrigin then
					for part in pairs(hiddenParts) do
						if part.Parent and part.Transparency ~= 1 then
							part.Transparency = 1
						end
					end
				end
			end
		end
	end
end)

-- keep the victim list live
task.spawn(function()
	while gui.Parent do
		task.wait(1.5)
		pcall(refreshPlayers)
		if S.victim and not S.victim.Parent then
			S.victim = nil
			stopTorment("victim left the server")
		end
	end
end)

UIS.InputBegan:Connect(function(i, gp)
	if gp then return end
	if i.KeyCode == Enum.KeyCode.F2 then
		main.Visible = not main.Visible
	elseif i.KeyCode == Enum.KeyCode.Delete then
		stopTorment()
		gui:Destroy()
	end
end)

pcall(refreshPlayers)
print("[dingus torment] loaded")

-- dock the torment panel into the shared window
main.Position = UDim2.new(0, 300, 0, 0)
main.Draggable = false
main.Active = false
main.Parent = BOX
_tormentGui = gui
_tormentUnload = function(note) stopTorment(note or "unloaded") end

end

print("[dingus] merged build loaded - RightShift window, Delete unload")
