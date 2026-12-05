--!nonstrict
--[[
	Wastflow.lol - single-script menu + features (no bridge, no loopback HTTP).
	Replaces ext_ui.cpp (ImGui) and ShawezClient.luau (bridge client).

	Boot order: UI -> assets (icon) -> module loader (by PlaceId) -> default config -> ui settings.
	Remote code is only fetched from CONFIG.LoaderUrl; the per-place module is fetched and
	executed lazily, the first time the user enables it on the Module tab.

	LOADER contract (file at CONFIG.LoaderUrl, returns a table):
		return { [110175021189594] = { Name = "Ability Arena", Version = "1.0.0", Url = "https://.../aa.luau" } }
	(array form { {PlaceId = ..., Url = ...} } and a bare url string as value also work)

	MODULE contract (file at entry.Url):
		return function(ctx)  -- ctx.Panel = UI section on the Module tab (Header/Toggle/Slider/...)
			return { setEnabled = function(on) end, onKey = function() end, destroy = function() end }
		end
]]

-- =====================================================================================
-- CONFIG  (everything you need to fill in lives here)
-- =====================================================================================
local CONFIG = {
	Name      = "Wastflow.lol",
	Version   = "v1.0.0",
	Developer = "xaster1337",
	LoaderUrl = "https://raw.githubusercontent.com/xaster1337/xaster1337.github.io/refs/heads/master/Wastflow.lol/Modules/loader.luau",   -- <- .luau with PlaceId -> module url
	Folder    = "Wastflow.lol",          -- executor workspace folder (configs, asset cache)
	MenuKey   = "KeyCode:Insert",        -- default menu key, changeable in Settings
	Links     = {
		Github  = "https://github.com/teamshawez",
		Discord = "https://discord.gg/BnpMq3bHV9",
	},
}

-- name -> url. Downloaded once per launch into <Folder>/assets, shown via getcustomasset.
local ASSETS = {
	Icon = "https://xaster1337.github.io/master/Wastflow.lol/icon.png",
}

local CHANGELOG = {
	{ "Luau menu, no bridge", "02.12.2026" },
	{ "Module loader by PlaceId", "02.12.2026" },
	{ "Assets loaded from urls", "02.12.2026" },
}

-- =====================================================================================
-- services / executor functions
-- =====================================================================================
local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local UIS                = game:GetService("UserInputService")
local HttpService        = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local GuiService         = game:GetService("GuiService")
local LocalPlayer        = Players.LocalPlayer
local Camera             = workspace.CurrentCamera

local req      = request or http_request or (syn and syn.request)
local mouserel = mousemoverel or (syn and syn.mousemoverel)
local hasDrawing = Drawing ~= nil and pcall(function() return Drawing.new end) and type(Drawing.new) == "function"
local fs = {
	write = writefile, read = readfile, isfile = isfile, isfolder = isfolder,
	mk = makefolder, list = listfiles, del = delfile,
}
local fsOk = fs.write and fs.read and fs.isfile and fs.isfolder and fs.mk and fs.list and fs.del and true or false

local function log(msg) print("[Wastflow] " .. tostring(msg)) end
local function isUrl(u) return type(u) == "string" and u:match("^https?://") ~= nil and not u:find("PUT_") end

-- re-execute safe: tear down the previous instance first
local genv = (getgenv and getgenv()) or _G
if genv.WastflowLol and genv.WastflowLol.Unload then pcall(genv.WastflowLol.Unload) end

