-- Granny: Multiplayer / Wastflow.lol module (PlaceId 4480809144)
return function(ctx)
    local Players = ctx.Players or game:GetService("Players")
    local Workspace = game:GetService("Workspace")
    local RunService = ctx.RunService or game:GetService("RunService")
    local UIS = ctx.UserInputService or game:GetService("UserInputService")
    local Lighting = game:GetService("Lighting")
    local LocalPlayer = ctx.LocalPlayer or Players.LocalPlayer
    local Panel = assert(ctx.Panel, "Wastflow Panel is required")
    local Track = ctx.Track or function(c) return c end
    local Log = ctx.Log or print
    local S = {Running=false, Enemies=true, Items=true, Ammo=false, Locks=false, Fullbright=false, Speed=false, WalkSpeed=24, Noclip=false, InfJump=false, ThirdPerson=false, AntiTrap=false, ReturnGrab=true, SelectedItem="-"}
    local Conns, Esp = {}, {}
    local Original = {Brightness=Lighting.Brightness, ClockTime=Lighting.ClockTime, FogEnd=Lighting.FogEnd, GlobalShadows=Lighting.GlobalShadows, Ambient=Lighting.Ambient, OutdoorAmbient=Lighting.OutdoorAmbient}
    local function conn(c) Conns[#Conns+1]=c; pcall(Track,c); return c end
    local function alive() return S.Running end
    local function char() return LocalPlayer.Character end
    local function root() local c=char(); return c and c:FindFirstChild("HumanoidRootPart") end
    local function hum() local c=char(); return c and c:FindFirstChildOfClass("Humanoid") end
    local function position(x)
        if not x then return end
        if x:IsA("BasePart") then return x.Position end
        if x:IsA("Model") then local p=x.PrimaryPart or x:FindFirstChild("HumanoidRootPart") or x:FindFirstChild("Head") or x:FindFirstChildWhichIsA("BasePart",true); return p and p.Position end
    end
    local function ignored(x)
        local p=x
        while p and p~=Workspace do local n=p.Name; if n:find("^CutsceneEnd") or n=="GRYIntro" or n=="TeddyIntro" or n:find("Prop$") then return true end; p=p.Parent end
        return false
    end
    local function remove(x) local e=Esp[x]; if e then pcall(function() e.h:Destroy(); e.b:Destroy() end); Esp[x]=nil end end
    local function clear() for x in pairs(Esp) do remove(x) end end
    local function mark(x,text,color,highlight)
        if not x or not x.Parent or Esp[x] then return end
        local m=x:IsA("Model") and x or x:FindFirstAncestorOfClass("Model"); if not m then return end
        local h=Instance.new("Highlight"); h.Adornee=m; h.FillColor=color; h.OutlineColor=color; h.FillTransparency=.55; h.DepthMode=Enum.HighlightDepthMode.AlwaysOnTop; h.Enabled=highlight; h.Parent=m
        local b=Instance.new("BillboardGui"); b.Adornee=m:FindFirstChild("Head") or m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart",true); b.Size=UDim2.fromOffset(180,22); b.StudsOffset=Vector3.new(0,3,0); b.AlwaysOnTop=true; b.Parent=m
        local l=Instance.new("TextLabel"); l.Size=UDim2.fromScale(1,1); l.BackgroundTransparency=1; l.Text=text; l.TextColor3=color; l.TextStrokeTransparency=.4; l.Font=Enum.Font.Arial; l.TextSize=13; l.Parent=b
        Esp[x]={h=h,b=b}
    end
    local function scan()
        local seen={}
        for _,x in ipairs(Workspace:GetDescendants()) do if not ignored(x) and position(x) then local n=x.Name:lower()
            if S.Enemies and (n:find("granny") or n:find("slendrina") or n:find("spider") or n=="crow") then seen[x]=true; mark(x,x.Name,Color3.fromRGB(125,142,64),true)
            elseif S.Locks and (n:find("unlock") or n:find("escape") or n:find("maindoor")) then seen[x]=true; mark(x,x.Name,Color3.fromRGB(125,142,64),true)
            elseif S.Ammo and (n:find("ammo") or n:find("bullet") or n:find("dart")) then seen[x]=true; mark(x,x.Name,Color3.fromRGB(125,142,64),false)
            elseif S.Items and (x:FindFirstChild("Toolname") or x:IsA("Tool")) then seen[x]=true; mark(x,x.Name,Color3.fromRGB(125,142,64),false) end
        end end
        for x in pairs(Esp) do if not seen[x] then remove(x) end end
    end
    local function bright(on)
        if on then Lighting.Brightness=2.5; Lighting.ClockTime=14; Lighting.FogEnd=100000; Lighting.GlobalShadows=false; Lighting.Ambient=Color3.new(1,1,1); Lighting.OutdoorAmbient=Color3.new(1,1,1)
        else for k,v in pairs(Original) do pcall(function() Lighting[k]=v end) end end
    end
    local function tp(test,offset)
        local r=root(); if not r then return end
        for _,x in ipairs(Workspace:GetDescendants()) do if test(x) then local p=position(x); if p then r.CFrame=CFrame.new(p+(offset or Vector3.new(0,3,0))); return end end end
    end
    local function openNearby()
        local r=root(); if not r then return end
        for _,x in ipairs(Workspace:GetDescendants()) do if x.Name=="InteractRemote" and x:IsA("RemoteEvent") and x.Parent and not x.Parent:FindFirstChild("Toolname") then local p=x.Parent:FindFirstChild("InteractAvailable"); local q=position(x.Parent); if p and p.Value and q and (r.Position-q).Magnitude<=25 then pcall(function() x:FireServer(LocalPlayer) end) end end end
    end
    local itemPicker, itemByName = nil, {}
    local function refreshItems()
        itemByName = {}
        local names = {}
        for _,x in ipairs(Workspace:GetDescendants()) do
            local available, toolname = x:FindFirstChild("InteractAvailable"), x:FindFirstChild("Toolname")
            if x.Name=="InteractRemote" and x:IsA("RemoteEvent") and x.Parent and available and available.Value and toolname then
                local name = tostring(toolname.Value)
                if name ~= "" and position(x.Parent) then itemByName[name]=x.Parent; names[#names+1]=name end
            end
        end
        table.sort(names); if #names==0 then names={"-"} end
        if itemPicker then itemPicker:SetOptions(names); itemPicker:Set(names[1]); S.SelectedItem=names[1] end
    end
    local function selectedItem() local item=itemByName[S.SelectedItem]; return item and item.Parent and item or nil end
    local function tpSelectedItem()
        local r,item=root(),selectedItem(); local p=item and position(item); if r and p then r.CFrame=CFrame.new(p+Vector3.new(0,2,0)) end
    end
    local function grabSelectedItem()
        local r,item=root(),selectedItem(); if not r or not item then return end
        local remote=item:FindFirstChild("InteractRemote"); local p=position(item); if not remote or not p then return end
        local saved=r.CFrame; r.CFrame=CFrame.new(p+Vector3.new(0,2,0)); pcall(function() remote:FireServer(LocalPlayer) end)
        if S.ReturnGrab then task.delay(.15,function() if r.Parent then r.CFrame=saved end end) end
    end
    local visuals = Panel:CollapsingHeader("ESP & Visuals", true)
    visuals:Toggle("Enemies ESP","granny_enemies",function(v) S.Enemies=v end,S.Enemies); visuals:Toggle("Items ESP","granny_items",function(v) S.Items=v end,S.Items); visuals:Toggle("Ammo ESP","granny_ammo",function(v) S.Ammo=v end,S.Ammo); visuals:Toggle("Locks & escapes ESP","granny_locks",function(v) S.Locks=v end,S.Locks)
    visuals:Toggle("Fullbright & clear vision","granny_fullbright",function(v) S.Fullbright=v; if S.Running then bright(v) end end,S.Fullbright)
    local player = Panel:CollapsingHeader("Player", true)
    player:Toggle("Custom WalkSpeed","granny_speed",function(v) S.Speed=v end,S.Speed); player:Slider("WalkSpeed","granny_walkspeed",10,60,0,S.WalkSpeed,function(v) S.WalkSpeed=v end); player:Toggle("Noclip","granny_noclip",function(v) S.Noclip=v end,S.Noclip); player:Toggle("Infinite jump","granny_infinite_jump",function(v) S.InfJump=v end,S.InfJump); player:Toggle("Third-person camera","granny_thirdperson",function(v) S.ThirdPerson=v end,S.ThirdPerson); player:Toggle("Anti-trap / anti-jumpscare","granny_antitrap",function(v) S.AntiTrap=v end,S.AntiTrap)
    local actions = Panel:CollapsingHeader("Actions", true); actions:Button("Open nearby doors & drawers",openNearby); actions:Button("Refresh ESP now",scan)
    local items = Panel:CollapsingHeader("Items", true); itemPicker=items:Dropdown("Item","granny_selected_item",{"-"},{byName=true,onSelect=function(v) S.SelectedItem=v end}); items:Button("Refresh items",refreshItems); items:Button("TP to selected item",tpSelectedItem); items:Button("Grab selected item",grabSelectedItem)
    local teleports = Panel:CollapsingHeader("Teleports", true); teleports:Button("TP to main escape door",function() tp(function(x) return x.Name=="MainDoor" or x.Name=="UnlockFDR" end,Vector3.new(0,2,-4)) end); teleports:Button("TP to car escape",function() tp(function(x) return x.Name=="CarEscape" or x.Name=="UnlockEPC" end) end); teleports:Button("TP to sewer hatch",function() tp(function(x) return x.Name=="UnlockSWK" end) end); teleports:Button("TP to safe",function() tp(function(x) return x.Name=="UnlockSFK" end) end); teleports:Button("TP to weapon cabinet",function() tp(function(x) return x.Name=="UnlockWPK" end) end); teleports:Label("Granny controls use collapsible Wastflow sections.")
    conn(UIS.JumpRequest:Connect(function() if alive() and S.InfJump then local h=hum(); if h then h:ChangeState(Enum.HumanoidStateType.Jumping) end end end))
    conn(RunService.Stepped:Connect(function() if alive() and S.Noclip then local c=char(); if c then for _,p in ipairs(c:GetDescendants()) do if p:IsA("BasePart") then p.CanCollide=false end end end end end))
    conn(RunService.Heartbeat:Connect(function() if not alive() then return end; local h=hum(); if S.Speed and h then h.WalkSpeed=S.WalkSpeed end; if S.ThirdPerson then LocalPlayer.CameraMode=Enum.CameraMode.Classic; LocalPlayer.CameraMaxZoomDistance=40 end; if S.AntiTrap and h and h.WalkSpeed==0 and not S.Speed then h.WalkSpeed=10 end; if S.Fullbright and Lighting.Brightness~=2.5 then bright(true) end end))
    local scanToken=0
    local function startScan()
        scanToken+=1; local token=scanToken
        task.spawn(function() while alive() and token==scanToken do pcall(scan); task.wait(.5) end end)
    end
    local function stopRuntime()
        for _,c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
        table.clear(Conns)
    end
    local function cleanup()
        if not S.Running and #Conns == 0 then return end
        S.Running=false; stopRuntime(); clear(); if S.Fullbright then bright(false) end
    end
    local function setEnabled(on)
        if on then
            S.Running=true; if S.Fullbright then bright(true) end; refreshItems(); startScan()
        else
            S.Running=false; clear(); if S.Fullbright then bright(false) end
        end
        Log("Granny module "..(on and "enabled" or "disabled"))
    end
    return {setEnabled=setEnabled,destroy=cleanup}
end
