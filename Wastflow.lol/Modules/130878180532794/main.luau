--!nonstrict
--[[ RoChess! v1.0.1 - Wastflow.lol module ]]--
return function(ctx)
	local Players = ctx.Players or game:GetService("Players")
	local RunService = ctx.RunService or game:GetService("RunService")
	local UIS = ctx.UserInputService or game:GetService("UserInputService")
	local TweenService = game:GetService("TweenService")
	local RS = game:GetService("ReplicatedStorage")
	local LocalPlayer = ctx.LocalPlayer or Players.LocalPlayer
	local Panel = assert(ctx.Panel, "Wastflow Panel is required")
	local F = assert(ctx.Flags, "Wastflow Flags are required")
	local Track = ctx.Track or function(c) return c end
	local Log = ctx.Log or print

	-- =================================================================================
	-- CONFIG (build-specific)
	-- =================================================================================
	local CONFIG = {
		Modules = { -- ReplicatedStorage paths
			App = { "ChessClient", "App" },
			QuickChat = { "ChessClient", "QuickChat" },
			Bot = { "Chess", "Bot" },
			Engine = { "Chess", "Engine" },
			Vortex = { "Chess", "VortexBot" },
		},
		Gui = {
			Name = "ChessUI", -- PlayerGui child
			QuickChat = { "Root", "Side", "Panel", "Body", "Game", "QuickChat" },
			Bar = "PlayerBar", -- frames named PlayerBar: Info.NameRow.Name (TextLabel), Avatar.Image (ImageLabel)
		},
		KindKey = { online = "online", bot = "bot", watch = "watch", puzzle = "puzzle", rush = "puzzle" },
		Phrases = { "Good luck!", "Have fun!", "Nice move!", "Oops!", "Thanks!", "Good game!", "Well played!", "Rematch?", "Thumbs up", "Wow", "Phew", "Fire" }, -- Phrase1..12
		MateScore = 29000,
	}
	local MODES = { "Best move", "Attack", "Defense", "Long game", "Human-like" }
	local ARROWS = { "Native arrow", "Line", "Line + tip", "Dashed", "None" }
	local ENDFX = { "None", "Fill", "Outline", "Corners", "Dot", "Ring", "Pulse" }
	local ALIASES = { "Player", "Anonymous", "Guest", "Hidden" }

	-- =================================================================================
	-- startup resolve + validation
	-- =================================================================================
	local M, problems = {}, {}
	for name, path in pairs(CONFIG.Modules) do
		local inst = RS
		for _, n in ipairs(path) do inst = inst and inst:FindFirstChild(n) end
		if not inst then
			problems[#problems + 1] = "missing ReplicatedStorage." .. table.concat(path, ".")
		else
			local ok, m = pcall(require, inst)
			if ok and type(m) == "table" then M[name] = m else problems[#problems + 1] = name .. ": require failed (" .. tostring(m) .. ")" end
		end
	end
	local App, QC, Bot, Engine, Vortex = M.App, M.QuickChat, M.Bot, M.Engine, M.Vortex
	local function need(cond, what) if not cond then problems[#problems + 1] = what end end
	need(App and type(App.session) == "table", "App.session")
	need(App and type(App.board) == "table" and type(App.board.setArrow) == "function", "App.board:setArrow")
	need(App and App.board and type(App.board.sqPos) == "function" and type(App.board.squareAt) == "function", "App.board:sqPos/squareAt")
	need(Bot and type(Bot.analyse) == "function" and type(Bot.buildEngine) == "function", "Bot.analyse/buildEngine")
	need(Bot and type(Bot.Search) == "table" and type(Bot.Search.new) == "function" and type(Bot.Search.rootScores) == "function", "Bot.Search.new/rootScores")
	need(Engine and type(Engine.moveSquares64) == "function" and type(Engine.algToIndex64) == "function" and type(Engine.START_FEN) == "string", "Engine.moveSquares64/algToIndex64/START_FEN")
	need(Vortex and type(Vortex.think) == "function", "VortexBot.think")
	need(QC and type(QC.state) == "function", "QuickChat.state")
	if #problems > 0 then error("RoChess module: build mismatch -> " .. table.concat(problems, "; "), 0) end

	-- =================================================================================
	-- small helpers
	-- =================================================================================
	local running = false
	local token = 0
	local runConns, destroyed = {}, false
	local function run(c) runConns[#runConns + 1] = c pcall(Track, c) return c end
	local function pval(p) return ({ 1, 3, 3, 5, 9, 0 })[math.abs(p)] or 0 end
	local function sgn(x) return x > 0 and 1 or (x < 0 and -1 or 0) end
	local function cheb(a, b) return math.max(math.abs((a - 1) % 8 - (b - 1) % 8), math.abs((a - 1) // 8 - (b - 1) // 8)) end
	local function enumItem(kind, name) local ok, v = pcall(function() return Enum[kind][name] end) return ok and v or nil end
	local function bindDown(s)
		if type(s) ~= "string" or s == "" then return false end
		local kind, name = s:match("^(%w+):(%w+)$")
		if kind == "KeyCode" then local kc = enumItem("KeyCode", name) return kc ~= nil and UIS:IsKeyDown(kc) end
		if kind == "UserInputType" then local ut = enumItem("UserInputType", name) return ut ~= nil and UIS:IsMouseButtonPressed(ut) end
		return false
	end
	local function new(class, props, parent)
		local o = Instance.new(class)
		if o:IsA("GuiObject") then o.BorderSizePixel = 0 end
		for k, v in pairs(props or {}) do o[k] = v end
		if parent then o.Parent = parent end
		return o
	end

	-- =================================================================================
	-- engine helpers (all on private engine instances)
	-- =================================================================================

    local function buildEngine(fen, ucis)
        if type(fen) ~= "string" then
            Log("[RoChess] Invalid FEN: " .. typeof(fen))
            return nil
        end
    
        if type(ucis) ~= "table" then
            Log("[RoChess] Invalid UCIS: " .. typeof(ucis))
            return nil
        end
    
        local ok, eng = pcall(Engine.new, fen)
    
        if not ok or type(eng) ~= "table" then
            Log("[RoChess] Engine.new failed: " .. tostring(eng))
            return nil
        end
    
        for i, uci in ipairs(ucis) do
            if type(uci) ~= "string" then
                Log("[RoChess] Invalid UCI at ply " .. i)
                return nil
            end
    
            local success, move = pcall(eng.moveFromUci, eng, uci)
    
            if not success or not move then
                Log(("[RoChess] Invalid move at ply %d: %s"):format(
                    i, tostring(uci)
                ))
                return nil
            end
    
            local applied, err = pcall(eng.makeMove, eng, move)
    
            if not applied then
                Log("[RoChess] makeMove failed: " .. tostring(err))
                return nil
            end
        end
    
        return eng
    end

	local function moveInfo(eng, m)
		local f, t = Engine.moveSquares64(m)
		local mover = eng.side
		local pc, vic = eng:pieceAt(f), eng:pieceAt(t)
		local capv = pval(vic)
		if vic == 0 and math.abs(pc) == 1 and (f - 1) % 8 ~= (t - 1) % 8 then capv = 1 end -- en passant
		local info = { m = m, from = f, to = t, uci = eng:moveToUci(m), san = eng:moveToSan(m), capv = capv, exposure = 0, check = false, mate = false, draw = false, enemyLeft = 0, kd = 8 }
		eng:makeMove(m)
		pcall(function()
			info.check = eng:inCheck()
			local st = eng:status()
			info.mate = st == "checkmate"
			info.draw = st ~= "ongoing" and st ~= "checkmate"
			local opp, left, ksq = eng.side, 0, nil
			for sq = 1, 64 do
				local p = eng:pieceAt(sq)
				if p ~= 0 and sgn(p) == opp then if math.abs(p) == 6 then ksq = sq else left += 1 end end
			end
			info.enemyLeft = left
			if ksq then info.kd = cheb(t, ksq) end
			if not info.mate and not info.draw then
				local worst = 0
				for _, r in ipairs(eng:legalMoves()) do
					local rf, rt = Engine.moveSquares64(r)
					local v = eng:pieceAt(rt)
					if v ~= 0 then
						local net = pval(v) - (eng:isAttacked(rt, mover) and pval(eng:pieceAt(rf)) or 0)
						if net > worst then worst = net end
					end
				end
				info.exposure = worst * 100
			end
		end)
		eng:undoMove()
		return info
	end
	-- captures the side `moverSide` could make (null move when it is not that side's turn) that win >= minGain pawns
	local function captureList(eng, moverSide, minGain)
		local out, nulled = {}, false
		if eng.side ~= moverSide then
			if eng:inCheck() then return out end
			eng:makeNull() nulled = true
		end
		pcall(function()
			for _, m in ipairs(eng:legalMoves()) do
				local f, t = Engine.moveSquares64(m)
				local vic, pc = eng:pieceAt(t), eng:pieceAt(f)
				local ep = vic == 0 and math.abs(pc) == 1 and (f - 1) % 8 ~= (t - 1) % 8
				if vic ~= 0 or ep then
					local v = ep and 1 or pval(vic)
					eng:makeMove(m)
					local defended = eng:isAttacked(t, -moverSide)
					eng:undoMove()
					local net = v - (defended and pval(pc) or 0)
					if net >= minGain then out[#out + 1] = { from = f, to = t, net = net } end
				end
			end
		end)
		if nulled then pcall(function() eng:undoNull() end) end
		return out
	end

	-- =================================================================================
	-- state
	-- =================================================================================
	local cur = { sig = nil, snap = nil, cands = nil, status = "Idle", evalText = "-", moveText = "-", version = 0, revealAt = nil, waitEnd = nil, threats = nil, free = nil, renderKey = nil }
	local setStatus = function() end

	local function snapshot()
		local s = App.session
		if type(s) ~= "table" or type(s.ucis) ~= "table" then return nil end
		local key = CONFIG.KindKey[s.kind]
		if not key then return nil end
		local n = #s.ucis
		local view = tonumber(s.viewPly) or n
		if view > n or view < 0 then view = n end
		local ok, mine = pcall(s.isMyTurn, s)
		mine = ok and mine == true
		local snap = { s = s, key = key, n = n, view = view, over = s.over == true, myColor = tonumber(s.myColor) or 1, myTurn = mine }
		snap.fen = s.startFen or Engine.START_FEN
		snap.ucis = {}
		for i = 1, view do snap.ucis[i] = s.ucis[i] end
		snap.variant = (type(s.extras) == "table" and next(s.extras) ~= nil) or (type(s.summons) == "table" and next(s.summons) ~= nil)
		local live = view == n or key == "watch"
		snap.analyze = F["rc_on_" .. key] == true and not snap.over and not snap.variant and live and (key == "watch" or mine)
		snap.sig = table.concat({ key, view, n, snap.fen, tostring(mine), tostring(snap.over), tostring(snap.analyze), tostring(F.rc_mode), tostring(F.rc_lines), tostring(F.rc_think), tostring(F.rc_depth), tostring(F.rc_altdepth), tostring(F.rc_window), tostring(F.rc_rating), tostring(F.rc_keep) }, "|")
		return snap
	end

	-- =================================================================================
	-- overlay layers + drawing (all geometry in board fractions => resize/UIScale safe)
	-- =================================================================================
	local Layers = { board = nil }
	local nativeIds = {}
	local function destroyLayers()
		for _, k in ipairs({ "sq", "ar", "mv" }) do if Layers[k] then pcall(function() Layers[k]:Destroy() end) Layers[k] = nil end end
		Layers.board = nil
	end
	local function ensureLayers()
		local b = App.board
		if not (type(b) == "table" and typeof(b.frame) == "Instance" and b.frame.Parent) then return false end
		if Layers.board ~= b or not (Layers.sq and Layers.sq.Parent) or not (Layers.ar and Layers.ar.Parent) or not (Layers.mv and Layers.mv.Parent) then
			destroyLayers()
			Layers.board = b
			local function mk(name, z)
				local f = new("Frame", { Name = name, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = z, Active = false }, b.frame)
				pcall(function() f.Interactable = false end)
				return f
			end
			Layers.sq, Layers.mv, Layers.ar = mk("WF_Squares", 3), mk("WF_Moves", 4), mk("WF_Arrows", 6)
		end
		return true
	end
	local function clearNative()
		local b = App.board
		for id in pairs(nativeIds) do pcall(function() b:setArrow(id, nil) end) end
		table.clear(nativeIds)
	end
	local function sqCenter(sq)
		local p = App.board:sqPos(sq)
		return Vector2.new(p.X.Scale + 1 / 16, p.Y.Scale + 1 / 16)
	end
	local function squareFx(parent, sq, style, color, alpha)
		if style == "None" then return end
		local h = new("Frame", { BackgroundTransparency = 1, Position = App.board:sqPos(sq), Size = UDim2.fromScale(0.125, 0.125), ZIndex = parent.ZIndex }, parent)
		local function circle(size, ring)
			local d = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(size, size), ZIndex = h.ZIndex }, h)
			new("UICorner", { CornerRadius = UDim.new(0.5, 0) }, d)
			if ring then
				d.BackgroundTransparency = 1
				new("UIStroke", { Color = color, Thickness = 3, Transparency = alpha }, d)
			else
				d.BackgroundColor3 = color d.BackgroundTransparency = alpha
			end
		end
		if style == "Fill" or style == "Pulse" then
			h.BackgroundColor3 = color h.BackgroundTransparency = alpha
			if style == "Pulse" then
				TweenService:Create(h, TweenInfo.new(0.75, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true), { BackgroundTransparency = math.clamp(alpha + 0.4, 0, 0.95) }):Play()
			end
		elseif style == "Outline" then
			new("UIStroke", { Color = color, Thickness = 3, Transparency = alpha }, h)
		elseif style == "Corners" then
			for _, c in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } }) do
				for _, horiz in ipairs({ true, false }) do
					new("Frame", { BackgroundColor3 = color, BackgroundTransparency = alpha, AnchorPoint = Vector2.new(c[1], c[2]), Position = UDim2.fromScale(c[1], c[2]), Size = horiz and UDim2.fromScale(0.34, 0.075) or UDim2.fromScale(0.075, 0.34), ZIndex = h.ZIndex }, h)
				end
			end
		elseif style == "Dot" then circle(0.3, false)
		elseif style == "Ring" then circle(0.7, true) end
	end
	local function lineArrow(parent, a, b, color, thick, alpha, style)
		local d = b - a
		if d.Magnitude < 1e-4 then return end
		local u = d.Unit
		local p0 = a + u * 0.03
		local p1 = b - u * (style == "Line + tip" and 0.05 or 0.025)
		local len = (p1 - p0).Magnitude
		if len <= 0.001 then return end
		local ang = math.deg(math.atan2(u.Y, u.X))
		local function bar(from, l)
			local c = from + u * (l / 2)
			new("Frame", { BackgroundColor3 = color, BackgroundTransparency = alpha, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(c.X, c.Y), Size = UDim2.fromScale(l, thick), Rotation = ang, ZIndex = parent.ZIndex }, parent)
		end
		if style == "Dashed" then
			local pos, dash, gap = 0, 0.04, 0.026
			while pos < len do
				bar(p0 + u * pos, math.min(dash, len - pos))
				pos += dash + gap
			end
		else
			bar(p0, len)
		end
		if style == "Line + tip" then
			local c = b - u * 0.035
			new("Frame", { BackgroundColor3 = color, BackgroundTransparency = alpha, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(c.X, c.Y), Size = UDim2.fromScale(0.055, 0.055), Rotation = ang + 45, ZIndex = parent.ZIndex }, parent)
		end
	end
	local function drawArrow(id, from, to, color, alpha)
		local style = ARROWS[(F.rc_arrow_style or 0) + 1] or ARROWS[1]
		if style == "None" then return end
		if style == "Native arrow" then
			nativeIds[id] = true
			pcall(function() App.board:setArrow(id, from, to, color, alpha) end)
		else
			lineArrow(Layers.ar, sqCenter(from), sqCenter(to), color, F.rc_arrow_thick, alpha, style)
		end
	end

	local function render()
		if not ensureLayers() then return end
		Layers.sq:ClearAllChildren() Layers.ar:ClearAllChildren() clearNative()
		if not running then return end
		local revealed = not cur.revealAt or os.clock() >= cur.revealAt
		if F.rc_threats and cur.threats then
			for i, t in ipairs(cur.threats) do if i <= 6 then drawArrow("wf_t" .. i, t.from, t.to, F.rc_threat_color, 0.25) end end
		end
		if F.rc_free and cur.free then
			for i, t in ipairs(cur.free) do if i <= 4 then drawArrow("wf_f" .. i, t.from, t.to, F.rc_free_color, 0.35) end end
		end
		if cur.cands and revealed then
			for i, c in ipairs(cur.cands) do
				if i > math.max(1, F.rc_lines or 1) then break end
				local alpha = math.clamp((F.rc_arrow_alpha or 0.2) + (i - 1) * 0.28, 0, 0.9)
				drawArrow("wf_b" .. i, c.from, c.to, F.rc_arrow_color, alpha)
				if i == 1 then
					squareFx(Layers.sq, c.to, ENDFX[(F.rc_end_style or 1) + 1] or "Fill", F.rc_end_color, F.rc_end_alpha or 0.55)
					if F.rc_from_hl then squareFx(Layers.sq, c.from, "Fill", F.rc_from_color, 0.7) end
				end
			end
		end
	end
	local function styleKey()
		local b = App.board
		return table.concat({ tostring(b and b.flipped), tostring(F.rc_arrow_style), tostring(F.rc_arrow_thick), tostring(F.rc_arrow_color), tostring(F.rc_arrow_alpha), tostring(F.rc_end_style), tostring(F.rc_end_color), tostring(F.rc_end_alpha), tostring(F.rc_from_hl), tostring(F.rc_from_color), tostring(F.rc_lines), tostring(F.rc_threats), tostring(F.rc_threat_color), tostring(F.rc_free), tostring(F.rc_free_color), cur.version, tostring(not cur.revealAt or os.clock() >= cur.revealAt) }, "|")
	end

	-- =================================================================================
	-- HUD + wait notification
	-- =================================================================================
	local gui = new("ScreenGui", { Name = "WastflowRoChess", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 998, IgnoreGuiInset = true })
	if not pcall(function() gui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end) or not gui.Parent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
	local BG, LINE, ACC = Color3.fromRGB(25, 25, 25), Color3.fromRGB(45, 45, 45), Color3.fromRGB(125, 142, 64)
	local hud = new("Frame", { Name = "HUD", Position = UDim2.fromOffset(12, 96), Size = UDim2.fromOffset(250, 84), BackgroundColor3 = BG, Active = true, Visible = false }, gui)
	new("UICorner", { CornerRadius = UDim.new(0, 5) }, hud) new("UIStroke", { Color = LINE }, hud)
	new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingTop = UDim.new(0, 5), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 5) }, hud)
	new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder }, hud)
	local function hudLine(order, color)
		return new("TextLabel", { Size = UDim2.new(1, 0, 0, 18), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 13, TextColor3 = color or Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, LayoutOrder = order, Text = "" }, hud)
	end
	local hTitle, hMove, hEval, hMode = hudLine(1, ACC), hudLine(2), hudLine(3), hudLine(4, Color3.fromRGB(160, 160, 160))
	do
		local dragging, ds, sp = false, nil, nil
		run(hud.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging, ds, sp = true, i.Position, hud.Position end end))
		run(UIS.InputChanged:Connect(function(i) if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then local d = i.Position - ds hud.Position = UDim2.new(sp.X.Scale, sp.X.Offset + d.X, sp.Y.Scale, sp.Y.Offset + d.Y) end end))
		run(UIS.InputEnded:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end end))
	end
	local notice = new("Frame", { Name = "Notice", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 14), Size = UDim2.fromOffset(280, 30), BackgroundColor3 = BG, Visible = false }, gui)
	new("UICorner", { CornerRadius = UDim.new(0, 5) }, notice) new("UIStroke", { Color = ACC, Transparency = 0.2 }, notice)
	local noticeLbl = new("TextLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Font = Enum.Font.Arial, TextSize = 14, TextColor3 = Color3.new(1, 1, 1), Text = "" }, notice)
	local noticeBar = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.new(0, 0, 0, 2), BackgroundColor3 = ACC }, notice)
	local function showNotice(text, frac) notice.Visible = true noticeLbl.Text = text noticeBar.Size = UDim2.new(math.clamp(frac or 0, 0, 1), 0, 0, 2) end
	local function hideNotice() notice.Visible = false end

	-- =================================================================================
	-- analysis
	-- =================================================================================
	local function setResult(tok, cands, status, evalText)
		if tok ~= token then return end
		cur.cands = cands
		cur.status = status or "Ready"
		cur.evalText = evalText or "-"
		cur.moveText = cands and cands[1] and (cands[1].from and (cands[1].uci .. "  (" .. tostring(cands[1].san) .. ")")) or "-"
		cur.version += 1
	end
	local function fmtEval(whiteCp, mate)
		if mate and mate ~= 0 then return ("M%d"):format(mate) end
		return ("%+.2f"):format((whiteCp or 0) / 100)
	end
	local function rankCandidates(mode, list, bestScore)
		local pool, floorScore = {}, bestScore - (F.rc_window or 80)
		if mode == "Long game" then floorScore = math.min(bestScore, 600) - (F.rc_window or 80) end
		for _, c in ipairs(list) do if c.score >= floorScore then pool[#pool + 1] = c end end
		if #pool == 0 then pool[1] = list[1] end
		local keep = F.rc_keep or 0
		local winning = bestScore >= 150
		for _, c in ipairs(pool) do
			local k = math.clamp(c.score, -1500, 1500)
			if c.draw then k -= 2500 end
			if mode == "Attack" then
				k += (c.check and 45 or 0) + c.capv * 55 + math.max(0, 4 - c.kd) * 12 - c.exposure * 0.25 + (c.mate and 5000 or 0)
			elseif mode == "Defense" then
				k += -c.exposure * 1.2 + (c.mate and 5000 or 0)
			elseif mode == "Long game" and winning then
				if c.mate then k += (c.enemyLeft <= keep) and 5000 or -900 end
				k += c.capv * 70 + ((c.capv > 0 and c.exposure == 0) and 40 or 0) - c.exposure * 0.8 - (c.check and 15 or 0)
			else
				k += c.mate and 5000 or 0
			end
			c.key = k
		end
		table.sort(pool, function(a, b) return a.key > b.key end)
		return pool
	end
	local function runAnalysis(snap, tok)
		local function dead() return tok ~= token or not running end
		local fen, ucis = snap.fen, snap.ucis
		local eng = buildEngine(fen, ucis)
		if not eng then return setResult(tok, nil, "Position error") end
		local legal = eng:legalMoves()
		if #legal == 0 then return setResult(tok, nil, "No legal moves") end
		local side = eng.side
		local mode = MODES[(F.rc_mode or 0) + 1] or MODES[1]
		local function candFromUci(uci, score, mate)
			if type(uci) ~= "string" or #uci < 4 then return nil end
			local ok, m = pcall(eng.moveFromUci, eng, uci)
			if not ok or not m then return nil end
			local ok2, info = pcall(moveInfo, eng, m)
			if not ok2 then return nil end
			info.score, info.mate = score or 0, mate
			return info
		end
		if mode == "Human-like" then
			local ok, r = pcall(Vortex.think, fen, table.clone(ucis), { rating = F.rc_rating or 1400 }, {})
			if dead() then return end
			local uci = ok and (type(r) == "string" and r or (type(r) == "table" and r.uci)) or nil
			local c = candFromUci(uci, type(r) == "table" and tonumber(r.score) or 0)
			return setResult(tok, c and { c } or nil, c and ("Human-like ~" .. tostring(F.rc_rating)) or "Engine returned no move", "-")
		end
		local a = Bot.analyse(fen, ucis, F.rc_think or 0.8, F.rc_depth or 10, { cancelled = dead })
		if dead() then return end
		if type(a) ~= "table" or not a.best then return setResult(tok, nil, "No best move") end
		local bestScore = (tonumber(a.score) or 0) * side -- analyse() reports White's point of view
		local mateIn = tonumber(a.mate) and a.mate ~= 0 and math.abs(a.mate) or nil
		local top = candFromUci(a.best, bestScore, mateIn)
		if not top then return setResult(tok, nil, "Bad move from engine") end
		local evalText = fmtEval(tonumber(a.score), tonumber(a.mate))
		local statusTxt = ("Ready d%s"):format(tostring(a.depth))
		local needAlt = mode ~= "Best move" or (F.rc_lines or 1) > 1
		if not needAlt or #legal == 1 then return setResult(tok, { top }, statusTxt, evalText) end
		setResult(tok, { top }, "Refining...", evalText) -- show the engine move while alternatives are scored
		local se = Bot.Search.new(eng)
		se.slice = 0.004
		se.cancelled = dead
		se.deadline = os.clock() + math.max(2.5, (F.rc_think or 0.8) * 4)
		local rs
		for d = 2, F.rc_altdepth or 3 do
			se.stop = false
			local r = se:rootScores(d)
			if dead() then return end
			if r then rs = r else break end
		end
		if not rs then return setResult(tok, { top }, statusTxt .. " (alt timeout)", evalText) end
		table.sort(rs, function(x, y) return x.score > y.score end)
		local list = {}
		for i = 1, math.min(#rs, 14) do
			local m = rs[i].move
			local ok, info = pcall(moveInfo, eng, m)
			if ok then info.score = rs[i].score list[#list + 1] = info end
		end
		if #list == 0 then return setResult(tok, { top }, statusTxt, evalText) end
		local ranked = rankCandidates(mode, list, list[1].score)
		if mode == "Best move" then
			local out = { top }
			for _, c in ipairs(ranked) do if c.uci ~= top.uci then out[#out + 1] = c end end
			return setResult(tok, out, statusTxt, evalText)
		end
		local lead = ranked[1]
		return setResult(tok, ranked, ("%s d%d"):format(mode, F.rc_altdepth or 3), fmtEval(lead.score * side, lead.mate and CONFIG.MateScore and 1 or nil))
	end
	local function humanWait(legalCount, ply, lastCapture)
		local lo, hi = F.rc_wait_min or 1.5, F.rc_wait_max or 7
		if hi < lo then hi = lo end
		if legalCount <= 1 then return lo * 0.5 end
		local t = lo + (hi - lo) * (0.25 + 0.55 * math.clamp(legalCount / 40, 0, 1))
		if ply < 10 then t *= 0.55 end
		if lastCapture then t *= 0.7 end
		t *= 0.8 + 0.45 * math.random()
		return math.clamp(t, lo * 0.5, hi)
	end

	local function onSessionChange(snap, sig)
		token += 1
		cur.sig, cur.snap, cur.cands, cur.threats, cur.free = sig, snap, nil, nil, nil
		cur.revealAt, cur.waitEnd, cur.evalText, cur.moveText = nil, nil, "-", "-"
		cur.version += 1
		hideNotice()
		if not snap then cur.status = "No game" return end
		if snap.over then cur.status = "Game over" return end
		if snap.variant then cur.status = "Variant not supported" return end
		local eng = buildEngine(snap.fen, snap.ucis)
		if eng and snap.key ~= "watch" and (F.rc_threats or F.rc_free) then
			if F.rc_threats then cur.threats = captureList(eng, -snap.myColor, F.rc_threat_min or 2) end
			local eng2 = F.rc_free and buildEngine(snap.fen, snap.ucis)
			if eng2 then cur.free = captureList(eng2, snap.myColor, F.rc_threat_min or 2) end
		end
		if not snap.analyze then
			cur.status = (F["rc_on_" .. snap.key] == true) and (snap.key == "watch" and "Watching" or "Opponent's turn") or "Assistant off for this mode"
			return
		end
		cur.status = "Thinking..."
		if F.rc_wait and snap.key ~= "watch" and eng then
			local last = snap.ucis[#snap.ucis]
			local cap = false
			if last then
				local prev = buildEngine(snap.fen, (function() local t = {} for i = 1, #snap.ucis - 1 do t[i] = snap.ucis[i] end return t end)())
				if prev then cap = prev:pieceAt(Engine.algToIndex64(last:sub(3, 4))) ~= 0 end
			end
			local w = humanWait(#eng:legalMoves(), snap.n, cap)
			cur.waitEnd = os.clock() + w
			if F.rc_wait_reveal then cur.revealAt = cur.waitEnd end
		end
		local tok = token
		task.spawn(function()
			local ok, err = pcall(runAnalysis, snap, tok)
			if not ok and tok == token then cur.status = "Error" Log("RoChess analysis error: " .. tostring(err)) end
		end)
	end

	-- =================================================================================
	-- Alt-hover legal moves
	-- =================================================================================
	local hover = { sq = nil, key = nil, eng = nil, engKey = nil }
	local function clearHover() hover.sq = nil if Layers.mv then Layers.mv:ClearAllChildren() end end
	local function hoverEngine(snap)
		local s = App.session
		if type(s) ~= "table" or type(s.ucis) ~= "table" then return nil end
		local n = #s.ucis
		local view = tonumber(s.viewPly) or n
		if view > n or view < 0 then view = n end
		local key = tostring(s.startFen) .. "|" .. view .. "|" .. n .. "|" .. tostring(s.kind)
		if hover.engKey ~= key then
			local ucis = {}
			for i = 1, view do ucis[i] = s.ucis[i] end
			hover.eng, hover.engKey = buildEngine(s.startFen or Engine.START_FEN, ucis), key
		end
		return hover.eng
	end
	local function hoverTick()
		if not running or not F.rc_moves or not bindDown(F.rc_move_key) or UIS:GetFocusedTextBox() then
			if hover.sq ~= nil then clearHover() end
			return
		end
		local b = App.board
		if not ensureLayers() then return end
		local ok, sq = pcall(b.squareAt, b, UIS:GetMouseLocation())
		if not ok then sq = nil end
		local eng = hoverEngine()
		local key = tostring(sq) .. "|" .. tostring(hover.engKey) .. "|" .. tostring(b.flipped)
		if key == hover.key then return end
		hover.key = key
		Layers.mv:ClearAllChildren()
		hover.sq = sq
		if not (sq and eng) then return end
		local p = eng:pieceAt(sq)
		if p == 0 then return end
		squareFx(Layers.mv, sq, "Fill", F.rc_mv_color, 0.75)
		local nulled = false
		if sgn(p) ~= eng.side then
			if eng:inCheck() then return end
			eng:makeNull() nulled = true
		end
		local seen = {}
		pcall(function()
			for _, m in ipairs(eng:legalMovesFrom64(sq)) do
				local _, t = Engine.moveSquares64(m)
				if not seen[t] then
					seen[t] = true
					local cap = eng:pieceAt(t) ~= 0 or (math.abs(p) == 1 and (sq - 1) % 8 ~= (t - 1) % 8)
					squareFx(Layers.mv, t, cap and "Ring" or "Dot", cap and F.rc_cap_color or F.rc_mv_color, cap and 0.1 or 0.25)
				end
			end
		end)
		if nulled then pcall(function() eng:undoNull() end) end
	end

	-- =================================================================================
	-- Capture Privacy (name + avatar of the PlayerBar frames)
	-- =================================================================================
	local Priv = { bars = {}, applying = false, added = nil, sig = nil }
	local function privAlias(mine) return mine and (ALIASES[(F.rc_priv_alias or 0) + 1] or "Player") or "Opponent" end
	local function isMine(d)
		local id = tostring(d.realImg):match("id=(%d+)")
		if id then return tonumber(id) == LocalPlayer.UserId end
		local t = tostring(d.realText):lower()
		return t == LocalPlayer.DisplayName:lower() or t == LocalPlayer.Name:lower()
	end
	local function privApply(d)
		if not (d.nm and d.nm.Parent) then return end
		local mine = isMine(d)
		local mask = running and ((mine and F.rc_priv_self) or (not mine and F.rc_priv_opp))
		Priv.applying = true
		if mask then
			d.maskedText = privAlias(mine)
			d.nm.Text = d.maskedText
			if d.img then d.maskedImg = true d.img.Image = "" end
		else
			d.maskedText, d.maskedImg = nil, false
			d.nm.Text = d.realText
			if d.img then d.img.Image = d.realImg end
		end
		Priv.applying = false
	end
	local function privHook(bar)
		if Priv.bars[bar] then return end
		local info = bar:FindFirstChild("Info")
		local row = info and info:FindFirstChild("NameRow")
		local nm = row and row:FindFirstChild("Name")
		if not (nm and nm:IsA("TextLabel")) then return end
		local av = bar:FindFirstChild("Avatar")
		local img = av and av:FindFirstChild("Image")
		if img and not img:IsA("ImageLabel") then img = nil end
		local d = { bar = bar, nm = nm, img = img, realText = nm.Text, realImg = img and img.Image or "", conns = {} }
		Priv.bars[bar] = d
		d.conns[#d.conns + 1] = nm:GetPropertyChangedSignal("Text"):Connect(function()
			if Priv.applying or (d.maskedText ~= nil and nm.Text == d.maskedText) then return end
			d.realText = nm.Text
			privApply(d)
		end)
		if img then
			d.conns[#d.conns + 1] = img:GetPropertyChangedSignal("Image"):Connect(function()
				if Priv.applying or (d.maskedImg and img.Image == "") then return end
				d.realImg = img.Image
				privApply(d)
			end)
		end
		d.conns[#d.conns + 1] = bar.AncestryChanged:Connect(function()
			if not bar:IsDescendantOf(game) then for _, c in ipairs(d.conns) do pcall(function() c:Disconnect() end) end Priv.bars[bar] = nil end
		end)
		privApply(d)
	end
	local function privStart()
		local ui = LocalPlayer:FindFirstChild("PlayerGui") and LocalPlayer.PlayerGui:FindFirstChild(CONFIG.Gui.Name)
		if not ui then return end
		for _, x in ipairs(ui:GetDescendants()) do if x.Name == CONFIG.Gui.Bar and x:IsA("Frame") then privHook(x) end end
		if not Priv.added then
			Priv.added = ui.DescendantAdded:Connect(function(x) if x.Name == CONFIG.Gui.Bar and x:IsA("Frame") then task.defer(privHook, x) end end)
			run(Priv.added)
		end
	end
	local function privStop()
		if Priv.added then pcall(function() Priv.added:Disconnect() end) Priv.added = nil end
		for bar, d in pairs(Priv.bars) do
			for _, c in ipairs(d.conns) do pcall(function() c:Disconnect() end) end
			Priv.applying = true
			if d.nm and d.nm.Parent then d.nm.Text = d.realText end
			if d.img and d.img.Parent then d.img.Image = d.realImg end
			Priv.applying = false
		end
		table.clear(Priv.bars)
	end
	local function privSync() for _, d in pairs(Priv.bars) do privApply(d) end end

	-- =================================================================================
	-- Auto reaction (QuickChat; online games only - the game rejects chat elsewhere)
	-- =================================================================================
	local rx = { s = nil, n = 0, last = 0, count = 0, over = false }
	local function pressPhrase(i)
		local ui = LocalPlayer:FindFirstChild("PlayerGui") and LocalPlayer.PlayerGui:FindFirstChild(CONFIG.Gui.Name)
		local node = ui
		for _, n in ipairs(CONFIG.Gui.QuickChat) do node = node and node:FindFirstChild(n) end
		if not node then return false end
		local holder = node:FindFirstChild(i <= 8 and "Phrases" or "Reactions")
		local ph = holder and holder:FindFirstChild("Phrase" .. i)
		local btn = ph and (ph:FindFirstChild("Face") or ph)
		if not (btn and btn:IsA("GuiButton")) then return false end
		local okS, st = pcall(QC.state)
		if okS and type(st) == "table" and st.available == false then return false end
		local fired = 0
		if getconnections then
			for _, sig in ipairs({ "Activated", "MouseButton1Click" }) do
				local ok, conns = pcall(getconnections, btn[sig])
				if ok then for _, c in ipairs(conns) do fired += 1 pcall(function() c:Fire() end) end end
				if fired > 0 then break end
			end
		end
		return fired > 0
	end
	local function react(pool, s)
		if not F.rc_react or rx.count >= 6 or os.clock() - rx.last < (F.rc_react_cd or 12) then return end
		local pick = pool[math.random(#pool)]
		task.delay(1.2 + math.random() * 2.4, function()
			if running and App.session == s and not s.over or pool == rx.endPool then
				if pressPhrase(pick) then rx.last, rx.count = os.clock(), rx.count + 1 end
			end
		end)
	end
	local function reactionTick(snap)
		if not (running and F.rc_react and snap and snap.s.kind == "online") then rx.s = snap and snap.s or nil return end
		local s = snap.s
		if rx.s ~= s then
			rx.s, rx.n, rx.count, rx.over = s, snap.n, 0, false
			if F.rc_react_start and snap.n <= 1 and not snap.over then react({ 1, 2 }, s) end
			return
		end
		if snap.over and not rx.over then
			rx.over = true
			if F.rc_react_end then rx.endPool = { 6, 7, 5 } react(rx.endPool, s) end
			return
		end
		if snap.n > rx.n and F.rc_react_caps and (math.random() * 100) < (F.rc_react_chance or 35) then
			local last = s.ucis[snap.n]
			local ucis = {}
			for i = 1, snap.n - 1 do ucis[i] = s.ucis[i] end
			local prev = last and buildEngine(snap.fen, ucis)
			if prev and prev:pieceAt(Engine.algToIndex64(last:sub(3, 4))) ~= 0 then
				local byMe = prev.side == snap.myColor
				react(byMe and { 10, 12, 9 } or { 4, 11 }, s)
			end
		end
		rx.n = snap.n
	end

	-- =================================================================================
	-- main loop
	-- =================================================================================
	local function updateHud()
		hud.Visible = running and F.rc_hud == true
		if not hud.Visible then return end
		hTitle.Text = "RoChess assist: " .. cur.status
		hMove.Text = "Move: " .. cur.moveText
		hEval.Text = "Eval: " .. cur.evalText
		hMode.Text = "Mode: " .. (MODES[(F.rc_mode or 0) + 1] or "?")
	end
	local lastPrivKey
	local function poll()
		if not running then return end
		local snap = snapshot()
		local sig = snap and snap.sig or "none"
		if sig ~= cur.sig then onSessionChange(snap, sig) end
		-- wait notification / reveal
		if cur.waitEnd and F.rc_wait then
			local remain = cur.waitEnd - os.clock()
			if remain > 0 and F.rc_wait_notice then
				local total = math.max(cur.waitEnd - (cur.waitEnd - remain), 0.001)
				showNotice(("Wait %.1fs before moving"):format(remain), 1 - remain / math.max(total, remain))
			else
				hideNotice()
				cur.waitEnd = nil
			end
		end
		local rk = styleKey()
		if rk ~= cur.renderKey then cur.renderKey = rk render() end
		local pk = tostring(F.rc_priv_self) .. tostring(F.rc_priv_opp) .. tostring(F.rc_priv_alias)
		if pk ~= lastPrivKey then lastPrivKey = pk privSync() end
		reactionTick(snap)
		updateHud()
		setStatus(cur.status)
	end

	local function stopRuntime()
		running = false
		token += 1
		for _, c in ipairs(runConns) do pcall(function() c:Disconnect() end) end
		table.clear(runConns)
		privStop()
		hideNotice() hud.Visible = false
		if Layers.board then pcall(clearNative) end
		destroyLayers()
		cur.sig, cur.cands, cur.renderKey, cur.revealAt, cur.waitEnd = nil, nil, nil, nil, nil
		hover.key, hover.sq, hover.engKey = nil, nil, nil
	end
	local function startRuntime()
		if running then return end
		running = true
		lastPrivKey = nil
		privStart()
		local acc = 0
		run(RunService.Heartbeat:Connect(function(dt)
			acc += dt
			if acc >= 0.1 then acc = 0 local ok, err = pcall(poll) if not ok then Log("RoChess poll error: " .. tostring(err)) end end
			pcall(hoverTick)
		end))
		Log("RoChess module started")
	end

	-- =================================================================================
	-- UI (Wastflow Panel)
	-- =================================================================================
	if F.rc_move_key == nil then F.rc_move_key = "KeyCode:LeftAlt" end
	Panel:Header("RoChess")
	setStatus = Panel:Info("Status :", "Off")
	local assist = Panel:CollapsingHeader("Assistant", true)
	assist:Toggle("Watching live", "rc_on_watch", nil, true)
	assist:Toggle("Bots", "rc_on_bot", nil, true)
	assist:Toggle("Puzzles / Sprint", "rc_on_puzzle", nil, true)
	assist:Toggle("Online games", "rc_on_online", nil, true)
	assist:Dropdown("Help mode", "rc_mode", MODES, { default = 0 })
	assist:Slider("Think time (s)", "rc_think", 0.2, 3, 1, 0.8)
	assist:Slider("Max depth", "rc_depth", 3, 14, 0, 10)
	assist:Slider("Alt. search depth", "rc_altdepth", 2, 4, 0, 3)
	assist:Slider("Risk window (cp)", "rc_window", 0, 300, 0, 80)
	assist:Slider("Human-like rating", "rc_rating", 400, 2400, 0, 1400)
	assist:Slider("Lines shown", "rc_lines", 1, 3, 0, 1)
	assist:Slider("Long game: mate when enemy pieces <=", "rc_keep", 0, 8, 0, 0)
	assist:Toggle("Show HUD", "rc_hud", nil, true)

	local look = Panel:CollapsingHeader("Arrow & highlight", false)
	look:Dropdown("Arrow style", "rc_arrow_style", ARROWS, { default = 1 })
	look:Slider("Line thickness", "rc_arrow_thick", 0.01, 0.06, 3, 0.028)
	look:Slider("Arrow transparency", "rc_arrow_alpha", 0, 0.9, 2, 0.2)
	look:Color("Arrow color", "rc_arrow_color", Color3.fromRGB(120, 230, 130))
	look:Separator()
	look:Dropdown("End square", "rc_end_style", ENDFX, { default = 1 })
	look:Color("End color", "rc_end_color", Color3.fromRGB(120, 230, 130))
	look:Slider("End transparency", "rc_end_alpha", 0, 0.9, 2, 0.55)
	look:Toggle("Mark start square", "rc_from_hl", nil, true)
	look:Color("Start color", "rc_from_color", Color3.fromRGB(255, 210, 80))

	local thr = Panel:CollapsingHeader("Threats", false)
	thr:Toggle("Enemy threats (arrows)", "rc_threats", nil, true)
	thr:Color("Threat color", "rc_threat_color", Color3.fromRGB(255, 80, 80))
	thr:Toggle("My free captures", "rc_free", nil, false)
	thr:Color("Capture color", "rc_free_color", Color3.fromRGB(80, 170, 255))
	thr:Slider("Min material gain", "rc_threat_min", 1, 5, 0, 2)

	local mv = Panel:CollapsingHeader("Move preview", false)
	mv:Toggle("Hold key + hover a piece", "rc_moves", nil, true)
	mv:Keybind("Preview key", "rc_move_key")
	mv:Color("Move color", "rc_mv_color", Color3.fromRGB(90, 160, 255))
	mv:Color("Capture color", "rc_cap_color", Color3.fromRGB(255, 90, 90))

	local hum = Panel:CollapsingHeader("Realistic wait", false)
	hum:Toggle("Enable wait", "rc_wait", nil, true)
	hum:Toggle("Wait notification", "rc_wait_notice", nil, true)
	hum:Toggle("Reveal move after wait", "rc_wait_reveal", nil, true)
	hum:Slider("Min wait (s)", "rc_wait_min", 0.5, 10, 1, 1.5)
	hum:Slider("Max wait (s)", "rc_wait_max", 1, 20, 1, 7)

	local priv = Panel:CollapsingHeader("Capture Privacy", false)
	priv:Toggle("Hide my name + avatar", "rc_priv_self", nil, false)
	priv:Toggle("Hide opponent name + avatar", "rc_priv_opp", nil, false)
	priv:Dropdown("My alias", "rc_priv_alias", ALIASES, { default = 0 })

	local rea = Panel:CollapsingHeader("Auto reaction", false)
	rea:Toggle("Enable (online games)", "rc_react", nil, false)
	rea:Toggle("Greet at start", "rc_react_start", nil, true)
	rea:Toggle("Say GG at end", "rc_react_end", nil, true)
	rea:Toggle("React to captures", "rc_react_caps", nil, true)
	rea:Slider("Capture reaction chance %", "rc_react_chance", 0, 100, 0, 35)
	rea:Slider("Cooldown (s)", "rc_react_cd", 5, 60, 0, 12)

	return {
		setEnabled = function(on)
			if destroyed then return end
			if on then startRuntime() else stopRuntime() setStatus("Off") end
		end,
		destroy = function()
			if destroyed then return end
			destroyed = true
			stopRuntime()
			pcall(function() gui:Destroy() end)
		end,
	}
end