local conns, cleanups = {}, {}
local function track(c) conns[#conns + 1] = c return c end

local function httpGet(url)
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if ok and type(body) == "string" and #body > 0 then return body end
	if req then
		local ok2, r = pcall(req, { Url = url, Method = "GET" })
		if ok2 and r and r.StatusCode == 200 and r.Body and #r.Body > 0 then return r.Body end
	end
	return nil
end

-- =====================================================================================
-- state (same keys as the old ext_ui.cpp config) + control registry
-- =====================================================================================
local ACCENT = Color3.fromRGB(125, 142, 64)
local F = {
	esp_enable = false, esp_skeleton = true, esp_highlight = true, esp_box = true, esp_team = true,
	esp_max_dist = 450, esp_box_style = 0,
    esp_box_color = ACCENT, esp_skel_color = ACCENT,
    esp_hl_fill = ACCENT, esp_hl_outline = ACCENT,
	aim_enable = false, aim_team = true, aim_wall = true, aim_smooth = 0.35,
	fov_enable = true, fov_color = ACCENT, fov_size = 120, fov_style = 0, -- 0 Mouse, 1 Center
	aim_part = 0, aim_type = 0, aim_key = "", aim_key_type = 2,            -- key type: 0 Hold, 1 Switch, 2 Always
	aim_exceptions = {},
	hitbox_enable = false, hitbox_size = 10, hitbox_part = "HumanoidRootPart",
	aspect_enable = false, aspect_x = 1, aspect_y = 1,
	menu_key = CONFIG.MenuKey,
}
local KEYS, KEYSET = {}, {}
local Controls, Pending, ModOn = {}, {}, {}

local function reg(key, default)
	if F[key] == nil then F[key] = default end
	if key:sub(1, 1) ~= "_" and not KEYSET[key] then KEYSET[key] = true KEYS[#KEYS + 1] = key end
end
for k in pairs(F) do reg(k) end

local function bindControl(key, setFn)
	Controls[key] = setFn
	local p = Pending[key]
	if p ~= nil then Pending[key] = nil pcall(setFn, p) end
end

-- =====================================================================================
-- keybinds: "KeyCode:E" / "UserInputType:MouseButton2" / "" (none)
-- =====================================================================================
local function enumItem(kind, name)
	local ok, v = pcall(function() return Enum[kind][name] end)
	return ok and v or nil
end
local function bindName(s)
	if not s or s == "" then return "none" end
	local kind, name = s:match("^(%w+):(%w+)$")
	if not kind then return "none" end
	if kind == "UserInputType" then local n = name:gsub("MouseButton", "Mouse ") return n end
	return name
end
local function bindDown(s)
	if not s or s == "" then return false end
	local kind, name = s:match("^(%w+):(%w+)$")
	if kind == "KeyCode" then local kc = enumItem("KeyCode", name) return kc ~= nil and UIS:IsKeyDown(kc) end
	if kind == "UserInputType" then local ut = enumItem("UserInputType", name) return ut ~= nil and UIS:IsMouseButtonPressed(ut) end
	return false
end
local function bindMatches(input, s)
	if not s or s == "" then return false end
	local kind, name = s:match("^(%w+):(%w+)$")
	local item = kind and enumItem(kind, name)
	if not item then return false end
	if kind == "KeyCode" then return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == item end
	return input.UserInputType == item
end
local function inputToBind(i)
	if i.UserInputType == Enum.UserInputType.Keyboard then
		if i.KeyCode == Enum.KeyCode.Escape then return "" end
		return "KeyCode:" .. i.KeyCode.Name
	end
	if i.UserInputType == Enum.UserInputType.MouseButton2 or i.UserInputType == Enum.UserInputType.MouseButton3 then
		return "UserInputType:" .. i.UserInputType.Name
	end
	return nil
end

-- =====================================================================================
-- assets: { Name = url } -> cached file -> getcustomasset
-- =====================================================================================
local Assets = {}
local function ensureDirs()
	if not fsOk then return false end
	for _, p in ipairs({ CONFIG.Folder, CONFIG.Folder .. "/configs", CONFIG.Folder .. "/assets" }) do
		if not fs.isfolder(p) then pcall(fs.mk, p) end
	end
	return true
end
local function loadAssets()
	if not (ensureDirs() and getcustomasset) then
		log("assets: executor has no filesystem/getcustomasset, skipping")
		return
	end
	for name, url in pairs(ASSETS) do
		if isUrl(url) then
			local path = CONFIG.Folder .. "/assets/" .. name .. ".png"
			local body = httpGet(url)
			if body then pcall(fs.write, path, body) else log("assets: download failed for " .. name) end
			if fs.isfile(path) then
				local ok, id = pcall(getcustomasset, path)
				if ok then Assets[name] = id end
			end
		else
			log("assets: url for '" .. name .. "' is not set")
		end
	end
end

-- =====================================================================================
-- UI toolkit (1:1 RBXMX layout)
-- =====================================================================================
local T = {
	bg = Color3.fromRGB(25, 25, 25), panel = Color3.fromRGB(30, 30, 30), el = Color3.fromRGB(35, 35, 35),
	line = Color3.fromRGB(45, 45, 45), accent = ACCENT,
	text = Color3.new(1, 1, 1), dim = Color3.fromRGB(160, 160, 160),
}
local ALIGN_L, ALIGN_R, ALIGN_C = Enum.TextXAlignment.Left, Enum.TextXAlignment.Right, Enum.TextXAlignment.Center
local AUTO_Y = Enum.AutomaticSize.Y

local function new(class, props, parent)
	local o = Instance.new(class)
	if o:IsA("GuiObject") then o.BorderSizePixel = 0 end
	for k, v in pairs(props or {}) do o[k] = v end
	if parent then o.Parent = parent end
	return o
end
local function corner(p, r) return new("UICorner", { CornerRadius = UDim.new(0, r or 5) }, p) end
local function stroke(p, col, tr)
	return new("UIStroke", { Color = col or T.line, Thickness = 1, Transparency = tr or 0.1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, p)
end
local function pad(p, l, t, r, b)
	return new("UIPadding", { PaddingLeft = UDim.new(0, l), PaddingTop = UDim.new(0, t), PaddingRight = UDim.new(0, r), PaddingBottom = UDim.new(0, b) }, p)
end
local function setFont(obj, family, weight, style, fallback)
	if fallback then obj.Font = fallback end
	pcall(function()
		obj.FontFace = Font.new("rbxasset://fonts/families/" .. family .. ".json", weight or Enum.FontWeight.Regular, style or Enum.FontStyle.Normal)
	end)
end
local function lbl(props, parent)
	local d = { BackgroundTransparency = 1, TextColor3 = T.text, Font = Enum.Font.Arial, TextSize = 14, TextXAlignment = ALIGN_L }
	for k, v in pairs(props) do d[k] = v end
	return new("TextLabel", d, parent)
end
local function shadow(parent, props)
	local ok, s = pcall(Instance.new, "UIShadow")
	if not ok or not s then return nil end
	for k, v in pairs(props) do
		pcall(function() s[k] = v end)
	end
	s.Parent = parent
	return s
end

local gui = new("ScreenGui", { Name = CONFIG.Name, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 999, IgnoreGuiInset = true })
if syn and syn.protect_gui then pcall(syn.protect_gui, gui) end
local parentOk = pcall(function() gui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
if not parentOk or not gui.Parent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

local Menu = { open = true }
local window = new("Frame", { Name = "Main-Window", Size = UDim2.fromOffset(700, 500), Position = UDim2.new(0.5, -350, 0.5, -250), BackgroundColor3 = T.bg }, gui)
corner(window, 5)
shadow(window, { BlurRadius = UDim.new(0, 25), Color = Color3.new(0, 0, 0), Inset = false, Offset = UDim2.new(), Spread = UDim2.fromOffset(5, 5), Transparency = 0.5, ShowBehindParent = true, ZIndex = -1 })
shadow(window, { Name = "InsetUIShadow", BlurRadius = UDim.new(0, 25), Color = T.accent, Inset = true, Offset = UDim2.new(), Spread = UDim2.fromOffset(5, 5), Transparency = 0.7, ShowBehindParent = true, ZIndex = -1 })
new("UIListLayout", { FillDirection = Enum.FillDirection.Vertical, HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Top, SortOrder = Enum.SortOrder.LayoutOrder }, window)

local modalBtn = new("TextButton", { Size = UDim2.new(), BackgroundTransparency = 1, Text = "", Modal = true }, gui) -- frees the cursor while the menu is open
local savedMouseBehavior = UIS.MouseBehavior
local savedMouseIconEnabled = UIS.MouseIconEnabled

-- titlebar
local titlebar = new("Frame", { Name = "Titlebar", Size = UDim2.new(1, 0, 0.071, 0), BackgroundTransparency = 1, ClipsDescendants = true, LayoutOrder = 0 }, window)
shadow(titlebar, { BlurRadius = UDim.new(0, 15), Color = Color3.new(1, 1, 1), Inset = true, Offset = UDim2.new(), Spread = UDim2.fromOffset(-50, -20), Transparency = 0.5, ShowBehindParent = true, ZIndex = -1 })
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 5) }, titlebar)
pad(titlebar, 5, 5, 5, 5)

local icon = new("ImageLabel", { Name = "Icon", Size = UDim2.fromScale(0.037, 1), BackgroundColor3 = T.el, BackgroundTransparency = 0, Image = "", ScaleType = Enum.ScaleType.Fit, LayoutOrder = 0 }, titlebar)
corner(icon, 5)

local titleLbl = lbl({ Name = "Title", Text = CONFIG.Name, TextSize = 14, TextXAlignment = ALIGN_C, Size = UDim2.fromScale(0.1, 1), LayoutOrder = 1 }, titlebar)
setFont(titleLbl, "SourceSansPro", Enum.FontWeight.Regular, Enum.FontStyle.Italic, Enum.Font.SourceSansItalic)

local titleSep = new("Frame", { Size = UDim2.fromScale(0.006, 0.7), BackgroundColor3 = T.line, LayoutOrder = 2 }, titlebar)
corner(titleSep, 1)

local tabBar = new("ScrollingFrame", {
	Size = UDim2.fromScale(0.835, 1), BackgroundTransparency = 1, ClipsDescendants = true, LayoutOrder = 3,
	ScrollBarThickness = 1, ScrollBarImageColor3 = Color3.new(1, 1, 1), CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X,
	HorizontalScrollBarInset = Enum.ScrollBarInset.Always, ElasticBehavior = Enum.ElasticBehavior.Always,
}, titlebar)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Top, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 5) }, tabBar)
pad(tabBar, 1, 1, 1, 1)

do -- drag by the titlebar
	local dragging, dragStart, startPos = false, nil, nil
	track(titlebar.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, dragStart, startPos = true, i.Position, window.Position
		end
	end))
	track(UIS.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = i.Position - dragStart
			window.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
	track(UIS.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
	end))
end

-- shared drag handler for sliders / color picker (screen-space mouse position)
local activeDrag = nil
local function uiMousePosition()
    local p = UIS:GetMouseLocation()
    local inset = GuiService:GetGuiInset()
    return Vector2.new(p.X - inset.X, p.Y - inset.Y)
end
track(UIS.InputChanged:Connect(function(i)
	if activeDrag and i.UserInputType == Enum.UserInputType.MouseMovement then activeDrag(uiMousePosition()) end
end))
track(UIS.InputEnded:Connect(function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton1 then activeDrag = nil end
end))
local function beginDrag(fn) activeDrag = fn fn(uiMousePosition()) end

-- Main -> Content -> LeftPanel / RightPanel
local mainFrame = new("Frame", { Name = "Main", Size = UDim2.new(1, 0, 0.929, 0), BackgroundColor3 = T.bg, LayoutOrder = 1 }, window)
corner(mainFrame, 5)
pad(mainFrame, 10, 10, 10, 10)
new("UIListLayout", { FillDirection = Enum.FillDirection.Vertical, HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Top, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 10) }, mainFrame)

local content = new("Frame", { Name = "Content", Size = UDim2.fromScale(1, 1), BackgroundColor3 = T.bg, LayoutOrder = 1 }, mainFrame)
corner(content, 5); stroke(content, T.el, 0.1); pad(content, 5, 5, 5, 5)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, HorizontalAlignment = Enum.HorizontalAlignment.Left, VerticalAlignment = Enum.VerticalAlignment.Top, SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 5) }, content)

local leftPanel = new("Frame", { Name = "LeftPanel", Size = UDim2.fromScale(0.494, 1), BackgroundColor3 = T.panel, LayoutOrder = 0 }, content)
corner(leftPanel, 5)
local rightPanel = new("Frame", { Name = "RightPanel", Size = UDim2.fromScale(0.494, 1), BackgroundColor3 = T.panel, LayoutOrder = 1 }, content)
corner(rightPanel, 5)

local captureFn = nil -- keybind capture, consumed by the global InputBegan below

local function makeSection(scroll)
	local S, order = {}, 0
	local function nextOrder() order += 1 return order end
	local function row(h) return new("Frame", { Size = UDim2.new(1, 0, 0, h), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll) end
	local function styleBtn(b) b.BackgroundColor3 = T.el corner(b, 5) stroke(b, T.line, 0.1) return b end

	function S:Header(text)
		return lbl({ Text = text, Font = Enum.Font.Arial, TextSize = 14, TextXAlignment = ALIGN_C, Size = UDim2.new(1, 0, 0, 22), LayoutOrder = nextOrder() }, scroll)
	end
	function S:CollapsingHeader(text, open)
		local head = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = "", AutoButtonColor = false, LayoutOrder = nextOrder() }, scroll)
		styleBtn(head)
		local title = lbl({ Text = "▾  " .. tostring(text), Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -16, 1, 0) }, head)
		local body = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, BackgroundTransparency = 1, Visible = open ~= false, LayoutOrder = nextOrder() }, scroll)
		new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, body)
		local child = makeSection(body)
		head.Activated:Connect(function()
			body.Visible = not body.Visible
			title.Text = (body.Visible and "▾  " or "▸  ") .. tostring(text)
		end)
		if open == false then title.Text = "▸  " .. tostring(text) end
		return child
	end
	function S:Separator()
		local s = new("Frame", { Name = "separator", Size = UDim2.new(1, 0, 0, 3), BackgroundColor3 = T.line, LayoutOrder = nextOrder() }, scroll)
		corner(s, 1)
		return s
	end
	function S:Label(text)
		return lbl({ Text = text, TextColor3 = T.dim, Size = UDim2.new(1, 0, 0, 18), TextWrapped = true, LayoutOrder = nextOrder() }, scroll)
	end
	function S:Info(title, value)
		local r = row(28)
		local titleStr = tostring(title)
		local longTitle = #titleStr > 15
		lbl({
			Name = "TitleLabel",
			Text = titleStr,
			Size = UDim2.fromScale(longTitle and 0.65 or 0.3, 1),
			TextXAlignment = longTitle and ALIGN_L or ALIGN_C,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, r)
		local v = lbl({
			Name = "ValueLabel",
			Text = tostring(value),
			Position = UDim2.fromScale(longTitle and 0.65 or 0.32, 0),
			Size = UDim2.fromScale(longTitle and 0.35 or 0.68, 1),
			TextXAlignment = longTitle and ALIGN_R or ALIGN_L,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, r)
		setFont(v, "Arial", Enum.FontWeight.Regular, Enum.FontStyle.Italic, Enum.Font.Arial)
		return function(t) v.Text = tostring(t) end
	end
	function S:Button(text, fn)
		local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = text, TextColor3 = T.text, Font = Enum.Font.Arial, TextSize = 14, TextXAlignment = ALIGN_C, AutoButtonColor = true, LayoutOrder = nextOrder() }, scroll)
		styleBtn(b)
		b.Activated:Connect(function() if fn then task.spawn(fn) end end)
		return b
	end
	function S:TextBox(placeholder)
		local tb = new("TextBox", { Size = UDim2.new(1, 0, 0, 26), Text = "", PlaceholderText = placeholder, PlaceholderColor3 = T.dim, TextColor3 = T.text, Font = Enum.Font.Arial, TextSize = 14, ClearTextOnFocus = false, LayoutOrder = nextOrder() }, scroll)
		styleBtn(tb)
		return tb
	end

	function S:Toggle(label, key, onChange, default)
		reg(key, default or false)
		local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = "", AutoButtonColor = false, LayoutOrder = nextOrder() }, scroll)
		styleBtn(b)
		lbl({ Text = label, Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -36, 1, 0) }, b)
		local box = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(14, 14) }, b)
		corner(box, 3)
		local function paint() box.BackgroundColor3 = F[key] and T.accent or T.line end
		local function set(v, fire)
			F[key] = v and true or false
			paint()
			if fire and onChange then task.spawn(onChange, F[key]) end
		end
		paint()
		b.Activated:Connect(function() set(not F[key], true) end)
		bindControl(key, function(v) set(v == true or v == 1, true) end)
	end

	function S:Slider(label, key, min, max, dec, default, onChange)
		reg(key, default)
		local r = row(38)
		lbl({ Text = label, Size = UDim2.new(0.6, 0, 0, 18) }, r)
		local val = lbl({ TextXAlignment = ALIGN_R, TextColor3 = T.dim, Position = UDim2.fromScale(0.6, 0), Size = UDim2.new(0.4, 0, 0, 18) }, r)
		local track_ = new("Frame", { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = T.el }, r)
		corner(track_, 3); stroke(track_)
		local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = T.accent }, track_)
		corner(fill, 3)
		local hit = new("TextButton", { Position = UDim2.fromOffset(0, 16), Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, Text = "" }, r)
		local function paint()
			fill.Size = UDim2.fromScale(math.clamp((F[key] - min) / (max - min), 0, 1), 1)
			val.Text = string.format("%." .. dec .. "f", F[key])
		end
		local function set(v, fire)
			v = tonumber(v) or F[key]
			v = math.clamp(v, min, max)
			local m = 10 ^ dec
			F[key] = math.floor(v * m + 0.5) / m
			paint()
			if fire and onChange then task.spawn(onChange, F[key]) end
		end
		paint()
		hit.InputBegan:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag(function(m)
					local a = (m.X - track_.AbsolutePosition.X) / math.max(track_.AbsoluteSize.X, 1)
					set(min + (max - min) * math.clamp(a, 0, 1), true)
				end)
			end
		end)
		bindControl(key, function(v) set(v, true) end)
	end

	function S:Input(label, key, min, max, default, onChange, isInt)
		reg(key, default)
		local r = row(26)
		lbl({ Text = label, Size = UDim2.new(1, -80, 1, 0) }, r)
		local tb = new("TextBox", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(72, 26), TextColor3 = T.text, Font = Enum.Font.Arial, TextSize = 14, ClearTextOnFocus = false, Text = "" }, r)
		styleBtn(tb)
		local function paint() tb.Text = isInt and string.format("%d", F[key]) or string.format("%.2f", F[key]) end
		local function set(v, fire)
			v = tonumber(v) or F[key]
			v = math.clamp(v, min, max)
			if isInt then v = math.floor(v + 0.5) end
			F[key] = v
			paint()
			if fire and onChange then task.spawn(onChange, v) end
		end
		paint()
		tb.FocusLost:Connect(function() set(tb.Text, true) end)
		bindControl(key, function(v) set(v, true) end)
	end

	-- key == nil -> value kept locally (used by the config picker). byName -> value is the option string, else 0-based index
	function S:Dropdown(label, key, options, opts)
		opts = opts or {}
		local byName = opts.byName
		local localv = opts.default
		if key then reg(key, opts.default or (byName and options[1] or 0)) end
		local cont = new("Frame", { Size = UDim2.new(1, 0, 0, 26), AutomaticSize = AUTO_Y, BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
		new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, cont)
		local head = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = "", AutoButtonColor = false, LayoutOrder = 1 }, cont)
		styleBtn(head)
		local headTxt = lbl({ Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -16, 1, 0) }, head)
		local list = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, BackgroundTransparency = 1, Visible = false, LayoutOrder = 2 }, cont)
		new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, list)
		local function get() if key then return F[key] end return localv end
		local function paint()
			local v = get()
			local shown
			if byName then shown = (v == nil or v == "") and "-" or tostring(v) else shown = options[(tonumber(v) or 0) + 1] or "-" end
			headTxt.Text = label .. " : " .. shown
		end
		local function set(v, fire)
			if byName then v = tostring(v or "") else v = math.clamp(math.floor(tonumber(v) or 0), 0, math.max(#options - 1, 0)) end
			if key then F[key] = v else localv = v end
			paint()
			if fire then
				if opts.onSelect then task.spawn(opts.onSelect, v) end
			end
		end
		local function rebuild()
			for _, c in ipairs(list:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
			for idx, name in ipairs(options) do
				local ob = new("TextButton", { Size = UDim2.new(1, 0, 0, 22), Text = name, TextColor3 = T.text, Font = Enum.Font.Arial, TextSize = 14, AutoButtonColor = true, LayoutOrder = idx }, list)
				ob.BackgroundColor3 = T.panel corner(ob)
				ob.Activated:Connect(function() set(byName and name or (idx - 1), true) list.Visible = false end)
			end
		end
		rebuild() paint()
		head.Activated:Connect(function() list.Visible = not list.Visible end)
		if key then bindControl(key, function(v) set(v, true) end) end
		return {
			SetOptions = function(_, o) options = o rebuild() paint() end,
			Get = function() return get() end,
			Set = function(_, v) set(v, false) end,
		}
	end

	function S:Color(label, key, default)
		reg(key, default)
		local cont = new("Frame", { Size = UDim2.new(1, 0, 0, 26), AutomaticSize = AUTO_Y, BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
		new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, cont)
		local head = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = "", AutoButtonColor = false, LayoutOrder = 1 }, cont)
		styleBtn(head)
		lbl({ Text = label, Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -40, 1, 0) }, head)
		local sw = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(20, 14) }, head)
		corner(sw, 3); stroke(sw, T.text, 0.7)
		local pk = new("Frame", { Size = UDim2.new(1, 0, 0, 110), BackgroundColor3 = T.panel, Visible = false, LayoutOrder = 2 }, cont)
		corner(pk); pad(pk, 5, 5, 5, 5)
		local h, s, v = F[key]:ToHSV()
		local sv = new("Frame", { Size = UDim2.new(1, -24, 1, 0), BackgroundColor3 = Color3.fromHSV(h, 1, 1) }, pk)
		local wh = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1) }, sv)
		new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 1) }) }, wh)
		local bl = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0) }, sv)
		new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }) }, bl)
		local knob = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(8, 8), BackgroundTransparency = 1, ZIndex = 3 }, sv)
		corner(knob, 4); stroke(knob, T.text, 0)
		local hue = new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 16, 1, 0), BackgroundColor3 = Color3.new(1, 1, 1) }, pk)
		local seq = {}
		for i = 0, 6 do seq[#seq + 1] = ColorSequenceKeypoint.new(i / 6, Color3.fromHSV(math.min(i / 6, 0.999), 1, 1)) end
		new("UIGradient", { Rotation = 90, Color = ColorSequence.new(seq) }, hue)
		local hknob = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Size = UDim2.new(1, 0, 0, 3), BackgroundColor3 = T.text, ZIndex = 3 }, hue)

		local function paint()
			sw.BackgroundColor3 = F[key]
			sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
			knob.Position = UDim2.fromScale(s, 1 - v)
			hknob.Position = UDim2.fromScale(0, h)
		end
		local onChange = nil
		local function commit(fire)
			F[key] = Color3.fromHSV(h, s, v)
			paint()
			if fire and onChange then task.spawn(onChange, F[key]) end
		end
		paint()
		sv.InputBegan:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag(function(m)
					s = math.clamp((m.X - sv.AbsolutePosition.X) / math.max(sv.AbsoluteSize.X, 1), 0, 1)
					v = 1 - math.clamp((m.Y - sv.AbsolutePosition.Y) / math.max(sv.AbsoluteSize.Y, 1), 0, 1)
					commit(true)
				end)
			end
		end)
		hue.InputBegan:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag(function(m)
					h = math.clamp((m.Y - hue.AbsolutePosition.Y) / math.max(hue.AbsoluteSize.Y, 1), 0, 0.999)
					commit(true)
				end)
			end
		end)
		head.Activated:Connect(function() pk.Visible = not pk.Visible end)
		bindControl(key, function(c)
			if typeof(c) == "table" and #c == 3 then c = Color3.new(c[1], c[2], c[3]) end
			if typeof(c) == "Color3" then h, s, v = c:ToHSV() commit(true) end
		end)
	end

	function S:Keybind(label, key, onChange)
		reg(key, "")
		local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 26), Text = "", AutoButtonColor = false, LayoutOrder = nextOrder() }, scroll)
		styleBtn(b)
		local txt = lbl({ Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -16, 1, 0), TextXAlignment = ALIGN_C }, b)
		local listening = false
		local function paint() txt.Text = listening and "Press a key...  (Esc = clear)" or (label .. " : " .. bindName(F[key])) end
		local function set(s, fire)
			F[key] = s or ""
			listening = false
			paint()
			if fire and onChange then task.spawn(onChange, F[key]) end
		end
		paint()
		b.Activated:Connect(function()
			if listening then return end
			listening = true paint()
			captureFn = function(s) set(s, true) end
		end)
		bindControl(key, function(s) set(type(s) == "string" and s or "", false) end)
	end

	function S:PlayerList(key)
		reg(key, {})
		local box = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = AUTO_Y, BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
		new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, box)
		local function rebuild()
			for _, c in ipairs(box:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
			local n = 0
			for _, p in ipairs(Players:GetPlayers()) do
				if p ~= LocalPlayer then
					n += 1
					local name = p.Name
					local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 22), Text = "", AutoButtonColor = false, LayoutOrder = n }, box)
					styleBtn(b)
					lbl({ Text = name, Position = UDim2.fromOffset(8, 0), Size = UDim2.new(1, -36, 1, 0) }, b)
					local mark = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(12, 12) }, b)
					corner(mark, 3)
					local function paint() mark.BackgroundColor3 = F[key][name] and T.accent or T.line end
					paint()
					b.Activated:Connect(function() F[key][name] = (not F[key][name]) or nil paint() end)
				end
			end
			if n == 0 then lbl({ Text = "no players", TextColor3 = T.dim, Size = UDim2.new(1, 0, 0, 18) }, box) end
		end
		rebuild()
		track(Players.PlayerAdded:Connect(function() task.defer(rebuild) end))
		track(Players.PlayerRemoving:Connect(function() task.defer(rebuild) end))
		bindControl(key, function(arr)
			local set = {}
			if type(arr) == "table" then for _, n in ipairs(arr) do set[tostring(n)] = true end end
			F[key] = set
			rebuild()
		end)
	end

	return S
end

local Tabs, TabOrder, currentTab = {}, 0, nil
local function selectTab(name)
	currentTab = name
	for n, t in pairs(Tabs) do
		local on = n == name
		t.leftPage.Visible = on
		t.rightPage.Visible = on
		t.btn.BackgroundColor3 = on and T.el or T.panel
		t.btn.TextColor3 = on and T.text or T.dim
		if t.shadow then pcall(function() t.shadow.Transparency = on and 0.45 or 0.75 end) end
	end
end
local function addTab(name)
	TabOrder += 1
	local btn = new("TextButton", {
		Size = UDim2.fromScale(0.15, 1), Text = name, TextColor3 = T.text, TextSize = 14,
		BackgroundColor3 = T.panel, AutoButtonColor = true, LayoutOrder = TabOrder,
	}, tabBar)
	setFont(btn, "Arial", Enum.FontWeight.Regular, Enum.FontStyle.Italic, Enum.Font.Arial)
	corner(btn, 5); stroke(btn, T.line, 0.1)
	local btnShadow = shadow(btn, {
		BlurRadius = UDim.new(0, 35), Color = Color3.new(1, 1, 1), Inset = true,
		Offset = UDim2.new(), Spread = UDim2.fromOffset(24, 24), Transparency = 0.5, ShowBehindParent = true, ZIndex = -1,
	})
	local function panel(parent)
		local sc = new("ScrollingFrame", {
			Name = name, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false,
			ScrollBarThickness = 2, CanvasSize = UDim2.new(), AutomaticCanvasSize = AUTO_Y,
			ScrollingDirection = Enum.ScrollingDirection.Y, ScrollBarImageColor3 = T.accent, ClipsDescendants = true,
		}, parent)
		pad(sc, 10, 5, 10, 5)
		new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, sc)
		return sc, makeSection(sc)
	end
	local lPage, leftSec = panel(leftPanel)
	local rPage, rightSec = panel(rightPanel)
	local tab = { Left = leftSec, Right = rightSec, leftPage = lPage, rightPage = rPage, btn = btn, shadow = btnShadow }
	Tabs[name] = tab
	btn.Activated:Connect(function() selectTab(name) end)
	return tab
end

-- =====================================================================================
-- config & persistent UI settings files
-- =====================================================================================
local CFG_DIR = CONFIG.Folder .. "/configs"
local UI_CFG_PATH = CONFIG.Folder .. "/ui.cfg"

local function readUiSettings()
	if not (fsOk and fs.isfile(UI_CFG_PATH)) then return nil end
	local ok, t = pcall(function() return HttpService:JSONDecode(fs.read(UI_CFG_PATH)) end)
	return ok and type(t) == "table" and t or nil
end
local function writeUiSettings()
	if not fsOk then return end
	ensureDirs()
	pcall(fs.write, UI_CFG_PATH, HttpService:JSONEncode({ menu_key = F.menu_key }))
end

local function cfgNames()
	local out = {}
	if not fsOk then return out end
	ensureDirs()
	local ok, files = pcall(fs.list, CFG_DIR)
	if not ok then return out end
	for _, p in ipairs(files) do
		local n = p:match("([^/\\]+)%.cfg$")
		if n then out[#out + 1] = n end
	end
	table.sort(out)
	return out
end
local function sanitizeName(n)
	n = tostring(n or ""):gsub("[^%w%-_ ]", "")
	return (n:match("^%s*(.-)%s*$"))
end
local function serialize()
	local t = {}
	for _, k in ipairs(KEYS) do
		local val = F[k]
		if typeof(val) == "Color3" then t[k] = { val.R, val.G, val.B }
		elseif k == "aim_exceptions" then
			local a = {}
			for n in pairs(val) do a[#a + 1] = n end
			table.sort(a)
			t[k] = a
		else t[k] = val end
	end
	for k, v in pairs(Pending) do if t[k] == nil then t[k] = v end end -- module widgets that are not loaded yet
	t.modules = ModOn
	return HttpService:JSONEncode(t)
end
local function applyConfig(t)
	if type(t) ~= "table" then return end
	for k, v in pairs(t) do
		if k == "modules" then
			if type(v) == "table" then ModOn = v end
		elseif Controls[k] then pcall(Controls[k], v)
		else Pending[k] = v end
	end
	if Controls._module_enabled then pcall(Controls._module_enabled, ModOn[tostring(game.PlaceId)] == true) end
end
local function readCfg(name)
	local p = CFG_DIR .. "/" .. name .. ".cfg"
	if not (fsOk and fs.isfile(p)) then return nil end
	local ok, t = pcall(function() return HttpService:JSONDecode(fs.read(p)) end)
	return ok and t or nil
end
local function writeCfg(name) if fsOk then ensureDirs() return pcall(fs.write, CFG_DIR .. "/" .. name .. ".cfg", serialize()) end return false end

-- =====================================================================================
-- features
-- =====================================================================================
local ALLY, OCCLUDED = Color3.fromRGB(25, 255, 25), Color3.fromRGB(140, 140, 140)
local visParams = RaycastParams.new()
visParams.FilterType = Enum.RaycastFilterType.Exclude

local function isVisible(targetChar, fromPos)
	visParams.FilterDescendantsInstances = { LocalPlayer.Character, targetChar }
	local head = targetChar:FindFirstChild("Head") or targetChar:FindFirstChild("HumanoidRootPart")
	if not head then return true end
	return workspace:Raycast(fromPos, head.Position - fromPos, visParams) == nil
end
local function isTeammate(p) return LocalPlayer.Team ~= nil and p.Team == LocalPlayer.Team end

-- ---- ESP --------------------------------------------------------------------------
local EDraw, EHigh = {}, {}
local BONES = { "Head", "UpperSpine", "LeftShoulder", "LeftUpperArm", "LeftLowerArm", "RightShoulder", "RightUpperArm", "RightLowerArm",
	"LeftHip", "LeftUpperLeg", "LeftLowerLeg", "RightHip", "RightUpperLeg", "RightLowerLeg" }
local CUBE_EDGES = { {1,2},{3,4},{5,6},{7,8},{1,3},{2,4},{5,7},{6,8},{1,5},{2,6},{3,7},{4,8} }

local function newLine(th)
	local l = Drawing.new("Line")
	l.Visible = false
	l.Thickness = th
	return l
end
local function createESP(p)
	if p == LocalPlayer or EDraw[p] then return end
	if hasDrawing then
		local d = { box = {}, skel = {} }
		for i = 1, 12 do d.box[i] = newLine(1) end
		for _, n in ipairs(BONES) do d.skel[n] = newLine(1.5) end
		EDraw[p] = d
	else
		EDraw[p] = { box = {}, skel = {} }
	end
	local h = Instance.new("Highlight")
	h.FillTransparency = 0.5 h.OutlineTransparency = 0 h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop h.Enabled = false
	EHigh[p] = h
end
local function removeESP(p)
	local d = EDraw[p]
	if d then
		for _, l in ipairs(d.box) do pcall(function() l:Remove() end) end
		for _, l in pairs(d.skel) do pcall(function() l:Remove() end) end
		EDraw[p] = nil
	end
	if EHigh[p] then EHigh[p]:Destroy() EHigh[p] = nil end
end
local function hideESP(d, h)
	for _, l in ipairs(d.box) do l.Visible = false end
	for _, l in pairs(d.skel) do l.Visible = false end
	if h then h.Enabled = false end
end
local function drawLine(l, a, b, col) l.From = a l.To = b l.Color = col l.Visible = true end
local function vp2(v) local r = Camera:WorldToViewportPoint(v) return Vector2.new(r.X, r.Y), r.Z end

local function updateESP(p)
	local d = EDraw[p]
	if not d then return end
	local h = EHigh[p]
	local c = p.Character
	local root = c and c:FindFirstChild("HumanoidRootPart")
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	if not F.esp_enable or not root or not hum or hum.Health <= 0 then return hideESP(d, h) end
	local _, onScreen = Camera:WorldToViewportPoint(root.Position)
	local dist = (root.Position - Camera.CFrame.Position).Magnitude
	if not onScreen or dist > F.esp_max_dist then return hideESP(d, h) end
	local same = isTeammate(p)
	if F.esp_team and same then return hideESP(d, h) end

	local color = same and ALLY or F.esp_box_color
	if not isVisible(c, Camera.CFrame.Position) then color = OCCLUDED end

	for _, l in ipairs(d.box) do l.Visible = false end
	if F.esp_box and hasDrawing then
		local size, cf = c:GetExtentsSize(), root.CFrame
		if F.esp_box_style == 0 then -- 2D
			local top, tz = vp2((cf * CFrame.new(0, size.Y / 2, 0)).Position)
			local bot, bz = vp2((cf * CFrame.new(0, -size.Y / 2, 0)).Position)
			if tz > 0 and bz > 0 then
				local hh = math.abs(bot.Y - top.Y)
				local y0 = math.min(top.Y, bot.Y)
				local cx = (top.X + bot.X) / 2
				local w = hh * 0.65
				local tl = Vector2.new(cx - w / 2, y0)
				drawLine(d.box[1], tl, tl + Vector2.new(0, hh), color)
				drawLine(d.box[2], tl + Vector2.new(w, 0), tl + Vector2.new(w, hh), color)
				drawLine(d.box[3], tl, tl + Vector2.new(w, 0), color)
				drawLine(d.box[4], tl + Vector2.new(0, hh), tl + Vector2.new(w, hh), color)
			end
		else -- 3D wire cube
			local pts, front = {}, true
			for i = 1, 8 do
				local bx, by, bz = (i - 1) % 2, math.floor((i - 1) / 2) % 2, math.floor((i - 1) / 4)
				local pt, z = vp2((cf * CFrame.new((bx * 2 - 1) * size.X / 2, (by * 2 - 1) * size.Y / 2, (bz * 2 - 1) * size.Z / 2)).Position)
				pts[i] = pt
				if z <= 0 then front = false end
			end
			if front then
				for i, e in ipairs(CUBE_EDGES) do drawLine(d.box[i], pts[e[1]], pts[e[2]], color) end
			end
		end
	end

	if F.esp_skeleton and hasDrawing then
		local upper = c:FindFirstChild("UpperTorso") or c:FindFirstChild("Torso")
		local lower = c:FindFirstChild("LowerTorso") or c:FindFirstChild("Torso")
		local head = c:FindFirstChild("Head")
		local function bone(name, a, b)
			local l = d.skel[name]
			if not l then return end
			if not a or not b then l.Visible = false return end
			local pa, za = vp2(a.Position)
			local pb, zb = vp2(b.Position)
			if za <= 0 or zb <= 0 then l.Visible = false return end
			drawLine(l, pa, pb, F.esp_skel_color)
		end
		local r15 = c:FindFirstChild("UpperTorso") ~= nil
		if r15 then
			local lu, ll, lh = c:FindFirstChild("LeftUpperArm"), c:FindFirstChild("LeftLowerArm"), c:FindFirstChild("LeftHand")
			local ru, rl, rh = c:FindFirstChild("RightUpperArm"), c:FindFirstChild("RightLowerArm"), c:FindFirstChild("RightHand")
			local lth, lsh, lf = c:FindFirstChild("LeftUpperLeg"), c:FindFirstChild("LeftLowerLeg"), c:FindFirstChild("LeftFoot")
			local rth, rsh, rf = c:FindFirstChild("RightUpperLeg"), c:FindFirstChild("RightLowerLeg"), c:FindFirstChild("RightFoot")
			bone("Head", head, upper); bone("UpperSpine", upper, lower)
			bone("LeftShoulder", upper, lu); bone("LeftUpperArm", lu, ll); bone("LeftLowerArm", ll, lh)
			bone("RightShoulder", upper, ru); bone("RightUpperArm", ru, rl); bone("RightLowerArm", rl, rh)
			bone("LeftHip", lower, lth); bone("LeftUpperLeg", lth, lsh); bone("LeftLowerLeg", lsh, lf)
			bone("RightHip", lower, rth); bone("RightUpperLeg", rth, rsh); bone("RightLowerLeg", rsh, rf)
		else
			-- R6 has one part per limb; connect every limb directly to Torso.
			local torso = c:FindFirstChild("Torso") or upper
			local la, ra = c:FindFirstChild("Left Arm"), c:FindFirstChild("Right Arm")
			local ll, rl = c:FindFirstChild("Left Leg"), c:FindFirstChild("Right Leg")
			bone("Head", head, torso); bone("LeftShoulder", torso, la); bone("RightShoulder", torso, ra)
			bone("LeftHip", torso, ll); bone("RightHip", torso, rl)
		end
	else
		for _, l in pairs(d.skel) do l.Visible = false end
	end

	if h then
		if F.esp_highlight then
			h.Parent = c h.FillColor = F.esp_hl_fill h.OutlineColor = F.esp_hl_outline h.Enabled = true
		else h.Enabled = false end
	end
end

for _, p in ipairs(Players:GetPlayers()) do createESP(p) end
track(Players.PlayerAdded:Connect(createESP))
track(Players.PlayerRemoving:Connect(removeESP))
track(RunService.RenderStepped:Connect(function()
	Camera = workspace.CurrentCamera
	if not Camera then return end
	for p in pairs(EDraw) do updateESP(p) end
end))

-- ---- AIM --------------------------------------------------------------------------
local fovCircle
if hasDrawing then
	fovCircle = Drawing.new("Circle")
	fovCircle.Visible = false fovCircle.Thickness = 1 fovCircle.NumSides = 64 fovCircle.Filled = false
end
local function fovCenter()
	if F.fov_style == 0 then return UIS:GetMouseLocation() end -- Mouse
	return Camera.ViewportSize / 2                              -- Center
end
local function aimTargetPart(c)
	if F.aim_part == 1 then return c:FindFirstChild("UpperTorso") or c:FindFirstChild("Torso") end
	return c:FindFirstChild("Head")
end
local function closestTarget()
	local center = fovCenter()
	local best, bestDist
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LocalPlayer and not F.aim_exceptions[p.Name] then
			local c = p.Character
			local part = c and aimTargetPart(c)
			local hum = c and c:FindFirstChildOfClass("Humanoid")
			if part and hum and hum.Health > 0 and not (F.aim_team and isTeammate(p)) and not (F.aim_wall and not isVisible(c, Camera.CFrame.Position)) then
				local pos, on = Camera:WorldToViewportPoint(part.Position)
				if on then
					local dd = (Vector2.new(pos.X, pos.Y) - center).Magnitude
					if dd <= F.fov_size and (not bestDist or dd < bestDist) then best, bestDist = part, dd end
				end
			end
		end
	end
	return best
end

local aimSwitchOn, aimPrev = false, false
local function aimActive() -- Hold / Switch / Always; no key bound = always on
	local d = (not UIS:GetFocusedTextBox()) and bindDown(F.aim_key)
	local active = true
	if F.aim_key ~= "" and F.aim_key_type == 0 then active = d
	elseif F.aim_key ~= "" and F.aim_key_type == 1 then
		if d and not aimPrev then aimSwitchOn = not aimSwitchOn end
		active = aimSwitchOn
	end
	aimPrev = d
	return active
end

RunService:BindToRenderStep("WastflowAim", Enum.RenderPriority.Camera.Value + 1, function()
	Camera = workspace.CurrentCamera
	if not Camera then return end
	local bindActive = aimActive()
	local aimVisible = F.aim_enable and bindActive and not Menu.open
	if fovCircle then
		fovCircle.Visible = F.fov_enable and aimVisible
		if fovCircle.Visible then
			fovCircle.Color = F.fov_color fovCircle.Position = fovCenter() fovCircle.Radius = F.fov_size
		end
	end
	local active = aimVisible
	if not active then return end
	local target = closestTarget()
	if not target then return end
	local alpha = math.clamp(F.aim_smooth, 0.01, 1)
	if F.aim_type == 0 and mouserel then
		local pos = Camera:WorldToViewportPoint(target.Position)
		local delta = (Vector2.new(pos.X, pos.Y) - Camera.ViewportSize / 2) * alpha
		mouserel(delta.X, delta.Y)
	else -- Camera type (also the fallback without mousemoverel)
		Camera.CFrame = Camera.CFrame:Lerp(CFrame.new(Camera.CFrame.Position, target.Position), alpha)
	end
end)

-- ---- ASPECT -----------------------------------------------------------------------
local aLastBase, aLastOut
local function camSame(a, b)
	return (a.Position - b.Position).Magnitude < 1e-5 and (a.LookVector - b.LookVector).Magnitude < 1e-5 and (a.UpVector - b.UpVector).Magnitude < 1e-5
end
RunService:BindToRenderStep("WastflowAspect", Enum.RenderPriority.Camera.Value + 1, function()
	local cam = workspace.CurrentCamera
	if not cam then return end
	if not F.aspect_enable then
		if aLastBase and aLastOut and camSame(cam.CFrame, aLastOut) then cam.CFrame = aLastBase end
		aLastBase, aLastOut = nil, nil
		return
	end
	local base = cam.CFrame
	if aLastOut and camSame(base, aLastOut) then base = aLastBase end
	aLastBase = base
	local x, y = math.clamp(F.aspect_x, 0.1, 1), math.clamp(F.aspect_y, 0.1, 1)
	aLastOut = base * CFrame.new(0, 0, 0, x, 0, 0, 0, y, 0, 0, 0, 1)
	cam.CFrame = aLastOut
end)

-- ---- HITBOX -----------------------------------------------------------------------
local hbModified, hbPlayerData, hbEngineConns, hbRunning = {}, {}, {}, false
local function hbDisconnect(list) for _, c in ipairs(list) do if typeof(c) == "RBXScriptConnection" and c.Connected then c:Disconnect() end end end
local function hbFindLimb(c) return c:FindFirstChild(F.hitbox_part) end
local function hbRestoreLimb(limb)
	local d = hbModified[limb]
	if not d then return end
	hbDisconnect(d.conns)
	if limb.Parent then limb.Size = d.size limb.Transparency = d.transp limb.CanCollide = d.collide end
	hbModified[limb] = nil
end
local function hbApplyLimb(limb)
	if not limb or not limb.Parent or hbModified[limb] then return end
	local sz = Vector3.new(F.hitbox_size, F.hitbox_size, F.hitbox_size)
	local d = { size = limb.Size, transp = limb.Transparency, collide = limb.CanCollide, conns = {} }
	hbModified[limb] = d
	limb.Size = sz limb.Transparency = 1 limb.CanCollide = false
	table.insert(d.conns, limb:GetPropertyChangedSignal("Size"):Connect(function() if hbModified[limb] then limb.Size = sz end end))
	table.insert(d.conns, limb:GetPropertyChangedSignal("Transparency"):Connect(function() if hbModified[limb] then limb.Transparency = 1 end end))
	table.insert(d.conns, limb:GetPropertyChangedSignal("CanCollide"):Connect(function() if hbModified[limb] then limb.CanCollide = false end end))
end
local function hbSetupPlayer(p)
	if p == LocalPlayer or isTeammate(p) or hbPlayerData[p.Name] then return end
	local pd = { conns = {} }
	hbPlayerData[p.Name] = pd
	local function handleChar(c)
		if not c then return end
		local function tryApply()
			if c:FindFirstChildOfClass("ForceField") then
				local ff
				ff = c.ChildRemoved:Connect(function(x) if x:IsA("ForceField") then ff:Disconnect() tryApply() end end)
				table.insert(pd.conns, ff)
				return
			end
			local hum = c:FindFirstChildOfClass("Humanoid")
			if not hum or hum.Health <= 0 then return end
			local limb = hbFindLimb(c)
			if limb then hbApplyLimb(limb) end
			table.insert(pd.conns, c.ChildAdded:Connect(function(x) if x:IsA("BasePart") and x.Name == F.hitbox_part then hbApplyLimb(x) end end))
			table.insert(pd.conns, hum.Died:Connect(function() local l = hbFindLimb(c) if l then hbRestoreLimb(l) end end))
		end
		task.delay(0.15, function() if hbPlayerData[p.Name] then tryApply() end end)
		table.insert(pd.conns, p.CharacterRemoving:Connect(function() local l = hbFindLimb(c) if l then hbRestoreLimb(l) end end))
	end
	table.insert(pd.conns, p.CharacterAdded:Connect(handleChar))
	if p.Character then handleChar(p.Character) end
end
local function hbRemovePlayer(p)
	local pd = hbPlayerData[p.Name]
	if not pd then return end
	hbDisconnect(pd.conns)
	hbPlayerData[p.Name] = nil
	if p.Character then local l = hbFindLimb(p.Character) if l then hbRestoreLimb(l) end end
end
local function hbStart()
	if hbRunning then return end
	hbRunning = true
	for _, p in ipairs(Players:GetPlayers()) do hbSetupPlayer(p) end
	table.insert(hbEngineConns, Players.PlayerAdded:Connect(function(p) if hbRunning then hbSetupPlayer(p) end end))
	table.insert(hbEngineConns, Players.PlayerRemoving:Connect(hbRemovePlayer))
end
local function hbStop()
	if not hbRunning then return end
	hbRunning = false
	hbDisconnect(hbEngineConns) hbEngineConns = {}
	for name, pd in pairs(hbPlayerData) do hbDisconnect(pd.conns) hbPlayerData[name] = nil end
	for limb in pairs(hbModified) do hbRestoreLimb(limb) end
end
local hbToken = 0
local function hbSync() -- debounced: enable / size / part changed
	hbToken += 1
	local my = hbToken
	task.delay(0.15, function()
		if my ~= hbToken then return end
		hbStop()
		if F.hitbox_enable then hbStart() end
	end)
end

-- =====================================================================================
-- module loader (PlaceId -> url)
-- =====================================================================================
local Module = { entry = nil, inst = nil, err = nil, state = "loading" } -- state: loading | none | ready | error
local function loadLoader()
	if not isUrl(CONFIG.LoaderUrl) then
		Module.state, Module.err = "error", "LoaderUrl is not set"
		log("module loader: CONFIG.LoaderUrl is not set")
		return
	end
	local src = httpGet(CONFIG.LoaderUrl)
	if not src then Module.state, Module.err = "error", "loader download failed" return end
	local fn, e = loadstring(src, "=WastflowLoader")
	if not fn then Module.state, Module.err = "error", tostring(e) return end
	local ok, res = pcall(fn)
	if not ok or type(res) ~= "table" then Module.state, Module.err = "error", "loader did not return a table" return end
	local pid = game.PlaceId
	local entry = res[pid] or res[tostring(pid)]
	if not entry then
		for _, v in pairs(res) do
			if type(v) == "table" and (tonumber(v.PlaceId) == pid or tonumber(v.placeId) == pid) then entry = v break end
		end
	end
	if type(entry) == "string" then entry = { Url = entry } end
	if type(entry) == "table" and isUrl(entry.Url or entry.url) then
		entry.Url = entry.Url or entry.url
		Module.entry, Module.state = entry, "ready"
	else
		Module.state = "none"
	end
end

-- =====================================================================================
-- tabs
-- =====================================================================================
-- Info
local tInfo = addTab("Info")
tInfo.Left:Header("Info")
tInfo.Left:Info("Version :", CONFIG.Version)
tInfo.Left:Info("Developed by :", CONFIG.Developer)
tInfo.Left:Separator()
tInfo.Left:Header("Social's")
local function copyLink(name, url)
	tInfo.Left:Button("Copy " .. name .. " link", function()
		if setclipboard then setclipboard(url) log(name .. " link copied") else log(name .. ": " .. url) end
	end)
end
copyLink("Github", CONFIG.Links.Github)
copyLink("Discord", CONFIG.Links.Discord)
tInfo.Right:Header("Changelog")
for _, row in ipairs(CHANGELOG) do tInfo.Right:Info(row[1], row[2]) end

-- Module
local tMod = addTab("Module")
tMod.Left:Header("Game info")
local setModName = tMod.Left:Info("Name :", "-")
tMod.Left:Info("PlaceID :", string.format("%.0f", game.PlaceId))
local setModSup = tMod.Left:Info("Supported :", "Loading...")
tMod.Left:Separator()

local ctx = {
	Players = Players, LocalPlayer = LocalPlayer, RunService = RunService, UserInputService = UIS,
	request = req, Panel = tMod.Right, Flags = F, Track = track, Log = log,
}
local function ensureModule()
	if Module.inst then return true end
	local entry = Module.entry
	if not entry then return false end
	local src = httpGet(entry.Url)
	if not src then Module.err = "module download failed" return false end
	local fn, e = loadstring(src, "=" .. tostring(entry.Name or entry.name or "WastflowModule"))
	if not fn then Module.err = tostring(e) return false end
	local ok, factory = pcall(fn)
	if not ok or type(factory) ~= "function" then Module.err = "module must return function(ctx)" return false end
	local ok2, inst = pcall(factory, ctx)
	if not ok2 or type(inst) ~= "table" then Module.err = tostring(inst) return false end
	Module.inst = inst
	log("module loaded: " .. tostring(entry.Name or entry.name or entry.Url))
	return true
end
tMod.Left:Toggle("Enable", "_module_enabled", function(on)
	ModOn[tostring(game.PlaceId)] = on
	if on then
		if not Module.entry then Controls._module_enabled(false) return end
		if not ensureModule() then
			log("module error: " .. tostring(Module.err))
			setModSup("Error")
			Controls._module_enabled(false)
			return
		end
		if Module.inst.setEnabled then pcall(Module.inst.setEnabled, true) end
	elseif Module.inst and Module.inst.setEnabled then
		pcall(Module.inst.setEnabled, false)
	end
end, false)
tMod.Right:Header("Module")

-- ESP
local tEsp = addTab("ESP")
tEsp.Left:Header("ESP")
tEsp.Left:Toggle("Enable", "esp_enable")
tEsp.Left:Toggle("Skeleton", "esp_skeleton")
tEsp.Left:Toggle("Highlights", "esp_highlight")
tEsp.Left:Toggle("Box", "esp_box")
tEsp.Left:Separator()
tEsp.Left:Toggle("Team check", "esp_team")
tEsp.Right:Header("Customization")
tEsp.Right:Input("Max distance", "esp_max_dist", 0, 100000, 450, nil, true)
tEsp.Right:Color("Skeleton color", "esp_skel_color", F.esp_skel_color)
tEsp.Right:Color("Highlight fill", "esp_hl_fill", F.esp_hl_fill)
tEsp.Right:Color("Highlight outline", "esp_hl_outline", F.esp_hl_outline)
tEsp.Right:Color("Box color", "esp_box_color", F.esp_box_color)
tEsp.Right:Dropdown("Box style", "esp_box_style", { "2D", "3D" })

-- AIM
local tAim = addTab("Aimbot")
tAim.Left:Header("Aimbot")
tAim.Left:Toggle("Enable", "aim_enable")
tAim.Left:Toggle("Team check", "aim_team")
tAim.Left:Toggle("Wall check", "aim_wall")
tAim.Left:Slider("Smooth", "aim_smooth", 0, 1, 2, 0.35)
tAim.Left:Separator()
tAim.Left:Toggle("FOV", "fov_enable")
tAim.Left:Color("FOV color", "fov_color", F.fov_color)
tAim.Left:Input("FOV size", "fov_size", 1, 4000, 120, nil, true)
tAim.Left:Dropdown("FOV style", "fov_style", { "Mouse", "Center" })
tAim.Right:Dropdown("Part to aim", "aim_part", { "Head", "Torso" })
tAim.Right:Dropdown("Type", "aim_type", { "Mouse", "Camera" })
tAim.Right:Separator()
tAim.Right:Keybind("Aimbot keybind", "aim_key")
tAim.Right:Dropdown("Keybind type", "aim_key_type", { "Hold", "Switch", "Always" })
tAim.Right:Label("not binded = always on")
tAim.Right:Separator()
tAim.Right:Header("Players aimbot exceptions")
tAim.Right:PlayerList("aim_exceptions")

-- Utils
local tUtil = addTab("Utils")
tUtil.Left:Header("Hitbox Extender")
tUtil.Left:Toggle("Enable", "hitbox_enable", hbSync)
local ddPart = tUtil.Left:Dropdown("Part", "hitbox_part", { "HumanoidRootPart" }, { byName = true, default = "HumanoidRootPart", onSelect = hbSync })
tUtil.Left:Input("Size", "hitbox_size", 1, 1024, 10, hbSync, true)
tUtil.Right:Header("Aspect Ratio")
tUtil.Right:Toggle("Enable", "aspect_enable")
tUtil.Right:Slider("X", "aspect_x", 0.1, 1, 1, 1)
tUtil.Right:Slider("Y", "aspect_y", 0.1, 1, 1, 1)

local function refreshParts() -- this character's real BaseParts (R15 / R6 / whatever the place uses)
	local names, seen = { "HumanoidRootPart" }, { HumanoidRootPart = true }
	local c = LocalPlayer.Character
	if c then
		for _, p in ipairs(c:GetChildren()) do
			if p:IsA("BasePart") and not seen[p.Name] then seen[p.Name] = true names[#names + 1] = p.Name end
		end
	end
	ddPart:SetOptions(names)
end
track(LocalPlayer.CharacterAdded:Connect(function() task.wait(1) refreshParts() end))
task.spawn(refreshParts)

-- Settings
local tSet = addTab("Settings")
tSet.Left:Header("Configs")
local cfgSel = ""
local ddCfg = tSet.Left:Dropdown("Config", nil, cfgNames(), { byName = true, default = "", onSelect = function(v) cfgSel = v end })
local function refreshCfg() ddCfg:SetOptions(cfgNames()) end
tSet.Left:Button("Load", function()
	local t = cfgSel ~= "" and readCfg(cfgSel)
	if t then applyConfig(t) log("config loaded: " .. cfgSel) else log("config: nothing selected / unreadable") end
end)
tSet.Left:Button("Overwrite", function() if cfgSel ~= "" and writeCfg(cfgSel) then log("config saved: " .. cfgSel) end end)
tSet.Left:Button("Delete", function()
	if cfgSel ~= "" and fsOk then pcall(fs.del, CFG_DIR .. "/" .. cfgSel .. ".cfg") cfgSel = "" ddCfg:Set("") refreshCfg() end
end)
local cfgBox = tSet.Left:TextBox("Name")
tSet.Left:Button("Create", function()
	local n = sanitizeName(cfgBox.Text)
	if n == "" then log("config: name is empty") return end
	if fsOk and fs.isfile(CFG_DIR .. "/" .. n .. ".cfg") then log("config: '" .. n .. "' already exists (use Overwrite)") return end
	if writeCfg(n) then cfgSel = n refreshCfg() ddCfg:Set(n) cfgBox.Text = "" end
end)
tSet.Left:Label(fsOk and ("folder: " .. CONFIG.Folder .. "/configs") or "executor has no filesystem functions")
tSet.Right:Header("UI Settings")
tSet.Right:Keybind("Menu key", "menu_key", function(s)
	writeUiSettings()
	log("menu key saved: " .. bindName(s))
end)
tSet.Right:Separator()
local function unload()
	hbStop()
	UIS.MouseBehavior = savedMouseBehavior
	UIS.MouseIconEnabled = savedMouseIconEnabled
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(function() RunService:UnbindFromRenderStep("WastflowAim") end)
	pcall(function() RunService:UnbindFromRenderStep("WastflowAspect") end)
	if aLastBase and workspace.CurrentCamera then pcall(function() workspace.CurrentCamera.CFrame = aLastBase end) end
	for p in pairs(EDraw) do removeESP(p) end
	if fovCircle then pcall(function() fovCircle:Remove() end) end
	if Module.inst and Module.inst.destroy then pcall(Module.inst.destroy) end
	for _, fn in ipairs(cleanups) do pcall(fn) end
	gui:Destroy()
	genv.WastflowLol = nil
end
tSet.Right:Button("Unload", unload)

-- =====================================================================================
-- input + menu visibility
-- =====================================================================================
local function setMenu(open)
	Menu.open = open
	window.Visible = open
	modalBtn.Modal = open
	if open then
		UIS.MouseBehavior = Enum.MouseBehavior.Default
		UIS.MouseIconEnabled = true
	else
		UIS.MouseBehavior = savedMouseBehavior
		UIS.MouseIconEnabled = savedMouseIconEnabled
	end
end
track(UIS.InputBegan:Connect(function(i, processed)
	if captureFn then
		local s = inputToBind(i)
		if s ~= nil then local f = captureFn captureFn = nil f(s) end
		return
	end
	if processed then return end
	if bindMatches(i, F.menu_key) then setMenu(not Menu.open) return end
end))

genv.WastflowLol = { Unload = unload, Flags = F }
selectTab("Info")
setMenu(true)

-- =====================================================================================
-- bootstrap: icon -> game name & loader -> default config & ui settings
-- =====================================================================================
task.spawn(function()
	loadAssets()
	if Assets.Icon then
		icon.Image = Assets.Icon
		icon.BackgroundTransparency = 1
	end

	local gameName = (game.Name ~= "" and game.Name ~= "Game") and game.Name or "-"
	local okInfo, info = pcall(function() return MarketplaceService:GetProductInfo(game.PlaceId) end)
	if okInfo and type(info) == "table" and type(info.Name) == "string" and #info.Name > 0 then
		gameName = info.Name
	end
	setModName(gameName)

	loadLoader()
	if Module.state == "ready" then
		setModName(Module.entry.Name or Module.entry.name or gameName)
		setModSup("Yes")
	elseif Module.state == "none" then
		setModName(gameName)
		setModSup("No")
	else
		setModName(gameName)
		setModSup("Loader error")
		log("module loader: " .. tostring(Module.err))
	end

	if fsOk then
		ensureDirs()
		local savedUi = readUiSettings()
		local t = readCfg("default")
		if t then applyConfig(t) else writeCfg("default") end
		-- Keep the default ESP/FOV palette aligned with Wastflow accent.
		F.fov_color, F.esp_box_color, F.esp_skel_color = ACCENT, ACCENT, ACCENT
		F.esp_hl_fill, F.esp_hl_outline = ACCENT, ACCENT
		if savedUi and type(savedUi.menu_key) == "string" and Controls.menu_key then
			pcall(Controls.menu_key, savedUi.menu_key)
		end
		refreshCfg()
	end
	log("loaded - " .. CONFIG.Name .. " " .. CONFIG.Version .. ", menu key: " .. bindName(F.menu_key))
end)
