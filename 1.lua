-- ============================================================
-- 1.lua (Fixed - Re-Entry Support + Gyro.log + Fire State Menu)
-- ============================================================
local M = {}

local CONST = {
    LOG_PATH = "/storage/emulated/0/Android/data/com.tencent.ig/files/ZENKO/ulog.c",
    LOG_ENABLE_FILE = "/storage/emulated/0/Android/data/com.tencent.ig/files/ZENKO/true",
    GUN_MASTER_SLOT = 7,
    DEFAULT_FOV = 90,
    MIN_FOV = 80,
    MAX_FOV = 140,
    MAGIC_SCALE_DEFAULT = 100
}

function M.WriteLog(text)
    local flag = io.open(CONST.LOG_ENABLE_FILE, "rb")
    if not flag then return end
    flag:close()
    pcall(function()
        local f = io.open(CONST.LOG_PATH, "a+")
        if f then
            f:write("[" .. os.date("%Y-%m-%d %H:%M:%S") .. "] [MOD] " .. tostring(text) .. "\n")
            f:flush(); f:close()
        end
    end)
end

function M.GetLocalChar()
    local ok, GD = pcall(require, "GameLua.GameCore.Data.GameplayData")
    if not ok or not GD then return nil end
    local char
    pcall(function() char = GD.GetPlayerCharacter() end)
    if char and slua.isValid(char) then return char end
    return nil
end

-- ============================================================
-- SKIN LOADER
-- ============================================================
M.SkinData = {}
M.VehicleSkinList = {}

function M.LoadSkinData()
    local ScriptHelperClient = import("ScriptHelperClient")
    local data = ScriptHelperClient.LoadFileToArray("ZENKO/SkinData.dat")
    if not data or #data == 0 then M.WriteLog("[SkinLoader] Gagal load SkinData.dat"); return false end
    local skinData = slua.LuaArchiverDecode(LuaStateWrapper, data)
    if type(skinData) ~= "table" then M.WriteLog("[SkinLoader] Decode gagal"); return false end
    M.SkinData = skinData
    return true
end

function M.LoadVehicleSkins()
    local ScriptHelperClient = import("ScriptHelperClient")
    local data = ScriptHelperClient.LoadFileToArray("ZENKO/VehicleSkinMap.dat")
    if not data or #data == 0 then M.WriteLog("[VehicleSkin] Gagal load VehicleSkinMap.dat"); return false end
    local vehicleSkinList = slua.LuaArchiverDecode(LuaStateWrapper, data)
    if type(vehicleSkinList) ~= "table" then M.WriteLog("[VehicleSkin] Decode gagal"); return false end
    M.VehicleSkinList = vehicleSkinList
    return true
end

function M.CountSkins()
    local count = 0
    for _ in pairs(M.SkinData) do count = count + 1 end
    local staticWeapons = M.WEAPON_RES_IDS and #M.WEAPON_RES_IDS or 0
    if count < staticWeapons then count = staticWeapons end
    return count
end

-- ============================================================
-- OUTFIT DATA DARI SkinData.dat
-- ============================================================
-- Klasifikasi utama lewat CDataTable Item (ItemSubType/WardrobeTab), sama seperti 1.lua.
-- Fallback pola ID: Suit 14xxxxxxx (7-9 digit), Bag 150100xxxx, Helmet 150200xxxx.
M.OUTFIT_SUB = 403
M.BAG_SUBS = { [501] = true, [504] = true }
M.HELMET_SUBS = { [502] = true, [505] = true }
M.TAB_CLOTHES = 3

function M.ClassifyOutfitRes(resID)
    local CDT = (M.CDataTable and M.CDataTable()) or _G.CDataTable
    if CDT and CDT.GetTableData then
        local ok, c = pcall(CDT.GetTableData, "Item", resID)
        if ok and type(c) == "table" then
            local st = tonumber(c.ItemSubType or c.itemSubType)
            if st then
                if st == M.OUTFIT_SUB then
                    local tab = tonumber(c.WardrobeTab) or 0
                    -- TAB_CLOTHES = baju terpisah (pants/shoes/tshirt), bukan suit penuh
                    if tab ~= M.TAB_CLOTHES then return "suit" end
                    return nil
                  elseif M.BAG_SUBS[st] then
                    return "bag"
                  elseif M.HELMET_SUBS[st] then
                    return "helmet"
                end
            end
        end
    end
    local s = tostring(resID)
    if s:match("^14%d+$") then return "suit"
      elseif s:match("^150100%d+$") then return "bag"
      elseif s:match("^150200%d+$") then return "helmet" end
    return nil
end

function M.BuildOutfitLists()
    local suits, bags, helmets = {}, {}, {}
    for skinId, _ in pairs(M.SkinData) do
        local id = tonumber(skinId)
        if id then
            local kind = M.ClassifyOutfitRes(id)
            if kind == "suit" then suits[#suits + 1] = id
              elseif kind == "bag" then bags[#bags + 1] = id
              elseif kind == "helmet" then helmets[#helmets + 1] = id end
        end
    end
    if #suits == 0 and #bags == 0 and #helmets == 0 then return false end
    table.sort(suits); table.sort(bags); table.sort(helmets)
    if #suits > 0 then _G.OutfitList = suits end
    if #bags > 0 then _G.BagList = bags end
    if #helmets > 0 then _G.HelmetList = helmets end
    _G.OutfitMap = _G.OutfitMap or {}
    _G.OutfitList = _G.OutfitList or {}
    _G.BagList = _G.BagList or {}
    _G.HelmetList = _G.HelmetList or {}
    _G.OutfitMap.Suit = _G.OutfitList[1]
    _G.OutfitMap.Bag = _G.BagList[1]
    _G.OutfitMap.Helmet = _G.HelmetList[1]
    if M.DEPOT then
        M.DEPOT.itemList = nil
        M.DEPOT.insIdCache = nil
        M.DEPOT.cfgCache = nil
    end
    M.WriteLog(string.format("[OutfitData] suit=%d bag=%d helmet=%d (dari SkinData.dat)",
    #_G.OutfitList, #_G.BagList, #_G.HelmetList))
    return true
end

-- ============================================================
-- DEPOT INJECTION (port dari 1.lua / AddOutfit)
-- Tujuan: item dari SkinData.dat masuk ke entity depot wardrobe,
-- muncul di inventory, dan bisa dipakai di lobby + sambenh.
-- ============================================================
M.DEPOT = {
    INS_BASE = 2000000000,
    PKG_SLOT = 3,
    MELEE_ID = 108,
    HAT_SUB = 401, MASK_SUB = 402, OUTFIT_SUB = 403, PANTS_SUB = 404,
    SHOES_SUB = 405, GLASS_SUB = 407, GLIDER_SUB = 415, GLOVES_SUB = 452,
    PARACHUTE_SUB = 701,
    TAB_SUIT = 10, TAB_CLOTHES = 3,
    HALL_THEME_TYPE = 202,
    insToRes = {}, resToIns = {}, byWeapon = {}, queued = {},
    installed = false,
    rows = {}, -- insID -> row hasil inject (fallback lookup kalau entity beda objek)
    hookDone = {},
    worn = {}, -- resID per slot outfit yang benar-benar dipakai user
    wornWeapon = nil, -- { wid = weaponID, res = resID, ins = insID }
    wornVehicle = nil, -- { sub = subType, res = resID, ins = insID }
}

-- Chassis light kendaraan: bukan skin body, jangan diperlakukan sebagai skin kendaraan.
M.CHASSIS_LIGHT_SUB = 7302
M.CHASSIS_LIGHT_IDS = { [7302001] = true, [7302002] = true }
M.SkinLoadedCache = {}
local D = M.DEPOT

D.HAT_SUBS = { [401] = true }
D.FACE_SUBS = { [402] = true, [407] = true }
D.BAG_SUBS = { [501] = true, [504] = true }
D.HELMET_SUBS = { [502] = true, [505] = true }
D.BODY_SUBS = { [404] = true, [405] = true, [501] = true, [504] = true, [502] = true, [505] = true }
D.GLIDER_SUBS = { [413] = true, [414] = true, [415] = true }
D.GUN_SUB = { [101] = true, [102] = true, [103] = true, [104] = true, [105] = true, [106] = true, [107] = true }

D.CUST_SLOT = {
    HatEquipemtSlot = 3, FaceEquipemtSlot = 4, ClothesEquipemtSlot = 5,
    PantsEquipemtSlot = 6, ShoesEquipemtSlot = 7, BackpackEquipemtSlot = 8,
    HelmetEquipemtSlot = 9, ParachuteEquipemtSlot = 11, GlassEquipemtSlot = 12,
    GlideEquipemtSlot = 15, HandEffectEquipemtSlot = 16,
}

local function DepDataCenter()
    local ok, dc = pcall(require, "client.slua.logic.wardrobe.logic_wardrobe_data_center")
    if not ok or not dc then return nil end
    local ok2, e = pcall(dc.GetWardrobeData)
    return ok2 and e or nil
end

function M.GetDepotEntity()
    local e = DepDataCenter()
    if e and e.bInit then return e end
    return nil
end

-- CDataTable: global dulu, fallback require
local _cdt
function M.CDataTable()
    if _cdt then return _cdt end
    if _G.CDataTable and _G.CDataTable.GetTableData then _cdt = _G.CDataTable; return _cdt end
    local ok, m = pcall(require, "client.slua.config.ClientConfig.data_mgr")
    if ok and m and m.GetTableData then _cdt = m end
    return _cdt
end

function M.ItemCfg(resID)
    resID = tonumber(resID)
    if not resID then return nil end
    D.cfgCache = D.cfgCache or {}
    local hit = D.cfgCache[resID]
    if hit then return hit end
    local CDT = M.CDataTable()
    if not CDT or not CDT.GetTableData then return nil end
    local ok, c = pcall(CDT.GetTableData, "Item", resID)
    if ok and type(c) == "table" then
        D.cfgCache[resID] = c
        return c
    end
    -- JANGAN cache negatif: config Item bisa belum ter-load saat init,
    -- dan 1.lua juga tak pernah cache. Cache negatif bikin item selamanya
    -- dianggap tanpa subtype -> salah rute equip.
    return nil
end

-- Subtype fallback dari pola ID (sama seperti ClassifyOutfitRes / 1.lua)
local function PatternSubType(resID)
    local s = tostring(tonumber(resID) or 0)
    if s:match("^14%d+$") then return M.DEPOT.OUTFIT_SUB end
    if s:match("^150100%d+$") then return 501 end
    if s:match("^150200%d+$") then return 502 end
    return nil
end

function M.ItemSubType(resID)
    local c = M.ItemCfg(resID)
    local st = c and tonumber(c.ItemSubType or c.itemSubType) or nil
    if st then return st end
    return PatternSubType(resID)
end

function M.WardrobeTabOf(resID)
    local c = M.ItemCfg(resID)
    local tab = c and tonumber(c.WardrobeTab) or nil
    if tab then return tab end
    -- Sama seperti 1.lua: tab 0 dianggap bukan tshirt (bukan TAB_CLOTHES).
    return 0
end

function M.IsSuitRes(resID)
    if M.ItemSubType(resID) ~= D.OUTFIT_SUB then return false end
    return M.WardrobeTabOf(resID) ~= D.TAB_CLOTHES
end

function M.IsTshirtRes(resID)
    return M.ItemSubType(resID) == D.OUTFIT_SUB and M.WardrobeTabOf(resID) == D.TAB_CLOTHES
end

-- Hall theme (ItemType 202) - dipakai filter page PARACHUTE (mainTab 5), sama seperti 1.lua
function M.IsHallThemeRes(resID)
    local c = M.ItemCfg(tonumber(resID))
    if not c then return false end
    local t = c.ItemType or c.itemType
    return tonumber(t) == D.HALL_THEME_TYPE
end

function M.WeaponIdFromSkin(resID)
    local CDT = M.CDataTable()
    if CDT and CDT.GetTableData then
        local ok, m = pcall(CDT.GetTableData, "WeaponSkinMapping", resID)
        if ok and type(m) == "table" then
            local wid = tonumber(m.WeaponID or m.WeaponId)
            if wid and wid > 0 then return wid end
        end
    end
    -- Fallback: WeaponSkinMapping tidak ada / kosong (mis. SkinData hanya dari .dat).
    -- Rumus "10" .. digit 4..7 resID, tervalidasi 251/251.
    if M.DetermineWeaponBaseId then return M.DetermineWeaponBaseId(resID) end
    return nil
end

function M.IsWeaponSkinRes(resID)
    local st = M.ItemSubType(resID)
    return (st and D.GUN_SUB[st]) or st == D.MELEE_ID or false
end

-- ---------- vehicle skin ----------
function M.IsChassisLightId(resID)
    return M.CHASSIS_LIGHT_IDS[tonumber(resID) or 0] == true
end

-- Parity 1.lua F.isVehicleRes: subType 900..6999, bukan chassis light.
function M.VehicleSubType(resID)
    local st = M.ItemSubType(resID)
    return st and tonumber(st) or nil
end

function M.IsVehicleRes(resID)
    resID = tonumber(resID)
    if not resID or M.IsChassisLightId(resID) then return false end
    local st = M.VehicleSubType(resID)
    return st ~= nil and st >= 900 and st < 7000 and st ~= M.CHASSIS_LIGHT_SUB
end

function M.IsVehicleSkinRes(resID)
    return M.IsVehicleRes(resID)
end

-- Semua resID kendaraan dari VehicleSkinMap.dat (map vehicleId -> list skinId)
function M.BuildVehicleSkinResList()
    local out, seen = {}, {}
    for _, skins in pairs(M.VehicleSkinList or {}) do
        if type(skins) == "table" then
            for _, id in pairs(skins) do
                id = tonumber(id)
                if id and id > 0 and not seen[id] then
                    seen[id] = true
                    out[#out + 1] = id
                end
            end
        end
    end
    table.sort(out)
    return out
end

-- Sub-cek: apakah resID vehicle skin dari map yang di-inject (bukan item lain)
function M.IsInjectedVehicleSkin(resID)
    return M.IsInjectedRes(resID) and M.IsVehicleRes(resID)
end

function M.IsInjectedRes(resID)
    return D.resToIns[tonumber(resID) or 0] ~= nil
end

function M.IsInjectedIns(insID)
    return D.insToRes[tonumber(insID) or 0] ~= nil
end

function M.InsForRes(resID)
    return D.resToIns[tonumber(resID) or 0]
end

function M.DepotLater(sec, fn)
    if _G.SetTimer then
        if pcall(_G.SetTimer, sec, fn) then return end
    end
    local ok, tk = pcall(require, "common.time_ticker")
    if ok and tk and tk.AddTimer then pcall(tk.AddTimer, sec, fn) end
end

-- ---------- inject ----------
function M.DepotFirstInsForRes(entity, resID)
    local arr = entity and entity.ResIDToIndexArrayMap and entity.ResIDToIndexArrayMap[resID]
    if not arr then return nil end
    for _, idx in pairs(arr) do
        local d = entity._data and entity._data[idx]
        if d and (tonumber(d.count) or 0) > 0 then
            return tonumber(d.instid or d.insID)
        end
    end
    return nil
end

function M.EnsureDepotItemValid(insID)
    insID = tonumber(insID)
    if not insID then return end
    local function scrub(d)
        if type(d) ~= "table" then return end
        d.expire_ts = 0
        d.expireTS = 0
        d.expireTs = 0
        d.expire_time = 0
        d.expireTime = 0
        d.expiredDate = 0
        d.expired_at = 0
        if d.valid_hours ~= nil then d.valid_hours = 0 end
        if d.validHours ~= nil then d.validHours = 0 end
        if d.count ~= nil and (tonumber(d.count) or 0) <= 0 then d.count = 1 end
    end
    pcall(function()
        local e = DepDataCenter()
        if e and e.GetDataByInsID then scrub(e:GetDataByInsID(insID)) end
        local wd = require("client.slua.logic.wardrobe.wardrobe_data")
        scrub(wd:GetHallDepotItemDataByInsID(insID))
        if wd.GetValidHallDepotItemDataByInsID then
            scrub(wd:GetValidHallDepotItemDataByInsID(insID))
        end
    end)
end

function M.DepotInjectOne(entity, resID, insID)
    resID, insID = tonumber(resID), tonumber(insID)
    if not resID or not insID then return false end
    local owned = M.DepotFirstInsForRes(entity, resID)
    if owned then
        M.EnsureDepotItemValid(owned)
        D.resToIns[resID] = owned
        D.insToRes[owned] = resID
        return true
    end
    -- Field expire harus lengkap: UI baca banyak nama (expire_ts/expireTS/expire_time/expiredDate).
    -- Kalau salah satu tertinggal non-nol, tooltip menampilkan "Expired".
    local row = {
        instid = insID, insID = insID,
        res_id = resID, resID = resID,
        count = 1, lock_cnt = 0, isnew = 0,
        valid_hours = 0, validHours = 0,
        expire_ts = 0, expireTS = 0, expireTs = 0,
        expire_time = 0, expireTime = 0, expiredDate = 0,
        color = 0, pattern = 0, bLock = false, bNew = false,
    }
    local ok = pcall(function() entity:AddData(row) end)
    if not ok then return false end
    D.rows[insID] = row
    pcall(function()
        local CDT = _G.CDataTable
        if entity.LoadConfigForData and CDT and CDT.GetTableData then
            local idx = entity._DataCount
            if idx and entity._data and entity._data[idx] then
                entity:LoadConfigForData(entity._data[idx], CDT.GetTableData)
            end
        end
    end)
    -- AddData di client kadang tidak mengisi index map (dipakai UI untuk list + lookup).
    -- Kalau map tidak diisi, item ada di _data tapi tak pernah tampil di wardrobe.
    pcall(function()
        local idx
        local dc = entity._DataCount
        if dc and entity._data and entity._data[dc] then
            local d = entity._data[dc]
            if tonumber(d.instid or d.insID) == insID then idx = dc end
        end
        if not idx and entity._data then
            for i = #entity._data, 1, -1 do
                local d = entity._data[i]
                if d and tonumber(d.instid or d.insID) == insID then idx = i break end
            end
        end
        if not idx then return end
        entity._DataCount = math.max(tonumber(entity._DataCount) or 0, idx)
        entity.ResIDToIndexArrayMap = entity.ResIDToIndexArrayMap or {}
        local arr = entity.ResIDToIndexArrayMap[resID]
        if not arr then arr = {} entity.ResIDToIndexArrayMap[resID] = arr end
        local has = false
        for _, v in pairs(arr) do if tonumber(v) == idx then has = true break end end
        if not has then arr[#arr + 1] = idx end
        entity.InsIDToIndexMap = entity.InsIDToIndexMap or {}
        entity.InsIDToIndexMap[insID] = idx
        if entity.IndexToInsIDMap then entity.IndexToInsIDMap[idx] = insID end
    end)
    D.insToRes[insID] = resID
    D.resToIns[resID] = insID
    return true
end

function M.DepotInjectArmory(resID, insID)
    local wid = M.WeaponIdFromSkin(resID)
    if not wid then return end
    pcall(function()
        local Arm = require("client.logic.armory.logic_armory")
        Arm.rsp_list = Arm.rsp_list or { skin_list = {}, install_list = {} }
        Arm.rsp_list.skin_list = Arm.rsp_list.skin_list or {}
        Arm.rsp_list.install_list = Arm.rsp_list.install_list or {}
        if not Arm.rsp_list.skin_list[wid] then Arm.rsp_list.skin_list[wid] = {} end
        Arm.rsp_list.skin_list[wid][resID] = { is_open = 1 }
        Arm.WardrobeInsList = Arm.WardrobeInsList or {}
        Arm.WardrobeInsList[resID] = insID
    end)
end

-- Daftar resID yang di-inject: outfit/bag/helmet dari SkinData.dat + weapon skin
-- Urutan HARUS stabil -> insID = INS_BASE + posisi index tidak berubah antar panggilan.
function M.BuildDepotItemList()
    if D.itemList then return D.itemList end
    local list, seen = {}, {}
    local function push(id)
        id = tonumber(id)
        if not id or seen[id] then return end
        seen[id] = true
        list[#list + 1] = id
    end
    local function sortedPush(t)
        local arr = {}
        for _, id in ipairs(t or {}) do arr[#arr + 1] = tonumber(id) end
        table.sort(arr)
        for _, id in ipairs(arr) do push(id) end
    end
    sortedPush(_G.OutfitList)
    sortedPush(_G.BagList)
    sortedPush(_G.HelmetList)
    -- Weapon skin: daftar statis 251 resID (1.lua) digabung dengan yang ada di
    -- SkinData.dat. Tanpa daftar statis, weapon yang tidak ada di .dat tidak
    -- pernah ter-inject ke depot.
    local weapons, wseen = {}, {}
    local function pushWeapon(id)
        id = tonumber(id)
        if id and id > 0 and not wseen[id] and M.DetermineWeaponBaseId(id) then
            wseen[id] = true
            weapons[#weapons + 1] = id
        end
    end
    for _, id in ipairs(M.WEAPON_RES_IDS or {}) do pushWeapon(id) end
    for skinId, _ in pairs(M.SkinData or {}) do
        local id = tonumber(skinId)
        if id and M.IsWeaponSkinRes(id) then pushWeapon(id) end
    end
    table.sort(weapons)
    for _, id in ipairs(weapons) do push(id) end
    -- Vehicle skin dari VehicleSkinMap.dat. Ditaruh SETELAH weapon supaya insID
    -- outfit/weapon yang sudah terpasang tidak bergeser.
    sortedPush(M.BuildVehicleSkinResList())
    sortedPush(_G.DepotExtraItems)
    D.itemList = list
    return list
end

-- insID stabil per resID (cache; fallback hitung dari posisi list)
function M.DepotInsIdFor(resID)
    resID = tonumber(resID)
    if not resID then return nil end
    if D.resToIns[resID] then return D.resToIns[resID] end
    if D.insIdCache and D.insIdCache[resID] then return D.insIdCache[resID] end
    for i, id in ipairs(M.BuildDepotItemList()) do
        if id == resID then
            local insID = D.INS_BASE + i
            D.insIdCache = D.insIdCache or {}
            D.insIdCache[resID] = insID
            return insID
        end
    end
    return nil
end

function M.DepotInjectAll(entity)
    entity = entity or M.GetDepotEntity()
    if not entity or not entity.bInit then return false end
    if _G.ZenkoDepotInjectBusy then return false end
    _G.ZenkoDepotInjectBusy = true
    local n = 0
    local items = M.BuildDepotItemList()
    for i, resID in ipairs(items) do
        local insID = D.INS_BASE + i
        D.insIdCache = D.insIdCache or {}
        D.insIdCache[resID] = insID
        if M.DepotInjectOne(entity, resID, insID) then
            n = n + 1
            if M.IsWeaponSkinRes(resID) then
                M.DepotInjectArmory(resID, D.resToIns[resID] or insID)
            end
        end
    end
    for res, ins in pairs(D.resToIns) do M.EnsureDepotItemValid(ins) end
    _G.ZenkoDepotInjectBusy = false
    M.WriteLog(string.format("[DepotInject] injected=%d total=%d", n, #items))
    return n > 0
end

-- ---------- refresh UI ----------
function M.RefreshWardrobeUI()
    pcall(function()
        if EventSystem and EVENTTYPE_WARDROBE then
            if EVENTID_WARDROBE_UPDATE_ITEM_LIST then
                EventSystem:postEvent(EVENTTYPE_WARDROBE, EVENTID_WARDROBE_UPDATE_ITEM_LIST)
            end
            if EVENTID_WARDROBE_UPDATE_AVATAR_LIST then
                EventSystem:postEvent(EVENTTYPE_WARDROBE, EVENTID_WARDROBE_UPDATE_AVATAR_LIST)
            end
            if EVENTID_WARDROBE_UPDATE_GUN_LIST then
                EventSystem:postEvent(EVENTTYPE_WARDROBE, EVENTID_WARDROBE_UPDATE_GUN_LIST, -1)
            end
        end
    end)
end

function M.ScheduleDepotRefresh()
    D.refreshGen = (D.refreshGen or 0) + 1
    local gen = D.refreshGen
    M.DepotLater(0.4, function()
        if gen ~= D.refreshGen then return end
        M.RefreshWardrobeUI()
    end)
end

-- ---------- resource ready ----------
function M.DepotResourcesReady(resID)
    resID = tonumber(resID)
    if not resID or resID <= 0 then return false end
    if not M.IsInjectedRes(resID) then return true end
    local ready = false
    pcall(function()
        local PufferConst = require("client.slua.logic.download.puffer_const")
        local mgr = ModuleManager.GetModule(ModuleManager.CommonModuleConfig.puffer_odpak_manager)
        if mgr and mgr.GetStateByItemID then
            ready = mgr:GetStateByItemID(resID) == PufferConst.ENUM_DownloadState.Done
        end
    end)
    return ready
end

function M.RequestDepotResource(resID)
    resID = tonumber(resID)
    if not resID or resID <= 0 or not M.IsInjectedRes(resID) then return end
    if M.DepotResourcesReady(resID) then return end
    if D.queued[resID] then return end
    D.queued[resID] = true
    pcall(function()
        local PM = require("client.slua.logic.download.puffer.puffer_manager")
        local PufferConst = require("client.slua.logic.download.puffer_const")
        PM.Download(PufferConst.ENUM_DownloadType.ODPAK, { resID }, "ZenkoDepot", function()
            D.queued[resID] = nil
        end)
    end)
end

-- ---------- wear ----------
function M.FindWornInsBySubType(st, filterFn)
    st = tonumber(st)
    if not st then return nil end
    local foundIns, foundRes
    pcall(function()
        local wd = require("client.slua.logic.wardrobe.wardrobe_data")
        local AvatarData = require("client.logic.data.AvatarData")
        for _, ins in pairs(AvatarData.GetRoleWear()) do
            ins = tonumber(ins)
            if ins and ins > 0 then
                local d = wd:GetHallDepotItemDataByInsID(ins)
                if d and tonumber(d.itemSubType) == st then
                    local res = tonumber(d.resID or d.res_id)
                    if not filterFn or filterFn(res, d) then
                        foundIns, foundRes = ins, res
                        break
                    end
                end
            end
        end
    end)
    return foundIns, foundRes
end

function M.RemoveRoleWearBySubType(st, filterFn)
    st = tonumber(st)
    if not st then return end
    pcall(function()
        local wd = require("client.slua.logic.wardrobe.wardrobe_data")
        local AvatarData = require("client.logic.data.AvatarData")
        for _, ins in pairs(AvatarData.GetRoleWear()) do
            ins = tonumber(ins)
            if ins and ins > 0 then
                local d = wd:GetHallDepotItemDataByInsID(ins)
                if d and tonumber(d.itemSubType) == st then
                    local res = tonumber(d.resID or d.res_id)
                    if not filterFn or filterFn(res, d) then
                        AvatarData.RemoveRoleWearDataByValue(ins)
                    end
                end
            end
        end
    end)
end

function M.SyncFashionBagRolewear()
    pcall(function()
        local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
        fbd:SaveRolewearToFashionBag(fbd:GetFashionBagUseIndex())
    end)
end

local function DepotRoleSlot(st)
    local slot = D.PKG_SLOT
    pcall(function()
        local wfu = require("client.slua.logic.wardrobe.fashionbag.wardrobe_fashion_utils")
        local idx = wfu.GetRoleWearIndexBySubType and wfu:GetRoleWearIndexBySubType(st)
        if idx then slot = idx end
    end)
    return slot
end

local function DepotHallItem(insID)
    local d
    pcall(function()
        local wd = require("client.slua.logic.wardrobe.wardrobe_data")
        d = wd:GetHallDepotItemDataByInsID(insID)
    end)
    return d
end

function M.DepotResolveRes(insID)
    insID = tonumber(insID)
    local resID = D.insToRes[insID or 0]
    if resID then return resID end
    local d = DepotHallItem(insID)
    resID = d and tonumber(d.resID or d.res_id)
    if not resID then
        pcall(function()
            local e = M.GetDepotEntity()
            local row = e and e.GetDataByInsID and e:GetDataByInsID(insID)
            resID = row and tonumber(row.res_id or row.resID)
        end)
    end
    if not resID and D.rows then
        local row = D.rows[insID]
        resID = row and tonumber(row.res_id or row.resID)
    end
    if resID and resID > 0 then
        D.insToRes[insID] = resID
        D.resToIns[resID] = insID
    end
    return resID
end

-- ============================================================
-- APPLY KE AVATAR LOKAL (lobby + match)
-- ============================================================
-- Tulis resID ke SlotSyncData avatar lokal supaya outfit benar-benar terlihat.
function M.ApplySlotSkin(comp, resID, slotID)
    resID, slotID = tonumber(resID), tonumber(slotID)
    if not comp or not resID or resID <= 0 or not slotID then return false end
    local changed, already = false, false
    pcall(function()
        if not slua.isValid(comp) then return end
        local net = comp.NetAvatarData
        if not net then return end
        local applyData = net.SlotSyncData
        if not applyData or not slua.isValid(applyData) then return end
        for i = 0, applyData:Num() - 1 do
            local eq = applyData:Get(i)
            if eq and eq.SlotID == slotID then
                local cur = tonumber(eq.ItemId) or tonumber(eq.ItemID) or 0
                if cur == resID then
                    already = true
                  else
                    if not M.SkinLoadedCache[resID] then
                        pcall(DownloadODPAKFile, resID)
                        M.SkinLoadedCache[resID] = true
                    end
                    eq.ItemId = resID
                    if eq.ItemID ~= nil then eq.ItemID = resID end
                    applyData:Set(i, eq)
                    changed = true
                end
                break
            end
        end
        if changed and comp.OnRep_BodySlotStateChanged then comp:OnRep_BodySlotStateChanged() end
    end)
    return changed or already
end

function M.ApplyLobbyEquip()
    local GameplayData = require("GameLua.GameCore.Data.GameplayData")
    local self = GameplayData.GetPlayerCharacter()
    if not slua.isValid(self) then return false end
    local comp
    pcall(function() comp = self:getAvatarComponent2() end)
    if not comp or not slua.isValid(comp) then return false end
    local bu = import("BackpackUtils")
    local w = D.worn or {}
    local any = false
    if w.suit then
        any = M.ApplySlotSkin(comp, w.suit, D.CUST_SLOT.ClothesEquipemtSlot) or any
    end
    if w.bag then
        local lvl = 1
        pcall(function()
            local net = comp.NetAvatarData
            local applyData = net and net.SlotSyncData
            if applyData and slua.isValid(applyData) then
                for i = 0, applyData:Num() - 1 do
                    local eq = applyData:Get(i)
                    if eq and eq.SlotID == D.CUST_SLOT.BackpackEquipemtSlot then
                        lvl = bu and bu.GetEquipmentBagLevel(eq.AdditionalItemID) or 1
                        break
                    end
                end
            end
        end)
        any = M.ApplySlotSkin(comp, w.bag + (lvl - 1) * 1000, D.CUST_SLOT.BackpackEquipemtSlot) or any
    end
    if w.helmet then
        local lvl = 1
        pcall(function()
            local net = comp.NetAvatarData
            local applyData = net and net.SlotSyncData
            if applyData and slua.isValid(applyData) then
                for i = 0, applyData:Num() - 1 do
                    local eq = applyData:Get(i)
                    if eq and eq.SlotID == D.CUST_SLOT.HelmetEquipemtSlot then
                        lvl = bu and bu.GetEquipmentHelmetLevel(eq.AdditionalItemID) or 1
                        break
                    end
                end
            end
        end)
        any = M.ApplySlotSkin(comp, w.helmet + (lvl - 1) * 1000, D.CUST_SLOT.HelmetEquipemtSlot) or any
    end
    if w.pants then any = M.ApplySlotSkin(comp, w.pants, D.CUST_SLOT.PantsEquipemtSlot) or any end
    if w.shoes then any = M.ApplySlotSkin(comp, w.shoes, D.CUST_SLOT.ShoesEquipemtSlot) or any end
    if w.gloves then any = M.ApplySlotSkin(comp, w.gloves, D.CUST_SLOT.HandEffectEquipemtSlot) or any end
    if w.mask then any = M.ApplySlotSkin(comp, w.mask, D.CUST_SLOT.FaceEquipemtSlot) or any end
    if w.glass then any = M.ApplySlotSkin(comp, w.glass, D.CUST_SLOT.GlassEquipemtSlot) or any end
    if w.hat then any = M.ApplySlotSkin(comp, w.hat, D.CUST_SLOT.HatEquipemtSlot) or any end
    if w.tshirt then any = M.ApplySlotSkin(comp, w.tshirt, D.CUST_SLOT.ClothesEquipemtSlot) or any end
    return any
end

function M.ScheduleLobbyReapply()
    if D.reapplyGen == nil then D.reapplyGen = 0 end
    D.reapplyGen = D.reapplyGen + 1
    local gen = D.reapplyGen
    M.DepotLater(0.2, function()
        if gen ~= D.reapplyGen then return end
        M.RefreshLobbyAvatar()
    end)
end

-- Apply ke avatar lokal + minta lobby redraw
function M.RefreshLobbyAvatar()
    local applied = false
    local ok, res = pcall(M.ApplyLobbyEquip)
    if ok then applied = res else M.WriteLog("[DepotInject] ApplyLobbyEquip ERR: " .. tostring(res)) end
    pcall(function()
        if EventSystem and EVENTTYPE_LOBBY_SOCIAL and EVENTID_SOCIAL_LOBBY_REFRESH_AVATAR then
            EventSystem:postEvent(EVENTTYPE_LOBBY_SOCIAL, EVENTID_SOCIAL_LOBBY_REFRESH_AVATAR)
        end
    end)
    pcall(function()
        if DataMgr and DataMgr.UpdateRoleWearData then DataMgr.UpdateRoleWearData() end
    end)
    if D.logApply then
        D.logApply = false
        local parts = {}
        for k, v in pairs(D.worn or {}) do parts[#parts + 1] = k .. "=" .. tostring(v) end
        table.sort(parts)
        M.WriteLog("[DepotInject] apply slot changed=" .. tostring(applied) ..
        " worn={" .. table.concat(parts, ",") .. "}")
    end
end

-- Catat resID yang benar-benar dipakai user per slot (dipakai ApplyLocalPlayerSkins)
function M.MarkWorn(kind, resID)
    resID = tonumber(resID)
    if not resID or resID <= 0 then return end
    D.worn = D.worn or {}
    D.worn[kind] = resID
    D.logApply = true
end

-- pcall + log: error di jalur equip tidak boleh hilang tanpa jejak.
function M.PcallLog(tag, fn)
    local ok, err = pcall(fn)
    if not ok then
        M.WriteLog(string.format("[DepotInject] %s ERR: %s", tostring(tag), tostring(err)))
    end
    return ok
end

-- Panggil on_depot_put_on_rsp (UI + state lokal). Return true kalau handler ada & jalan.
function M.EmitPutOnRsp(tag, item, olditem, slot, insID, oldIns)
    local ok, err = pcall(function()
        local WRH = require("client.network.Protocol.WardRobeHandler")
        if not WRH or not WRH.on_depot_put_on_rsp then
            error("on_depot_put_on_rsp missing")
        end
        WRH.on_depot_put_on_rsp(NetErrorCode_NONE or "ok", item, olditem, slot, insID, oldIns or 0)
    end)
    if not ok then
        M.WriteLog(string.format("[DepotInject] %s put_on_rsp ERR: %s", tostring(tag), tostring(err)))
    end
    return ok
end

function M.PutOnOutfit(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    M.EnsureDepotItemValid(insID)
    -- JANGAN return: kalau resource belum ready, tetap pasang lokal + download di background.
    -- (kalau return false, request diteruskan ke server -> server tolak -> toast "Expired")
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    if not M.IsSuitRes(resID) then return M.PutOnRoleWear(insID) end
    local d = M.DepotItemRow(insID, resID)
    if not d then return false end

    local suitFilter = function(r) return M.IsSuitRes(r) end
    local oldIns, oldRes = M.FindWornInsBySubType(D.OUTFIT_SUB, suitFilter)
    M.RemoveRoleWearBySubType(D.OUTFIT_SUB, suitFilter)

    local slot = DepotRoleSlot(D.OUTFIT_SUB)
    local olditem
    if oldIns and oldIns ~= insID then
        olditem = { res_id = oldRes or D.insToRes[oldIns], count = 1, instid = oldIns }
    end
    local ok = M.EmitPutOnRsp("suit", { res_id = resID, count = 1, instid = insID },
    olditem, slot, insID, oldIns)
    pcall(function()
        local av = require("client.slua.logic.wardrobe.logic_wardrobe_avatar")
        av:AddToWearInfo(D.OUTFIT_SUB, insID, resID, 0, 0)
        M.SyncFashionBagRolewear()
    end)
    M.MarkWorn("suit", resID)
    D.logApply = true
    M.ScheduleLobbyReapply()
    -- ok=false hanya berarti handler rsp gagal; state lokal sudah kita tandai worn,
    -- jadi jangan laporkan gagal (kalau false, pemanggil bisa jatuh ke server).
    return true
end

function M.PutOnRoleWear(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    M.EnsureDepotItemValid(insID)
    -- JANGAN return: kalau resource belum ready, tetap pasang lokal + download di background.
    -- (kalau return false, request diteruskan ke server -> server tolak -> toast "Expired")
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    local d = M.DepotItemRow(insID, resID)
    if not d then
        M.WriteLog(string.format("[DepotInject] rolewear: no row ins=%d res=%d", insID, resID))
        return false
    end
    local st = M.ItemSubType(resID) or tonumber(d.itemSubType)
    if not st then
        M.WriteLog(string.format("[DepotInject] rolewear: no subtype ins=%d res=%d", insID, resID))
        return false
    end
    local canWear = D.FACE_SUBS[st] or D.BODY_SUBS[st] or st == D.GLOVES_SUB
    or (st == D.OUTFIT_SUB and M.WardrobeTabOf(resID) == D.TAB_CLOTHES)
    if not canWear then
        M.WriteLog(string.format("[DepotInject] rolewear: cannot wear ins=%d res=%d st=%s tab=%s",
        insID, resID, tostring(st), tostring(M.WardrobeTabOf(resID))))
        return false
    end

    local filterFn
    if st == D.OUTFIT_SUB then
        filterFn = function(r) return M.WardrobeTabOf(r) == D.TAB_CLOTHES end
    end
    local oldIns, oldRes = M.FindWornInsBySubType(st, filterFn)
    M.RemoveRoleWearBySubType(st, filterFn)

    local slot = DepotRoleSlot(st)
    local olditem
    if oldIns and oldIns ~= insID then
        olditem = { res_id = oldRes or D.insToRes[oldIns], count = 1, instid = oldIns }
    end
    local ok = M.EmitPutOnRsp("rolewear", { res_id = resID, count = 1, instid = insID,
        color = d.color, pattern = d.pattern }, olditem, slot, insID, oldIns)

    if D.BAG_SUBS[st] or D.HELMET_SUBS[st] then
        pcall(function()
            DataMgr.equipmentSkinInsIDTable = DataMgr.equipmentSkinInsIDTable or {}
            DataMgr.equipmentSkinInsIDTable[st] = insID
            local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
            local bag = fbd.GetCurrentFashionBag and fbd:GetCurrentFashionBag()
            if bag then
                if st == 501 or st == 504 then
                    DataMgr.equipmentSkinInsIDTable[504] = insID
                    bag.bag_skin = insID
                  elseif st == 502 or st == 505 then
                    DataMgr.equipmentSkinInsIDTable[505] = insID
                    bag.helmet_skin = insID
                end
            end
        end)
    end
    pcall(M.SyncFashionBagRolewear)
    -- catat slot yang dipakai
    if D.BAG_SUBS[st] then M.MarkWorn("bag", resID)
      elseif D.HELMET_SUBS[st] then M.MarkWorn("helmet", resID)
      elseif st == 404 then M.MarkWorn("pants", resID)
      elseif st == 405 then M.MarkWorn("shoes", resID)
      elseif st == 402 then M.MarkWorn("mask", resID)
      elseif st == 407 then M.MarkWorn("glass", resID)
      elseif st == D.OUTFIT_SUB then M.MarkWorn("tshirt", resID) end
    M.ScheduleLobbyReapply()
    return true
end

function M.PutOnHat(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    M.EnsureDepotItemValid(insID)
    -- JANGAN return: kalau resource belum ready, tetap pasang lokal + download di background.
    -- (kalau return false, request diteruskan ke server -> server tolak -> toast "Expired")
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    local d = M.DepotItemRow(insID, resID)
    if not d then return false end
    local st = M.ItemSubType(resID) or D.HAT_SUB
    local oldIns, oldRes = M.FindWornInsBySubType(st)
    if not oldIns and st ~= D.HAT_SUB then oldIns, oldRes = M.FindWornInsBySubType(D.HAT_SUB) end
    M.RemoveRoleWearBySubType(st)
    if st ~= D.HAT_SUB then M.RemoveRoleWearBySubType(D.HAT_SUB) end

    local slot = DepotRoleSlot(st)
    local olditem
    if oldIns and oldIns ~= insID then
        olditem = { res_id = oldRes or D.insToRes[oldIns], count = 1, instid = oldIns }
    end
    local ok = M.EmitPutOnRsp("hat", { res_id = resID, count = 1, instid = insID,
        color = d.color, pattern = d.pattern }, olditem, slot, insID, oldIns)
    pcall(function()
        local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
        if fbd.SetHeadShow then fbd:SetHeadShow(insID) end
    end)
    pcall(M.SyncFashionBagRolewear)
    M.MarkWorn("hat", resID)
    M.ScheduleLobbyReapply()
    return true
end

function M.PutOnFaceAccessory(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    M.EnsureDepotItemValid(insID)
    -- JANGAN return: kalau resource belum ready, tetap pasang lokal + download di background.
    -- (kalau return false, request diteruskan ke server -> server tolak -> toast "Expired")
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    local d = M.DepotItemRow(insID, resID)
    if not d then return false end
    local st = M.ItemSubType(resID) or tonumber(d.itemSubType)
    if not D.FACE_SUBS[st] then return false end
    local oldIns, oldRes = M.FindWornInsBySubType(st)
    M.RemoveRoleWearBySubType(st)
    local slot = (st == D.MASK_SUB) and 2 or 6
    pcall(function()
        local wfu = require("client.slua.logic.wardrobe.fashionbag.wardrobe_fashion_utils")
        local idx = wfu.GetRoleWearIndexBySubType and wfu:GetRoleWearIndexBySubType(st)
        if idx then slot = idx end
    end)
    local olditem
    if oldIns and oldIns ~= insID then
        olditem = { res_id = oldRes or D.insToRes[oldIns], count = 1, instid = oldIns }
    end
    local ok = M.EmitPutOnRsp("face", { res_id = resID, count = 1, instid = insID,
        color = d.color, pattern = d.pattern }, olditem, slot, insID, oldIns)
    pcall(M.SyncFashionBagRolewear)
    if st == 402 then M.MarkWorn("mask", resID) else M.MarkWorn("glass", resID) end
    M.ScheduleLobbyReapply()
    return true
end

function M.PutOnGloves(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    M.EnsureDepotItemValid(insID)
    -- JANGAN return: kalau resource belum ready, tetap pasang lokal + download di background.
    -- (kalau return false, request diteruskan ke server -> server tolak -> toast "Expired")
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    local d = M.DepotItemRow(insID, resID)
    if not d then return false end
    local oldIns, oldRes = M.FindWornInsBySubType(D.GLOVES_SUB)
    M.RemoveRoleWearBySubType(D.GLOVES_SUB)
    local slot = DepotRoleSlot(D.GLOVES_SUB)
    local olditem
    if oldIns and oldIns ~= insID then
        olditem = { res_id = oldRes or D.insToRes[oldIns], count = 1, instid = oldIns }
    end
    local ok = M.EmitPutOnRsp("gloves", { res_id = resID, count = 1, instid = insID,
        color = d.color, pattern = d.pattern, expire_ts = 0 }, olditem, slot, insID, oldIns)
    pcall(function()
        local av = require("client.slua.logic.wardrobe.logic_wardrobe_avatar")
        av:AddToWearInfo(D.GLOVES_SUB, insID, resID, d.color or 0, d.pattern or 0)
        DataMgr.UpdateRoleWearData(insID, oldIns or 0)
        av:AvatarChange(resID, true, d.color, d.pattern)
    end)
    pcall(M.RefreshWardrobeUI)
    M.MarkWorn("gloves", resID)
    M.ScheduleLobbyReapply()
    return true
end

function M.TakeOffInjected(insID)
    insID = tonumber(insID)
    if not insID then return end
    local resID = D.insToRes[insID]
    if not resID then return end
    local st = M.ItemSubType(resID)
    pcall(function()
        local WRH = require("client.network.Protocol.WardRobeHandler")
        WRH.on_depot_put_down_rsp(NetErrorCode_NONE or "ok", { res_id = resID, count = 1 }, insID)
    end)
    pcall(function()
        local AvatarData = require("client.logic.data.AvatarData")
        AvatarData.RemoveRoleWearDataByValue(insID)
    end)
    if st and (st == D.HAT_SUB or D.HAT_SUBS[st]) then
        pcall(function()
            local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
            local bag = fbd.GetCurrentFashionBag and fbd:GetCurrentFashionBag()
            if bag and tonumber(bag.head_show) == insID and fbd.SetHeadShow then fbd:SetHeadShow(0) end
        end)
    end
    if st and (D.BAG_SUBS[st] or D.HELMET_SUBS[st]) then
        pcall(function()
            local t = DataMgr.equipmentSkinInsIDTable
            if t then
                for _, k in ipairs({ st, 504, 505 }) do
                    if tonumber(t[k]) == insID then t[k] = 0 end
                end
            end
            local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
            local bag = fbd.GetCurrentFashionBag and fbd:GetCurrentFashionBag()
            if bag then
                if tonumber(bag.bag_skin) == insID then bag.bag_skin = 0 end
                if tonumber(bag.helmet_skin) == insID then bag.helmet_skin = 0 end
            end
        end)
    end
    pcall(M.SyncFashionBagRolewear)
    -- weapon / vehicle: lepas state lokal
    if st and (D.GUN_SUB[st] or st == D.MELEE_ID) then M.TakeOffWeaponSkin(insID) end
    if M.IsVehicleRes(resID) then M.TakeOffVehicle(insID) end
end

-- ---------- weapon skin equip (parity 1.lua F.equipWeaponSkin) ----------
function M.EquipWeaponSkin(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then return false end
    local wid = M.WeaponIdFromSkin(resID)
    if not wid or wid <= 0 then wid = D.MELEE_ID end
    M.EnsureDepotItemValid(insID)
    -- resource belum ready -> tetap pasang lokal, download di background
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end

    M.DepotInjectArmory(resID, insID)
    pcall(function()
        local Arm = require("client.logic.armory.logic_armory")
        Arm.rsp_list = Arm.rsp_list or { skin_list = {}, install_list = {} }
        Arm.rsp_list.install_list = Arm.rsp_list.install_list or {}
        Arm.rsp_list.install_list[wid] = { skin_id = insID }
        local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
        if fbd.UpdateCurrentFashionBagWeaponSkin then
            fbd:UpdateCurrentFashionBagWeaponSkin(wid, insID)
        end
    end)
    pcall(function()
        local HT = require("client.logic.lobby.hall_theme_utils")
        local fbd = require("client.slua.logic.wardrobe.fashionbag.fashionbag_data")
        local bagIdx = fbd.GetFashionBagUseIndex and fbd:GetFashionBagUseIndex() or 0
        if HT.proc_skin_list_chg then
            HT.proc_skin_list_chg("weapon_skin", wid, insID, bagIdx, {})
        end
    end)
    pcall(function()
        local wgl = require("client.slua.logic.wardrobe.logic_wardrobe_gun")
        if wgl.SetGunID then wgl:SetGunID(wid) end
        if wgl.UpdateCurrentGunAvatar then wgl:UpdateCurrentGunAvatar(wid, insID) end
    end)
    pcall(function()
        if EventSystem and EVENTTYPE_ARMORY and EVENTID_ARMORY_EQUIP_STAT_CHANGE then
            EventSystem:postEvent(EVENTTYPE_ARMORY, EVENTID_ARMORY_EQUIP_STAT_CHANGE, resID)
        end
        if EventSystem and EVENTTYPE_WARDROBE and EVENTID_WARDROBE_UPDATE_CURRENT_PUT_ON_GUN then
            EventSystem:postEvent(EVENTTYPE_WARDROBE, EVENTID_WARDROBE_UPDATE_CURRENT_PUT_ON_GUN, resID)
        end
    end)

    _G.ActiveSkins = _G.ActiveSkins or {}
    _G.ActiveSkins[wid] = resID
    D.wornWeapon = { wid = wid, res = resID, ins = insID }
    D.logApply = true
    M.ScheduleLobbyReapply()
    return true
end

-- Ambil weapon yang sedang dipegang player lokal (dipakai ApplyLocalPlayerSkins / match).
function M.GetLocalPlayerController()
    local pc
    pcall(function()
        if slua_GameFrontendHUD and slua_GameFrontendHUD.GetPlayerController then
            pc = slua_GameFrontendHUD:GetPlayerController()
        end
    end)
    if pc and slua.isValid(pc) then return pc end
    pcall(function()
        local GD = require("GameLua.GameCore.Data.GameplayData")
        pc = GD.GetPlayerController()
    end)
    if pc and slua.isValid(pc) then return pc end
    return nil
end

function M.TakeOffWeaponSkin(insID)
    insID = tonumber(insID)
    local w = D.wornWeapon
    if w and insID and w.ins ~= insID then return end
    if w then
        _G.ActiveSkins = _G.ActiveSkins or {}
        _G.ActiveSkins[w.wid] = nil
        _G.ActiveWeaponSkinCache = _G.ActiveWeaponSkinCache or {}
        _G.ActiveWeaponSkinCache[w.wid] = 0
        pcall(function()
            local Arm = require("client.logic.armory.logic_armory")
            if Arm.rsp_list and Arm.rsp_list.install_list and w.wid then
                local cur = Arm.rsp_list.install_list[w.wid]
                if cur and tonumber(cur.skin_id) == (w.ins or -1) then
                    Arm.rsp_list.install_list[w.wid] = nil
                end
            end
        end)
        pcall(function()
            local wgl = require("client.slua.logic.wardrobe.logic_wardrobe_gun")
            if wgl.UpdateCurrentGunAvatar and w.wid then wgl:UpdateCurrentGunAvatar(w.wid, 0) end
        end)
    end
    D.wornWeapon = nil
    D.logApply = true
    M.ScheduleLobbyReapply()
end

-- ---------- vehicle skin equip (parity 1.lua F.putOnVehicle) ----------
function M.VehicleSlotCache()
    local cch = _G.AddOutfitVehicles
    if not cch then
        cch = { slots = {} }
        _G.AddOutfitVehicles = cch
    end
    cch.slots = cch.slots or {}
    return cch
end

function M.SetLobbyVehicleManual(subType, resID, insID)
    insID, resID, subType = tonumber(insID), tonumber(resID), tonumber(subType)
    if not insID then return end
    _G.AddOutfitLobbyVeh = _G.AddOutfitLobbyVeh or {}
    _G.AddOutfitLobbyVeh.manual = true
    _G.AddOutfitLobbyVeh.subType = subType
    _G.AddOutfitLobbyVeh.resID = resID
    _G.AddOutfitLobbyVeh.insID = insID
end

function M.SyncVehicleSlotsToDataMgr()
    pcall(function()
        local cch = M.VehicleSlotCache()
        DataMgr.VehicleSlotList = DataMgr.VehicleSlotList or {}
        for subType, slots in pairs(cch.slots or {}) do
            local arr = DataMgr.VehicleSlotList[subType]
            if not arr then arr = {}; DataMgr.VehicleSlotList[subType] = arr end
            for k in pairs(arr) do arr[k] = nil end
            for idx, e in pairs(slots) do
                if e and tonumber(e.insID) and tonumber(e.insID) > 0 then
                    arr[tonumber(idx)] = tonumber(e.insID)
                end
            end
        end
    end)
end

function M.NotifyVehicleSlotUI()
    pcall(function()
        local WRH = require("client.network.Protocol.WardrobeNewHandler")
        if WRH and WRH.on_depot_modify_combat_vehicle_rsp then
            WRH.on_depot_modify_combat_vehicle_rsp(0, DataMgr.VehicleSlotList or {})
        end
    end)
end

-- Tulis insID injected ke slot kendaraan (subType -> slot 1). Parity
-- 1.lua F.modifyInjectedVehicleSlot.
function M.ModifyInjectedVehicleSlot(insID, slotIndex, equip)
    insID, slotIndex = tonumber(insID), tonumber(slotIndex)
    if not insID or not slotIndex then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID then return false end
    local st = M.VehicleSubType(resID)
    if not st or st < 900 or st == M.CHASSIS_LIGHT_SUB then return false end
    local cch = M.VehicleSlotCache()
    cch.slots[st] = cch.slots[st] or {}
    if equip then
        for _, slots in pairs(cch.slots) do
            for i, e in pairs(slots) do
                if e and tonumber(e.insID) == insID then slots[i] = nil end
            end
        end
        cch.slots[st][slotIndex] = { resID = resID, insID = insID }
      else
        local e = cch.slots[st][slotIndex]
        if e and tonumber(e.insID) == insID then cch.slots[st][slotIndex] = nil end
    end
    -- simpan juga di slot 1 kalau kosong: lobby hanya baca slot pertama
    if equip and not cch.slots[st][1] then
        cch.slots[st][1] = { resID = resID, insID = insID }
    end
    M.SyncVehicleSlotsToDataMgr()
    return true
end

function M.PutOnVehicle(insID)
    insID = tonumber(insID)
    if not insID then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or not M.IsVehicleRes(resID) then
        M.WriteLog(string.format("[DepotInject] vehicle: not a vehicle skin ins=%d res=%s",
        insID, tostring(resID)))
        return false
    end
    M.EnsureDepotItemValid(insID)
    if not M.DepotResourcesReady(resID) then M.RequestDepotResource(resID) end
    local st = M.VehicleSubType(resID)
    local item = {
        res_id = resID, resID = resID,
        instid = insID, ins_id = insID, insID = insID,
        expire_ts = 0, expireTS = 0, count = 1,
    }
    M.EmitPutOnRsp("vehicle", item, nil, 1, insID, 0)
    M.ModifyInjectedVehicleSlot(insID, 1, true)
    M.SetLobbyVehicleManual(st, resID, insID)
    pcall(function()
        DataMgr.vehicleSkinInsIDTable = DataMgr.vehicleSkinInsIDTable or {}
        if st then DataMgr.vehicleSkinInsIDTable[st] = insID end
        DataMgr.vst_skin = insID
    end)
    pcall(function()
        local TS = require("client.slua.logic.wardrobe.tab_surveillance")
        if TS and TS.VehicleChange then TS.VehicleChange() end
    end)
    pcall(M.NotifyVehicleSlotUI)
    pcall(M.ApplyVehicleSkinsToPC)
    D.wornVehicle = { sub = st, res = resID, ins = insID }
    D.logApply = true
    M.ScheduleLobbyReapply()
    return true
end

function M.TakeOffVehicle(insID)
    insID = tonumber(insID)
    local w = D.wornVehicle
    if not w or (insID and w.ins ~= insID) then return end
    M.ModifyInjectedVehicleSlot(w.ins, 1, false)
    D.wornVehicle = nil
    _G.AddOutfitLobbyVeh = nil
    pcall(function()
        if w.sub and DataMgr.vehicleSkinInsIDTable then DataMgr.vehicleSkinInsIDTable[w.sub] = 0 end
        DataMgr.vst_skin = 0
    end)
    pcall(M.NotifyVehicleSlotUI)
    D.logApply = true
    M.ScheduleLobbyReapply()
end

-- Daftar skin kendaraan yang boleh dipakai di match (parity
-- 1.lua F.getVehicleSkinIds).
function M.GetVehicleSkinIds()
    local out, seen = {}, {}
    local function add(res)
        res = tonumber(res)
        if res and res > 0 and not seen[res] then
            seen[res] = true
            out[#out + 1] = res
        end
    end
    local cch = M.VehicleSlotCache()
    for _, slots in pairs(cch.slots or {}) do
        for _, e in pairs(slots) do
            if e and tonumber(e.resID) then add(e.resID) end
        end
    end
    for res in pairs(D.resToIns) do
        if M.IsVehicleRes(res) then add(res) end
    end
    return out
end

-- Parity 1.lua F.buildVehVst
function M.BuildVehVst(skinIds)
    local bySub = {}
    for _, skinId in ipairs(skinIds or {}) do
        local subType = M.VehicleSubType(skinId) or 961
        bySub[subType] = bySub[subType] or {}
        bySub[subType][#bySub[subType] + 1] = skinId
    end
    return bySub
end

-- Parity 1.lua F.applyVehicleSkinsToPC: daftarkan skin injected ke PC
-- supaya muncul di daftar skin kendaraan lobby + match.
function M.ApplyVehicleSkinsToPC(pc)
    pc = pc or M.GetLocalPlayerController()
    if not slua.isValid(pc) then return false end
    local skinIds = M.GetVehicleSkinIds()
    if #skinIds == 0 then return false end
    local vst = M.BuildVehVst(skinIds)
    local avatarList, avatarSkinList = {}, {}
    for _, skinList in pairs(vst) do
        local itemArray = {}
        for _, resid in ipairs(skinList) do
            if resid and resid > 0 then
                itemArray[#itemArray + 1] = { ItemTableID = resid, Count = 1 }
                avatarList[#avatarList + 1] = { ItemTableID = resid, Count = 1 }
            end
        end
        if #itemArray > 0 then
            avatarSkinList[#avatarSkinList + 1] = { Items = itemArray }
        end
    end
    pcall(function() if pc.bEnableFuzzyAvatarOnClient ~= nil then pc.bEnableFuzzyAvatarOnClient = false end end)
    local w = D.wornVehicle
    pcall(function() pc.ShowVehicleSkin = (w and w.res) or skinIds[1] end)
    if #avatarList > 0 then
        pcall(function()
            pc.InitialVehicleAvatarList = avatarList
            if pc.InitVehicleAvatarList then pc:InitVehicleAvatarList() end
        end)
    end
    if #avatarSkinList > 0 then
        pcall(function()
            pc.InitialVehicleAvatarSkinList = avatarSkinList
            if pc.InitVehicleAvatarSkinList then pc:InitVehicleAvatarSkinList() end
        end)
    end
    pcall(function()
        local UAvatarUtils = import("AvatarUtils")
        for _, skinId in ipairs(skinIds) do
            local shapeType
            pcall(function() shapeType = UAvatarUtils.GetVehicleShapeBySkinID(skinId) end)
            if shapeType and shapeType >= 0 then
                if pc.VehicleAvatarList then pcall(function() pc.VehicleAvatarList:Add(shapeType, skinId) end) end
                if pc.VehicleAvatarSkinList then
                    local entry = pc.VehicleAvatarSkinList:Get(shapeType)
                    if entry and entry.SkinList then
                        pcall(function() entry.SkinList:Add(skinId) end)
                    end
                end
            end
        end
    end)
    return true
end

-- ---------- merge helper (dipakai hook UI/PC) ----------
-- Parity 1.lua F.mergeInjectedArmorySkins: daftar skin weapon injected
-- masuk ke rsp_list armory supaya muncul di UI armory.
function M.MergeInjectedArmorySkins()
    if _G.ZenkoDepotInjectBusy then return false end
    local any = false
    pcall(function()
        local Arm = require("client.logic.armory.logic_armory")
        Arm.rsp_list = Arm.rsp_list or { skin_list = {}, install_list = {} }
        Arm.rsp_list.skin_list = Arm.rsp_list.skin_list or {}
        for res, ins in pairs(D.resToIns) do
            res = tonumber(res)
            if res and M.IsWeaponSkinRes(res) then
                local wid = M.WeaponIdFromSkin(res)
                if wid then
                    Arm.rsp_list.skin_list[wid] = Arm.rsp_list.skin_list[wid] or {}
                    Arm.rsp_list.skin_list[wid][res] = { is_open = 1 }
                    Arm.WardrobeInsList = Arm.WardrobeInsList or {}
                    Arm.WardrobeInsList[res] = ins
                    any = true
                end
            end
        end
    end)
    return any
end

-- Parity 1.lua F.mergeInjectedIntoVehicleSlotList: sisipkan slot kendaraan
-- injected ke list yang dikirim server (server tak tahu item kita).
function M.MergeInjectedIntoVehicleSlotList(serverList)
    serverList = serverList or {}
    local cch = M.VehicleSlotCache()
    for subType, slots in pairs(cch.slots or {}) do
        subType = tonumber(subType)
        if subType and type(slots) == "table" then
            local arr = serverList[subType]
            if not arr then arr = {}; serverList[subType] = arr end
            for idx, e in pairs(slots) do
                idx = tonumber(idx)
                local insID = e and tonumber(e.insID)
                if idx and insID and insID > 0 and M.IsInjectedIns(insID) then
                    arr[idx] = insID
                end
            end
        end
    end
    return serverList
end

-- Parity 1.lua F.mergeVstIntoPlayerInfo: vst_in_battle + vst_skin
function M.MergeVstIntoPlayerInfo(playerInfo)
    if not playerInfo then return false end
    local skinIds = M.GetVehicleSkinIds()
    if #skinIds == 0 then return false end
    local vst = M.BuildVehVst(skinIds)
    if not next(vst) then return false end
    playerInfo.vst_in_battle = playerInfo.vst_in_battle or {}
    for subType, list in pairs(vst) do
        playerInfo.vst_in_battle[subType] = list
    end
    local w = D.wornVehicle
    local first = w and w.res
    if not first then
        local list = next(vst)
        first = list and list[1]
    end
    if first and first > 0 then playerInfo.vst_skin = first end
    return true
end

-- ---------- dispatch wear ----------
function M.WearDepotItem(insID)
    insID = tonumber(insID)
    if not insID or insID <= 0 then return false end
    local resID = M.DepotResolveRes(insID)
    if not resID or resID <= 0 then
        M.WriteLog(string.format("[DepotInject] wear: ins=%d unresolved res", insID))
        return false
    end
    local st = M.ItemSubType(resID)
    if not st then
        local d = DepotHallItem(insID)
        st = d and tonumber(d.itemSubType)
    end
    if not st then
        M.WriteLog(string.format("[DepotInject] wear: ins=%d res=%d no ItemSubType (Item config?)",
        insID, resID))
        return false
    end

    if st == D.GLOVES_SUB then return M.PutOnGloves(insID) end
    if st == D.OUTFIT_SUB then
        -- Parity 1.lua: OUTFIT_SUB tab==TAB_CLOTHES -> rolewear (tshirt), sisanya suit.
        -- Tab 0 = config belum ke-load -> anggap suit (tab 0 != TAB_CLOTHES).
        if M.IsTshirtRes(resID) then
            local r = M.PutOnRoleWear(insID)
            if not r then
                M.WriteLog(string.format("[DepotInject] PutOnRoleWear FAIL ins=%d res=%d tab=%s",
                insID, resID, tostring(M.WardrobeTabOf(resID))))
            end
            return r
        end
        local r = M.PutOnOutfit(insID)
        if not r then
            M.WriteLog(string.format("[DepotInject] PutOnOutfit FAIL ins=%d res=%d tab=%s",
            insID, resID, tostring(M.WardrobeTabOf(resID))))
        end
        return r
    end
    if st == D.HAT_SUB or D.HAT_SUBS[st] then return M.PutOnHat(insID) end
    if D.FACE_SUBS[st] then return M.PutOnFaceAccessory(insID) end
    if D.BODY_SUBS[st] or D.HELMET_SUBS[st] then return M.PutOnRoleWear(insID) end

    if D.GUN_SUB[st] or st == D.MELEE_ID then
        return M.EquipWeaponSkin(insID)
    end
    if M.IsVehicleRes(resID) then return M.PutOnVehicle(insID) end
    M.WriteLog(string.format("[DepotInject] wear: ins=%d res=%d unhandled subtype=%s", insID, resID, tostring(st)))
    return false
end

-- API publik: pakai resID (mis. dari OutfitList) -> wear
function M.WearOutfitRes(resID)
    resID = tonumber(resID)
    if not resID then return false end
    local insID = D.resToIns[resID]
    if not insID then
        insID = M.DepotInsIdFor(resID)
        local entity = M.GetDepotEntity()
        if insID and entity then
            M.DepotInjectOne(entity, resID, insID)
            insID = D.resToIns[resID] or insID
        end
    end
    if not insID then return false end
    return M.WearDepotItem(insID)
end

-- ---------- hooks ----------
-- Fallback row kalau DepotHallItem kosong (entity belum punya data / entity beda objek).
-- Tanpa fallback ini PutOn* return false -> request diteruskan ke server -> toast "Expired".
function M.DepotItemRow(insID, resID)
    insID = tonumber(insID)
    local d = DepotHallItem(insID)
    resID = tonumber(resID) or tonumber(d and (d.resID or d.res_id)) or D.insToRes[insID or 0]
    if d then return d, resID end
    D.rows = D.rows or {}
    local cached = insID and D.rows[insID]
    if cached then return cached, resID end
    if not resID then return nil, nil end
    return {
        instid = tonumber(insID), insID = tonumber(insID),
        res_id = resID, resID = resID,
        itemSubType = M.ItemSubType(resID),
        count = 1, color = 0, pattern = 0,
        expire_ts = 0, expireTS = 0, valid_hours = 0,
    }, resID
end

function M.InstallDepotHooks()
    -- Re-callable: modul game bisa di-require belakangan, jadi hook harus bisa dipasang ulang.
    -- Tiap blok punya guard sendiri (_Zenko*Hooked) supaya tidak double-wrap.
    -- 1. Inject saat depot entity selesai init
    pcall(function()
        local WDE = require("client.slua.logic.wardrobe.WardrobeDataEntity")
        if WDE and not WDE._ZenkoInjectHooked then
            local orig = WDE.InitData
            if type(orig) ~= "function" then return end
            WDE._ZenkoInjectHooked = true
            WDE.InitData = function(self, pkg)
                orig(self, pkg)
                pcall(function()
                    if M.DepotInjectAll(self) then M.ScheduleDepotRefresh() end
                end)
            end
        end
    end)

    -- 2. wardrobe_data: bacakan item injected
    pcall(function()
        local wd = require("client.slua.logic.wardrobe.wardrobe_data")
        if wd and not wd._ZenkoGetHooked then
            local wrapped = 0
            local function wrapGet(name)
                local o = wd[name]
                if not o then return end
                wrapped = wrapped + 1
                wd[name] = function(self, insID, ...)
                    insID = tonumber(insID)
                    local r
                    if insID and M.IsInjectedIns(insID) then
                        local e = DepDataCenter()
                        if e and e.GetDataByInsID then r = e:GetDataByInsID(insID) end
                        -- fallback: entity lain / data belum sinkron -> pakai row cache inject
                        if not r and D.rows then r = D.rows[insID] end
                    end
                    if not r then r = o(self, insID, ...) end
                    if r and (M.IsInjectedIns(insID) or M.IsInjectedRes(r.resID or r.res_id)) then
                        r.expire_ts = 0
                        if r.expireTS ~= nil then r.expireTS = 0 end
                        if r.valid_hours ~= nil then r.valid_hours = 0 end
                    end
                    return r
                end
            end
            wrapGet("GetHallDepotItemDataByInsID")
            wrapGet("GetValidHallDepotItemDataByInsID")
            local function wrapBool(name)
                local o = wd[name]
                if not o then return end
                wd[name] = function(self, id, ...)
                    id = tonumber(id)
                    if id and (M.IsInjectedRes(id) or M.IsInjectedIns(id)) then return true end
                    return o(self, id, ...)
                end
            end
            wrapBool("HasItem")
            wrapBool("HasValidItem")
            wrapBool("CheckHasPermanentItem")
            -- Baru tandai terpasang kalau memang ada method yang kena wrap;
            -- kalau modul belum lengkap, biarkan watchdog mencoba lagi.
            if wrapped > 0 then wd._ZenkoGetHooked = true end
        end
    end)

    -- 3. logic_wardrobe_new: filter page + insID lookup
    pcall(function()
        local wl = require("client.slua.logic.wardrobe.logic_wardrobe_new")
        if wl and not wl._ZenkoFilterHooked then
            wl._ZenkoFilterHooked = true
            local o1 = wl.IsValidCurrentPageItem
            if o1 then
                wl.IsValidCurrentPageItem = function(self, mainTab, subTab, v, t)
                    if v and M.IsInjectedRes(v.resID or v.res_id) then
                        local resID = tonumber(v.resID or v.res_id)
                        -- Sub-tab item = field subTabType dari data, fallback WardrobeTab config
                        -- (sama seperti 1.lua; jangan hardcode nomor subTab, bisa beda per item).
                        local itemTab = tonumber(v.subTabType) or M.WardrobeTabOf(resID)
                        if itemTab and itemTab == subTab then
                            if mainTab == 1 or mainTab == 6 then return true end
                            if mainTab == 5 and M.IsHallThemeRes and M.IsHallThemeRes(resID) then
                                return true
                            end
                        end
                    end
                    return o1(self, mainTab, subTab, v, t)
                end
            end
            local o2 = wl.IsCanUse
            if o2 then
                wl.IsCanUse = function(self, resId)
                    if M.IsInjectedRes(resId) then return true end
                    return o2(self, resId)
                end
            end
            local o3 = wl.IsCharacterUse
            if o3 then
                wl.IsCharacterUse = function(self, resId)
                    if M.IsInjectedRes(resId) then return true end
                    return o3(self, resId)
                end
            end
            local o4 = wl.GetWardrobeInsIdByResId
            if o4 then
                wl.GetWardrobeInsIdByResId = function(self, resid)
                    resid = tonumber(resid)
                    if resid and M.IsInjectedRes(resid) then return D.resToIns[resid] end
                    return o4(self, resid)
                end
            end
        end
    end)

    -- 3b. KLIK EQUIP DI UI: logic_wardrobe_new.wardrobe_puton_req / wardrobe_puton_data_req
    --      (jalur inilah yang dipakai tombol equip wardrobe, bukan send_depot_put_on_req)
    pcall(function()
        local wl = require("client.slua.logic.wardrobe.logic_wardrobe_new")
        if wl and not wl._ZenkoPutOnReqWrapped then
            local oReq = wl.wardrobe_puton_req
            if oReq then
                local oData = wl.wardrobe_puton_data_req
                wl._ZenkoPutOnReqWrapped = true
                wl._ZenkoPutOnReqHooked = true
                wl.wardrobe_puton_req = function(self, insID, extra)
                    insID = tonumber(insID)
                    if insID then
                        M.EnsureDepotItemValid(insID)
                        -- Inject yang tak dikenal (D.insToRes kosong) tetap ditangani:
                        -- kalau wear gagal pun, item injected TIDAK boleh diteruskan ke server
                        -- (server tolak -> toast "Expired"). Ditelan + log.
                        if M.IsInjectedIns(insID) then
                            local okWear = M.WearDepotItem(insID)
                            if not okWear then
                                M.WriteLog(string.format("[DepotInject] puton_req wear FAIL ins=%d res=%s",
                                insID, tostring(D.insToRes[insID])))
                            end
                            return
                        end
                        local hall = DepotHallItem(insID)
                        local hallRes = hall and tonumber(hall.resID or hall.res_id)
                        if hallRes and M.IsInjectedRes(hallRes) then
                            D.insToRes[insID] = hallRes
                            D.resToIns[hallRes] = insID
                            M.WearDepotItem(insID)
                            return
                        end
                    end
                    return oReq(self, insID, extra)
                end
                if oData then
                    wl._ZenkoPutOnDataWrapped = true
                    wl.wardrobe_puton_data_req = function(self, itemData)
                        if type(itemData) == "table" then
                            local insID = tonumber(itemData.ins_id or itemData.insID or itemData.instid)
                            local resID = tonumber(itemData.res_id or itemData.resID)
                            -- buang field expire dari itemData supaya UI tidak tampilkan "Expired"
                            itemData.expire_ts = 0
                            itemData.expireTS = 0
                            itemData.expireTs = 0
                            if itemData.valid_hours ~= nil then itemData.valid_hours = 0 end
                            if itemData.validHours ~= nil then itemData.validHours = 0 end
                            itemData.expire_time = nil
                            itemData.expireTime = nil
                            itemData.expiredDate = nil
                            M.EnsureDepotItemValid(insID)
                            local injected = (insID and M.IsInjectedIns(insID)) or (resID and M.IsInjectedRes(resID))
                            if injected then
                                if not insID and resID then insID = D.resToIns[resID] end
                                if insID then
                                    if not M.WearDepotItem(insID) then
                                        M.WriteLog(string.format("[DepotInject] puton_data wear FAIL ins=%s res=%s",
                                        tostring(insID), tostring(resID)))
                                    end
                                end
                                return
                            end
                        end
                        return oData(self, itemData)
                    end
                end
            end
        end
    end)

    -- 3c. Gate validitas: DataMgr.IsValidTime -> selalu valid (sumber utama note "Expired")
    pcall(function()
        if DataMgr and not DataMgr._ZenkoExpireHooked then
            DataMgr._ZenkoExpireHooked = true
            local oValid = DataMgr.IsValidTime
            DataMgr.IsValidTime = function(expireTS)
                if expireTS == nil or tonumber(expireTS) == 0 then return true end
                if oValid and oValid(expireTS) then return true end
                local inMatch = false
                pcall(function()
                    inMatch = GameStatus and GameStatus.IsInFightingStatus
                    and GameStatus.IsInFightingStatus()
                end)
                if not inMatch then return true end
                return false
            end
        end
    end)

    -- 3d. Validasi item di avatar component (biar outfit injected tidak dianggap invalid)
    pcall(function()
        local comp = require("GameLua.Mod.Library.GamePlay.Avatar.Component.CharacterAvatarComponent")
        if comp and comp.CheckItemValid and not comp._ZenkoValidHooked then
            comp._ZenkoValidHooked = true
            local o = comp.CheckItemValid
            comp.CheckItemValid = function(self, resID)
                if M.IsInjectedRes(resID) then return true end
                return o(self, resID)
            end
        end
    end)

    -- 3e. Klik item wardrobe: nolkan expire di itemData sebelum UI proses
    pcall(function()
        local function wrapClick(classMod, key)
            if not classMod or not classMod[key] or classMod["_ZenkoWrap_" .. key] then return end
            classMod["_ZenkoWrap_" .. key] = true
            local orig = classMod[key]
            classMod[key] = function(self, widget, index)
                pcall(function()
                    local g = self.LoopScrollGrid_Normal
                    local itemData = g and g:GetItemData(index)
                    if type(itemData) == "table" then
                        local insID = tonumber(itemData.ins_id or itemData.insID)
                        itemData.expire_ts = 0
                        itemData.expireTS = 0
                        itemData.expireTs = 0
                        if itemData.valid_hours ~= nil then itemData.valid_hours = 0 end
                        itemData.expire_time = nil
                        itemData.expireTime = nil
                        if insID then M.EnsureDepotItemValid(insID) end
                    end
                end)
                return orig(self, widget, index)
            end
        end
        wrapClick(require("client.slua.umg.Wardrobe.subtab_avatar"), "OnClickItem")
        wrapClick(require("client.slua.umg.Wardrobe.subtab_avatar"), "ClickAvatarItem")
        wrapClick(require("client.slua.umg.Wardrobe.subtab_suit"), "OnClickItem")
        wrapClick(require("client.slua.umg.Wardrobe.subtab_bag"), "OnClickItem")
    end)

    -- 4. WardRobeHandler: intercept put_on / put_down
    pcall(function()
        local WRH = require("client.network.Protocol.WardRobeHandler")
        if WRH and not WRH._ZenkoPutHooked then
            WRH._ZenkoPutHooked = true
            local o = WRH.send_depot_put_on_req
            if o then
                WRH.send_depot_put_on_req = function(insID, extra)
                    insID = tonumber(insID)
                    if insID then
                        -- Item injected tidak boleh pernah sampai ke server (server tolak -> "Expired").
                        local injected = M.IsInjectedIns(insID)
                        if not injected then
                            local hall = DepotHallItem(insID)
                            local hallRes = hall and tonumber(hall.resID or hall.res_id)
                            if hallRes and M.IsInjectedRes(hallRes) then
                                D.insToRes[insID] = hallRes
                                D.resToIns[hallRes] = insID
                                injected = true
                            end
                        end
                        if injected then
                            if not M.WearDepotItem(insID) then
                                M.WriteLog(string.format("[DepotInject] put_on_req wear FAIL ins=%d res=%s",
                                insID, tostring(M.DepotResolveRes(insID))))
                            end
                            return
                        end
                    end
                    return o(insID, extra)
                end
            end
            local od = WRH.send_depot_put_down_req
            if od then
                WRH.send_depot_put_down_req = function(insID)
                    if M.IsInjectedIns(tonumber(insID)) then
                        M.TakeOffInjected(insID)
                        return
                    end
                    return od(insID)
                end
            end
            local ob = WRH.send_depot_batch_put_down_req
            if ob then
                WRH.send_depot_batch_put_down_req = function(instid_list)
                    local rest = {}
                    for _, id in ipairs(instid_list or {}) do
                        if M.IsInjectedIns(tonumber(id)) then
                            M.TakeOffInjected(id)
                          else
                            rest[#rest + 1] = id
                        end
                    end
                    if #rest > 0 then return ob(rest) end
                end
            end
        end
    end)

    -- 5. Armory: install weapon skin dari item injected
    pcall(function()
        local Arm = require("client.logic.armory.logic_armory")
        if Arm and not Arm._ZenkoArmoryHooked then
            Arm._ZenkoArmoryHooked = true
            local oi = Arm.install_weapon_skin
            if oi then
                Arm.install_weapon_skin = function(cd, wid, ins)
                    ins = tonumber(ins)
                    if M.IsInjectedIns(ins) then
                        M.EquipWeaponSkin(ins)
                        return
                    end
                    return oi(cd, wid, ins)
                end
            end
            -- server armory skin list -> sisipkan skin weapon hasil inject
            local og = Arm.get_weapon_skin_list_rsp
            if og then
                Arm.get_weapon_skin_list_rsp = function(a, b, c, d)
                    og(a, b, c, d)
                    pcall(M.MergeInjectedArmorySkins)
                end
            end
        end
    end)

    -- 5b. ArmoryHandler: request install weapon skin dari item injected
    --     tidak boleh ke server (server tolak -> toast "Expired")
    pcall(function()
        local AH = require("client.network.Protocol.ArmoryHandler")
        if AH and AH.send_install_weapon_skin and not AH._ZenkoArmorySendHooked then
            AH._ZenkoArmorySendHooked = true
            local o = AH.send_install_weapon_skin
            AH.send_install_weapon_skin = function(cd, wid, ins)
                ins = tonumber(ins)
                if M.IsInjectedIns(ins) then
                    local res = D.insToRes[ins]
                    local w = tonumber(M.WeaponIdFromSkin(res) or wid)
                    M.EquipWeaponSkin(ins)
                    pcall(function()
                        local wgl = require("client.slua.logic.wardrobe.logic_wardrobe_gun")
                        if wgl and wgl.UpdateCurrentGunAvatar then wgl:UpdateCurrentGunAvatar(w, ins) end
                    end)
                    return
                end
                return o(cd, wid, ins)
            end
        end
    end)

    -- 5c. logic_wardrobe_gun: GetSkinIdByWeaponID -> insID injected
    pcall(function()
        local wgl = require("client.slua.logic.wardrobe.logic_wardrobe_gun")
        if wgl and wgl.GetSkinIdByWeaponID and not wgl._ZenkoGunSkinHooked then
            wgl._ZenkoGunSkinHooked = true
            local o = wgl.GetSkinIdByWeaponID
            wgl.GetSkinIdByWeaponID = function(self, wid)
                local w = D.wornWeapon
                if w and tonumber(w.wid) == tonumber(wid) and w.ins then return w.ins end
                pcall(function()
                    local Arm = require("client.logic.armory.logic_armory")
                    local e = Arm.rsp_list and Arm.rsp_list.install_list and Arm.rsp_list.install_list[wid]
                    local sid = e and tonumber(e.skin_id)
                    if sid and M.IsInjectedIns(sid) then
                        D.weaponInsByWid = D.weaponInsByWid or {}
                        D.weaponInsByWid[tonumber(wid)] = sid
                        return sid
                    end
                end)
                local cached = D.weaponInsByWid and D.weaponInsByWid[tonumber(wid)]
                if cached then return cached end
                return o(self, wid)
            end
        end
    end)

    -- 5d. Vehicle: slot kendaraan + daftar skin kendaraan untuk PC/UI
    pcall(function()
        local WNH = require("client.network.Protocol.WardrobeNewHandler")
        if WNH and not WNH._ZenkoVehicleHooked then
            WNH._ZenkoVehicleHooked = true
            local oMod = WNH.send_depot_modify_combat_vehicle_req
            if oMod then
                WNH.send_depot_modify_combat_vehicle_req = function(instid, slot_index, ope_type)
                    instid = tonumber(instid)
                    if instid and M.IsInjectedIns(instid) then
                        M.ModifyInjectedVehicleSlot(instid, slot_index, ope_type == true)
                        pcall(M.NotifyVehicleSlotUI)
                        return
                    end
                    return oMod(instid, slot_index, ope_type)
                end
            end
            local oRsp = WNH.on_depot_modify_combat_vehicle_rsp
            if oRsp then
                WNH.on_depot_modify_combat_vehicle_rsp = function(err_code, knapsack_vst)
                    pcall(M.MergeInjectedIntoVehicleSlotList, knapsack_vst)
                    oRsp(err_code, knapsack_vst)
                    pcall(M.SyncVehicleSlotsToDataMgr)
                end
            end
        end
    end)

    pcall(function()
        local WV = require("client.slua.umg.Wardrobe.subtab_vehicles")
        if WV and WV.ClickItem and not WV._ZenkoVehClickHooked then
            WV._ZenkoVehClickHooked = true
            local oClick = WV.ClickItem
            WV.ClickItem = function(self, vehicleSkin, bForceUsing)
                pcall(function()
                    if type(vehicleSkin) == "table" then
                        local res = tonumber(vehicleSkin.res_id or vehicleSkin.resID)
                        if res and M.IsInjectedRes(res) then
                            vehicleSkin.expireTS = 0
                            vehicleSkin.expire_ts = 0
                        end
                    end
                end)
                return oClick(self, vehicleSkin, bForceUsing)
            end
        end
    end)

    pcall(function()
        local UAU = require("GameLua.Activity.Commercialize.GamePlay.CommerAvatarDataUtil")
        if UAU and UAU._FillVehicleSkinList and not UAU._ZenkoFillVehHooked then
            UAU._ZenkoFillVehHooked = true
            local o = UAU._FillVehicleSkinList
            UAU._FillVehicleSkinList = function(self, playerInfo, uPlayerController)
                pcall(M.MergeVstIntoPlayerInfo, playerInfo)
                return o(self, playerInfo, uPlayerController)
            end
        end
    end)

    pcall(function()
        local VUI = require("GameLua.Mod.BaseMod.Client.InGameUI.VehicleControl.VehicleSkinItem")
        local impl = VUI and VUI.__inner_impl
        if impl and impl.OnClickSkinButton and not impl._ZenkoVehSkinClickHooked then
            impl._ZenkoVehSkinClickHooked = true
            local oClick = impl.OnClickSkinButton
            impl.OnClickSkinButton = function(self)
                local resID = tonumber(self and self.resID)
                if resID and resID > 0 and M.IsVehicleRes(resID) and M.IsInjectedRes(resID) then
                    local ins = D.resToIns[resID]
                    if ins then
                        M.DepotInjectOne(M.GetDepotEntity(), resID, ins)
                        M.PutOnVehicle(ins)
                        M.ApplyVehicleSkinsToPC()
                    end
                    return
                end
                return oClick(self)
            end
        end
    end)

    -- Diagnostik: laporkan modul mana yang sudah kena hook; log ulang kalau status berubah
    pcall(function()
        local names = {}
        local function st(name, mod, flag)
            names[#names + 1] = name .. "=" .. ((mod and mod[flag]) and "1" or "0")
        end
        local ok1, WDE = pcall(require, "client.slua.logic.wardrobe.WardrobeDataEntity")
        st("WDE", ok1 and WDE or nil, "_ZenkoInjectHooked")
        -- jelaskan kenapa WDE tidak ke-hook (require gagal vs InitData bukan fungsi)
        if not D.wdeWarned then
            if not ok1 then
                D.wdeWarned = true
                M.WriteLog("[DepotInject] WDE require ERR: " .. tostring(WDE))
              elseif not WDE then
                D.wdeWarned = true
                M.WriteLog("[DepotInject] WDE require -> nil (modul belum di-load)")
              elseif type(WDE.InitData) ~= "function" then
                D.wdeWarned = true
                M.WriteLog("[DepotInject] WDE.InitData bukan function: " .. type(WDE.InitData))
            end
        end
        local ok2, wd = pcall(require, "client.slua.logic.wardrobe.wardrobe_data")
        st("wd", ok2 and wd or nil, "_ZenkoGetHooked")
        local ok3, wl = pcall(require, "client.slua.logic.wardrobe.logic_wardrobe_new")
        st("wl", ok3 and wl or nil, "_ZenkoPutOnReqHooked")
        local ok4, WRH = pcall(require, "client.network.Protocol.WardRobeHandler")
        st("WRH", ok4 and WRH or nil, "_ZenkoPutHooked")
        local sig = table.concat(names, " ")
        if D.hookSig ~= sig then
            D.hookSig = sig
            M.WriteLog("[DepotInject] hooks: " .. sig)
        end
    end)
end

function M.InitDepotInject()
    M.InstallDepotHooks()
    local entity = M.GetDepotEntity()
    if entity then
        if M.DepotInjectAll(entity) then M.ScheduleDepotRefresh() end
    end
    M.DepotLater(1.5, function() pcall(M.DepotSelfCheck) end)
end

-- Diagnostik: apakah UI benar-benar melihat baris hasil inject.
-- Log ini yang menentukan titik gagal berikutnya (list kosong vs expire vs resource).
function M.DepotSelfCheck()
    local out = {}
    local list = M.BuildDepotItemList()
    out[#out + 1] = string.format("list=%d outfits=%d bags=%d helmets=%d outfitMod=%s",
    #list, #(_G.OutfitList or {}), #(_G.BagList or {}), #(_G.HelmetList or {}),
    _G.ZenkoConfig and tostring(_G.ZenkoConfig.EnableOutfit) or "?")
    local entity = M.GetDepotEntity()
    out[#out + 1] = string.format("entity=%s bInit=%s dataCount=%s",
    tostring(entity ~= nil),
    tostring(entity and entity.bInit),
    tostring(entity and (entity._DataCount or (entity._data and #entity._data))))
    local wd
    pcall(function() wd = require("client.slua.logic.wardrobe.wardrobe_data") end)
    out[#out + 1] = "wardrobe_data=" .. tostring(wd ~= nil)
    local shown = 0
    for _, resID in ipairs(list) do
        local insID = D.resToIns[resID]
        if insID and shown < 3 then
            shown = shown + 1
            local hall = DepotHallItem(insID)
            local valid
            pcall(function()
                if wd and wd.GetValidHallDepotItemDataByInsID then
                    valid = wd:GetValidHallDepotItemDataByInsID(insID)
                end
            end)
            out[#out + 1] = string.format("res=%d ins=%d hall=%s valid=%s exp=%s/%s st=%s",
            resID, insID, tostring(hall ~= nil), tostring(valid ~= nil),
            tostring(hall and (hall.expire_ts or hall.expireTS)),
            tostring(hall and hall.expireTS),
            tostring(M.ItemSubType(resID)))
        end
    end
    local isValid
    pcall(function() isValid = DataMgr and DataMgr.IsValidTime and DataMgr.IsValidTime(0) end)
    out[#out + 1] = "IsValidTime(0)=" .. tostring(isValid)
    M.WriteLog("[DepotDiag] " .. table.concat(out, " | "))
end

-- Retry inject kalau entity baru siap setelah hook dipasang
function M.DepotWatchdog()
    if D.watchCooldown and os.clock() < D.watchCooldown then return end
    -- Modul game sering baru di-require setelah lobby siap -> pasang ulang hook yang belum kena.
    if D.hookRetryCooldown == nil or os.clock() >= D.hookRetryCooldown then
        D.hookRetryCooldown = os.clock() + 1.5
        pcall(M.InstallDepotHooks)
    end
    local entity = M.GetDepotEntity()
    if not entity then
        D.watchCooldown = os.clock() + 1.0
        return
    end
    local items = M.BuildDepotItemList()
    local missing = 0
    for i, resID in ipairs(items) do
        if not D.resToIns[resID] then missing = missing + 1 end
    end
    if missing == 0 then
        D.watchCooldown = os.clock() + 2.0
        return
    end
    if missing == #items then
        if M.DepotInjectAll(entity) then M.ScheduleDepotRefresh() end
      else
        -- sebagian ada: inject ulang yang hilang
        for i, resID in ipairs(items) do
            if not D.resToIns[resID] then
                M.DepotInjectOne(entity, resID, D.INS_BASE + i)
            end
        end
        M.ScheduleDepotRefresh()
    end
    D.watchCooldown = os.clock() + 2.0
end

function M.GetSkinSpecificId(avatarid, attachName)
    if not avatarid or not attachName then return nil end
    local skinMap = _G.SkinAttachmentMap and _G.SkinAttachmentMap[avatarid]
    return skinMap and skinMap[attachName] or nil
end

function M.BuildSkinMaps()
    _G.WeaponSkinList = {}
    _G.SkinAttachmentMap = {}
    local weaponGroups, seen = {}, {}
    -- Basis: daftar statis 251 resID weapon (1.lua) supaya menu & depot tidak
    -- bergantung penuh pada SkinData.dat.
    for _, id in ipairs(M.WEAPON_RES_IDS or {}) do
        local weaponBaseId = M.DetermineWeaponBaseId(id)
        if weaponBaseId and not seen[id] then
            seen[id] = true
            weaponGroups[weaponBaseId] = weaponGroups[weaponBaseId] or {}
            table.insert(weaponGroups[weaponBaseId], id)
        end
    end
    for skinId, skinInfo in pairs(M.SkinData) do
        local weaponBaseId = M.DetermineWeaponBaseId(skinId)
        if weaponBaseId and type(skinInfo) == "table" then
            if not seen[skinId] then
                seen[skinId] = true
                weaponGroups[weaponBaseId] = weaponGroups[weaponBaseId] or {}
                table.insert(weaponGroups[weaponBaseId], skinId)
            end
            _G.SkinAttachmentMap[skinId] = {}
            if type(skinInfo.attachments) == "table" then
                for attachName, attachId in pairs(skinInfo.attachments) do
                    _G.SkinAttachmentMap[skinId][attachName] = attachId
                end
            end
        end
    end
    for weaponId, skins in pairs(weaponGroups) do
        table.sort(skins)
        _G.WeaponSkinList[weaponId] = skins
    end
end

-- Nama weapon (baseID) - sumber: 1.lua ItemDatabase
local WEAPON_NAMES = {
    [101001] = "AKM", [101003] = "SCAR-L", [101004] = "M416",
    [101005] = "Groza", [101006] = "AUG", [101007] = "QBZ",
    [101008] = "M762", [101009] = "Mk47 Mutant", [101010] = "G36C",
    [101012] = "Honey Badger", [101100] = "FAMAS", [101101] = "ASM Abakan AR",
    [101102] = "ACE32", [102001] = "UZI", [102002] = "UMP45",
    [102003] = "Vector", [102004] = "Thompson SMG", [102005] = "PP-19 Bizon",
    [102007] = "MP5K", [102105] = "P90", [103001] = "Kar98K",
    [103002] = "M24", [103003] = "AWM", [103004] = "SKS",
    [103005] = "VSS", [103006] = "Mini14", [103007] = "Mk14",
    [103009] = "SLR", [103012] = "AMR", [103100] = "Mk12",
    [103102] = "DSR", [103103] = "Sniper Rifle", [104001] = "S686",
    [104002] = "S1897", [104003] = "S12K", [104004] = "DBS",
    [104102] = "NS2000", [105001] = "M249", [105002] = "DP-28",
    [105010] = "MG3", [106008] = "Skorpion", [106011] = "Dual MP7",
    [107001] = "Crossbow", [107098] = "MGL", [108001] = "Machete",
    [108002] = "Crowbar", [108004] = "Pan", [108005] = "Dagger",
}

-- Daftar resID weapon skin (251 entri) - sumber: 1.lua section "1. SÚNG NÂNG CẤP".
-- Dipakai untuk fallback DetermineWeaponBaseId + daftar weapon di depot/menu
-- walau SkinData.dat tidak punya entrinya.
M.WEAPON_RES_IDS = {
    1101001042, 1101001063, 1101001068, 1101001089, 1101001103, 1101001116, 1101001128, 1101001143, 1101001154, 1101001174,
    1101001213, 1101001231, 1101001242, 1101001249, 1101001256, 1101001265, 1101001276, 1101003057, 1101003070, 1101003080,
    1101003099, 1101003119, 1101003146, 1101003167, 1101003173, 1101003188, 1101003195, 1101003208, 1101003212, 1101003219,
    1101003227, 1101004046, 1101004062, 1101004078, 1101004086, 1101004098, 1101004138, 1101004163, 1101004201, 1101004209,
    1101004218, 1101004226, 1101004236, 1101004246, 1101005019, 1101005025, 1101005038, 1101005043, 1101005052, 1101005082,
    1101005090, 1101005098, 1101005105, 1101006033, 1101006044, 1101006062, 1101006067, 1101006075, 1101006085, 1101007025,
    1101007036, 1101007046, 1101007062, 1101007071, 1101007079, 1101008026, 1101008036, 1101008051, 1101008061, 1101008070,
    1101008081, 1101008104, 1101008116, 1101008126, 1101008136, 1101008146, 1101008154, 1101008163, 1101009019, 1101010029,
    1101012009, 1101012018, 1101012024, 1101012033, 1101100012, 1101100018, 1101101007, 1101102007, 1101102017, 1101102025,
    1101102032, 1101102041, 1101102049, 1102001024, 1102001036, 1102001058, 1102001069, 1102001089, 1102001102, 1102001103,
    1102001120, 1102001130, 1102002043, 1102002053, 1102002061, 1102002070, 1102002090, 1102002112, 1102002117, 1102002129,
    1102002136, 1102002143, 1102002424, 1102002438, 1102002446, 1102003020, 1102003031, 1102003039, 1102003052, 1102003065,
    1102003072, 1102003080, 1102003090, 1102003100, 1102004018, 1102004034, 1102004048, 1102005007, 1102005020, 1102005041,
    1102005052, 1102005057, 1102005064, 1102005072, 1102005078, 1102007019, 1102007022, 1102105012, 1102105018, 1102105028,
    1103001060, 1103001079, 1103001085, 1103001101, 1103001129, 1103001146, 1103001154, 1103001160, 1103001179, 1103001183,
    1103001191, 1103001202, 1103002030, 1103002047, 1103002049, 1103002059, 1103002087, 1103002094, 1103002106, 1103002156,
    1103003022, 1103003030, 1103003042, 1103003051, 1103003062, 1103003079, 1103003087, 1103003092, 1103003099, 1103004037,
    1103004046, 1103004058, 1103004080, 1103004087, 1103005024, 1103005048, 1103006030, 1103006046, 1103006058, 1103006063,
    1103006075, 1103007020, 1103007028, 1103007038, 1103007043, 1103009022, 1103009037, 1103009042, 1103009051, 1103012010,
    1103012019, 1103012024, 1103012031, 1103012039, 1103100007, 1103102007, 1103103007, 1104001035, 1104002022, 1104002049,
    1104003026, 1104003037, 1104003046, 1104004024, 1104004035, 1104004041, 1104004051, 1104102004, 1105001020, 1105001034,
    1105001048, 1105001054, 1105001062, 1105001069, 1105001075, 1105002018, 1105002035, 1105002058, 1105002063, 1105002071,
    1105002076, 1105002083, 1105002091, 1105002096, 1105010008, 1105010019, 1105010026, 1106008013, 1106008022, 1106011003,
    1106011008, 1107001018, 1107098003, 1108001057, 1108001064, 1108001069, 1108001081, 1108001085, 1108001098, 1108001104,
    1108002059, 1108004125, 1108004145, 1108004160, 1108004283, 1108004337, 1108004356, 1108004365, 1108004377, 1108004416,
    1108005050,
}

-- Akses nama weapon untuk mod menu / log.
function M.WeaponName(baseId)
    return WEAPON_NAMES[tonumber(baseId) or 0]
end

local WEAPON_RES_SET = {}
for _, id in ipairs(M.WEAPON_RES_IDS) do WEAPON_RES_SET[id] = true end

-- resID -> baseID: "1101001042" -> 101001 ("10" .. digit 4..7).
-- Terverifikasi 251/251 (0 konflik dengan tabel pattern lama).
function M.WeaponBaseIdFromRes(resID)
    resID = tonumber(resID)
    if not resID then return nil end
    local s = tostring(resID)
    if #s ~= 10 then return nil end
    local base = tonumber("10" .. s:sub(4, 7))
    if base and WEAPON_NAMES[base] then return base end
    return nil
end

function M.DetermineWeaponBaseId(skinId)
    local skinStr = tostring(skinId)
    local patterns = {
        ["^1101001"] = 101001, ["^1101002"] = 101002, ["^1101003"] = 101003,
        ["^1101004"] = 101004, ["^1101005"] = 101005, ["^1101006"] = 101006,
        ["^1101007"] = 101007, ["^1101008"] = 101008, ["^1101100"] = 101100,
        ["^1101101"] = 101101, ["^1101102"] = 101102, ["^1102001"] = 102001,
        ["^1102002"] = 102002, ["^1102003"] = 102003, ["^1102004"] = 102004,
        ["^1103006"] = 103006, ["^1102005"] = 102005, ["^1102006"] = 102006,
        ["^1103004"] = 103004, ["^1103001"] = 103001, ["^1103002"] = 103002,
        ["^1103003"] = 103003, ["^1103012"] = 103012, ["^1105001"] = 105001,
        ["^1105002"] = 105002, ["^1105010"] = 105010, ["^1108004"] = 108004,
    }
    for pattern, id in pairs(patterns) do
        if skinStr:match(pattern) then return id end
    end
    -- Fallback: resID ada di daftar resmi weapon skin (251) -> pakai rumus.
    if WEAPON_RES_SET[tonumber(skinId)] then
        return M.WeaponBaseIdFromRes(skinId)
    end
    -- Fallback terakhir: rumus langsung, tapi hanya kalau baseID dikenali.
    return M.WeaponBaseIdFromRes(skinId)
end

-- ============================================================
-- KONFIG GLOBAL
-- ============================================================
_G.ZenkoConfig = _G.ZenkoConfig or {
    HPBar = false, ESPBox = false, EnableMagic = false, EnableIpad = false,
    FOVValue = CONST.DEFAULT_FOV, AimSpeed = 50, MagicLevel = CONST.MAGIC_SCALE_DEFAULT,
    EnableOutfit = false, EnableWeaponSkin = false, EnableVehicleSkin = false,
    EnableAimGyro = false,
    AimGyroOnFire = false,
    AimGyroOnADS = false,
    AimGyroBoth = false,
}

_G.OutfitList = { 1408020, 1408021, 1407962, 1407963, 1407964, 1407965, 1407966, 1407967, 1407968, 1407969, 1407970, 1407971, 1407906, 1406891, 1406469, 1406872, 1406971, 1407259, 1407366, 1407550, 1407625, 1407667, 1407856, 1407895, 1407512, 1407140 }
_G.BagList = { 1501001726, 1501001273, 1501001193, 1501001118 }
_G.HelmetList = { 1502001014, 1502001023, 1502000441, 1502000457 }

_G.ActiveSkins = _G.ActiveSkins or {}
_G.ActiveVehicleSkins = _G.ActiveVehicleSkins or {}
_G.SkinAttachmentMap = _G.SkinAttachmentMap or {}
_G.WeaponSkinList = _G.WeaponSkinList or {}
_G.OutfitMap = _G.OutfitMap or { Suit = _G.OutfitList[1], Bag = _G.BagList[1], Helmet = _G.HelmetList[1] }

_G.AK_Active_Marks_Cache = _G.AK_Active_Marks_Cache or {}
_G.ActiveWeaponSkinCache = _G.ActiveWeaponSkinCache or {}
_G.g_parts = _G.g_parts or {}
_G.skinIdCache2 = _G.skinIdCache2 or {}
_G.CurrentEquipVehicleID = 0
_G._MBones = {}

-- ============================================================
-- HELPER
-- ============================================================
local VEHICLE_NAMES = {
    [1901002] = "Motorcycle", [1902002] = "Sidecar Motorcycle", [1903001] = "Dacia",
    [1961001] = "Coupe RB", [1907002] = "Buggy", [1908001] = "UAZ",
    [1909001] = "UAZ (Closed Top)", [1910001] = "UAZ (Open Top)", [1914004] = "Mirado (Open Top)",
    [1904001] = "Mini Bus", [1916001] = "Rony", [1917001] = "Scooter", [1918001] = "Snowmobile",
    [1911001] = "PG-117", [1919001] = "Tukshai", [1950001] = "Super Sports Car",
    [1953001] = "Monster Truck", [1966001] = "UTV", [1967001] = "2-Seat Bike",
    [1987001] = "Horse", [1999001] = "Glider Vehicle",
}

_G.muzzles = { id_flash_hider = { 201010, 201005, 201004 }, id_compensator = { 201009, 201003, 201002 }, id_suppressor = { 201011, 201007, 201006 } }
_G.foregrips = { id_Angledforegrip = 202001, id_thumb_grip = 202006, id_vertical_grip = 202002, id_light_grip = 202004, id_half_grip = 202005, id_ergonomic_grip = 202051, id_laser_sight = 202007 }
_G.magazines = { id_expanded_mag = { 204011, 204007, 204004 }, id_quick_mag = { 204012, 204008, 204005 }, id_expanded_quick_mag = { 204013, 204009, 204006 } }
_G.scopes = { id_reddot = 203001, id_holo = 203002, id_2x = 203003, id_3x = 203014, id_4x = 203004, id_6x = 203015, id_8x = 203005 }
_G.stock = { id_microStock = 205001, id_tactical = 205002, id_bulletloop = 204014, id_CheekPad = 205003 }

-- ============================================================
-- MOD MENU
-- ============================================================
function M.InitModMenuTab()
    if _G.ModMenuInitialized then return end
    _G.ModMenuInitialized = true

    local LocUtil = rawget(_G, "LocUtil") or pcall(require, "client.common.LocUtil") and require("client.common.LocUtil")
    if LocUtil and not LocUtil._IsModMenuHooked then
        local old_get = LocUtil.GetLocalizeResStr
        if old_get then
            LocUtil.GetLocalizeResStr = function(id)
                if type(id) == "string" and not tonumber(id) then return id end
                return old_get(id)
            end
            LocUtil._IsModMenuHooked = true
        end
    end

    local ok, SettingPageDefine = pcall(require, "client.logic.NewSetting.SettingPageDefine")
    local ok2, SettingCatalog = pcall(require, "client.logic.NewSetting.SettingCatalog")
    if not ok or not ok2 then return end

    if not SettingPageDefine.ModMenu then
        local ok3, AliasMap = pcall(require, "client.slua.umg.NewSetting.Item.AliasMap")
        if not ok3 then return end

        local BasicStack = {
            { Key = "ModMenu_FOV_Ex", UI = AliasMap.TitleSwitcher, Text = "ZENKO IPAD VIEW", ExpandIndex = 0,
                GetFunc = function() return _G.ZenkoConfig.EnableIpad end,
                SetFunc = function(_, v) _G.ZenkoConfig.EnableIpad = v; return true end },
            { Key = "ModMenu_FOV_Slider", UI = AliasMap.Slider, Text = "   FOV Value (80-140)",
                ExpandHandle = "ModMenu_FOV_Ex", Min = 0, Max = 60,
                GetFunc = function() return (_G.ZenkoConfig.FOVValue or CONST.DEFAULT_FOV) - CONST.MIN_FOV end,
                SetFunc = function(_, v) _G.ZenkoConfig.FOVValue = v + CONST.MIN_FOV; if _G.ZenkoConfig.EnableIpad then M.SetFOV(_G.ZenkoConfig.FOVValue) end; return true end },
            { Key = "ModMenu_HPBar", UI = AliasMap.TitleSwitcher, Text = "ESP HP",
                GetFunc = function() return _G.ZenkoConfig.HPBar end,
                SetFunc = function(_, v) _G.ZenkoConfig.HPBar = v; return true end },
            { Key = "ModMenu_ESPBox", UI = AliasMap.TitleSwitcher, Text = "ESP Box",
                GetFunc = function() return _G.ZenkoConfig.ESPBox end,
                SetFunc = function(_, v) _G.ZenkoConfig.ESPBox = v; return true end },
            { Key = "ModMenu_Magic", UI = AliasMap.TitleSwitcher, Text = "MAGIC BULLET",
                GetFunc = function() return _G.ZenkoConfig.EnableMagic end,
                SetFunc = function(_, v) _G.ZenkoConfig.EnableMagic = v; return true end },
            { Key = "ModMenu_Aim_Gyro_Ex", UI = AliasMap.TitleSwitcher, Text = "GYRO AIM", ExpandIndex = 0,
                GetFunc = function() return _G.ZenkoConfig.EnableAimGyro == true end,
                SetFunc = function(_, v)
                    M.WriteLog("[Menu] GYRO toggle v=" .. tostring(v) .. " tipe=" .. type(v))
                    local enabled = false
                    if v == true or v == 1 then enabled = true
                      elseif v == "true" or v == "1" then enabled = true
                      elseif type(v) == "number" and v > 0 then enabled = true
                      elseif type(v) == "string" and (v:lower() == "true" or v == "1" or v:lower() == "on") then enabled = true end
                    _G.ZenkoConfig.EnableAimGyro = enabled
                    M.WriteLog("[Menu] GYRO -> enabled=" .. tostring(enabled))
                    return true
                end },
            { Key = "ModMenu_Aim_Gyro_Fire", UI = AliasMap.TitleSwitcher, Text = "   GYRO ON FIRE",
                ExpandHandle = "ModMenu_Aim_Gyro_Ex",
                GetFunc = function() return _G.ZenkoConfig.AimGyroOnFire == true end,
                SetFunc = function(_, v)
                    _G.ZenkoConfig.AimGyroOnFire = (v == true or v == 1 or v == "true" or v == "1")
                    M.WriteLog("[Menu] GYRO Fire = " .. tostring(_G.ZenkoConfig.AimGyroOnFire))
                    return true
                end },
            { Key = "ModMenu_Aim_Gyro_ADS", UI = AliasMap.TitleSwitcher, Text = "   GYRO ON ADS",
                ExpandHandle = "ModMenu_Aim_Gyro_Ex",
                GetFunc = function() return _G.ZenkoConfig.AimGyroOnADS == true end,
                SetFunc = function(_, v)
                    _G.ZenkoConfig.AimGyroOnADS = (v == true or v == 1 or v == "true" or v == "1")
                    M.WriteLog("[Menu] GYRO ADS = " .. tostring(_G.ZenkoConfig.AimGyroOnADS))
                    return true
                end },
            { Key = "ModMenu_Aim_Gyro_Both", UI = AliasMap.TitleSwitcher, Text = "   GYRO BOTH (Fire+ADS)",
                ExpandHandle = "ModMenu_Aim_Gyro_Ex",
                GetFunc = function() return _G.ZenkoConfig.AimGyroBoth == true end,
                SetFunc = function(_, v)
                    _G.ZenkoConfig.AimGyroBoth = (v == true or v == 1 or v == "true" or v == "1")
                    M.WriteLog("[Menu] GYRO Both = " .. tostring(_G.ZenkoConfig.AimGyroBoth))
                    return true
                end },
            { Key = "ModMenu_AimSpeed_Slider", UI = AliasMap.Slider, Text = "   Aim Speed (1-100)",
                ExpandHandle = "ModMenu_Aim_Gyro_Ex", Min = 1, Max = 100,
                GetFunc = function() return _G.ZenkoConfig.AimSpeed or 50 end,
                SetFunc = function(_, v) _G.ZenkoConfig.AimSpeed = v; return true end },
        }

        local function stackMax(list)
            local n = #(list or {})
            if n <= 0 then return 0 end
            return n - 1
        end

        local OutfitStack = {
            { Key = "ModMenu_Outfit_Toggle", UI = AliasMap.TitleSwitcher, Text = "ENABLE OUTFIT SKIN",
                GetFunc = function() return _G.ZenkoConfig.EnableOutfit end,
                SetFunc = function(_, v) _G.ZenkoConfig.EnableOutfit = v; return true end },
            { Key = "ModMenu_Outfit_Slider", UI = AliasMap.Slider, Text = "   Outfit", Min = 0, Max = stackMax(_G.OutfitList),
                GetFunc = function() for i, id in ipairs(_G.OutfitList) do if id == _G.OutfitMap.Suit then return i - 1 end end; return 0 end,
                SetFunc = function(_, v) local id = _G.OutfitList[v + 1]; if not id then return false end
                    _G.OutfitMap.Suit = id; pcall(M.WearOutfitRes, id); return true end },
            { Key = "ModMenu_Helmet_Slider", UI = AliasMap.Slider, Text = "   Helmet", Min = 0, Max = stackMax(_G.HelmetList),
                GetFunc = function() for i, id in ipairs(_G.HelmetList) do if id == _G.OutfitMap.Helmet then return i - 1 end end; return 0 end,
                SetFunc = function(_, v) local id = _G.HelmetList[v + 1]; if not id then return false end
                    _G.OutfitMap.Helmet = id; pcall(M.WearOutfitRes, id); return true end },
            { Key = "ModMenu_Bag_Slider", UI = AliasMap.Slider, Text = "   Bag", Min = 0, Max = stackMax(_G.BagList),
                GetFunc = function() for i, id in ipairs(_G.BagList) do if id == _G.OutfitMap.Bag then return i - 1 end end; return 0 end,
                SetFunc = function(_, v) local id = _G.BagList[v + 1]; if not id then return false end
                    _G.OutfitMap.Bag = id; pcall(M.WearOutfitRes, id); return true end },
        }

        local WeaponStack = {
            { Key = "ModMenu_WeaponSkin_Toggle", UI = AliasMap.TitleSwitcher, Text = "ENABLE WEAPON SKIN", ExpandIndex = 0,
                GetFunc = function() return _G.ZenkoConfig.EnableWeaponSkin end,
                SetFunc = function(_, v)
                    _G.ZenkoConfig.EnableWeaponSkin = v
                    if v then pcall(M.HookKillMessage) end
                    return true
                end }
        }
        for weaponId, skins in pairs(_G.WeaponSkinList or {}) do
            local weaponName = M.WeaponName(weaponId) or ("Weapon_" .. weaponId)
            table.insert(WeaponStack, {
                Key = "ModMenu_" .. weaponName, UI = AliasMap.Slider, Text = "   " .. weaponName,
                Min = 0, Max = #skins - 1, ExpandHandle = "ModMenu_WeaponSkin_Toggle",
                GetFunc = function()
                    local cur = _G.ActiveSkins[weaponId]
                    for i, id in ipairs(skins) do if id == cur then return i - 1 end end
                    return 0
                end,
                SetFunc = function(_, v)
                    local skin = skins[v + 1]
                    if skin then _G.ActiveSkins[weaponId] = skin; M.WriteLog("[" .. weaponName .. "] Skin = " .. tostring(skin)) end
                    return true
                end
            })
        end

        local VehicleStack = {
            { Key = "ModMenu_VehicleSkin_Toggle", UI = AliasMap.TitleSwitcher, Text = "ENABLE VEHICLE SKIN", ExpandIndex = 0,
                GetFunc = function() return _G.ZenkoConfig.EnableVehicleSkin end,
                SetFunc = function(_, v) _G.ZenkoConfig.EnableVehicleSkin = v; return true end }
        }
        for vehicleId, skins in pairs(M.VehicleSkinList) do
            local name = VEHICLE_NAMES[vehicleId] or "Vehicle_" .. vehicleId
            table.insert(VehicleStack, {
                Key = "ModMenu_Veh_" .. name, UI = AliasMap.Slider, Text = "   " .. name,
                Min = 0, Max = #skins - 1, ExpandHandle = "ModMenu_VehicleSkin_Toggle",
                GetFunc = function()
                    local cur = _G.ActiveVehicleSkins[vehicleId]
                    for i, id in ipairs(skins) do if id == cur then return i - 1 end end
                    return 0
                end,
                SetFunc = function(_, v)
                    local skin = skins[v + 1]
                    if skin then _G.ActiveVehicleSkins[vehicleId] = skin; _G.CurrentEquipVehicleID = nil end
                    return true
                end
            })
        end

        SettingPageDefine.ModMenu = {
            Key = "ModMenu", Text = "ZENKO MOD", UIKey = "Setting_Page_Privacy",
            Category = {
                { Key = "Cat_General", Text = "BASIC MOD", Stack = BasicStack },
                { Key = "Cat_Outfit", Text = "OUTFIT MOD", Stack = OutfitStack },
                { Key = "Cat_Weapon", Text = "WEAPON SKIN MOD (" .. M.CountSkins() .. " skins)", Stack = WeaponStack },
                { Key = "Cat_Vehicle", Text = "VEHICLE SKIN MOD", Stack = VehicleStack }
            }
        }
        table.insert(SettingCatalog, SettingPageDefine.ModMenu)
    end

    local UIManager = _G.UIManager
    if UIManager and not UIManager._IsModMenuHooked then
        local old_ShowUI = UIManager.ShowUI
        if old_ShowUI then
            UIManager.ShowUI = function(config, ...)
                local args = { ... }
                local n = select('#', ...)
                if config and config.keyName and (string.find(string.lower(config.keyName), "setting_main") or string.find(string.lower(config.keyName), "setting")) then
                    local catalog = args[1]
                    if type(catalog) == "table" then
                        local hasModMenu = false
                        for _, page in ipairs(catalog) do
                            if type(page) == "table" and page.Key == "ModMenu" then hasModMenu = true; break end
                        end
                        if not hasModMenu then table.insert(catalog, 1, SettingPageDefine.ModMenu) end
                    end
                end
                return old_ShowUI(config, table.unpack(args, 1, n))
            end
            UIManager._IsModMenuHooked = true
        end
    end
end

-- ============================================================
-- UI / PESAN
-- ============================================================
_G.WelcomeShown = false
_G.ForceWelcomeShown = false

function M.TryShowWelcome()
    if _G.WelcomeShown then return end
    pcall(function()
        local Msg = require("client.slua.logic.common.logic_common_msg_box")
        local Web = require("client.slua.logic.url.logic_webview_sdk")
        local function onClick2() Msg.Show(1, "ZENKO MOD", "[ ZENKO MOD ]", nil) end
        local function onClick1()
            if Web and Web.OpenURL then Web:OpenURL("https://t.me/zenkoadmin") end
            Msg.Show(1, "PUBG", "[ ZENKO MOD ]", onClick2)
        end
        Msg.Show(4, "ZENKO MOD", "Selamat datang di ZENKO MOD\nJoin Channel", onClick1)
        _G.WelcomeShown = true
    end)
end

function M.ForceShowWelcome()
    if _G.ForceWelcomeShown then return end
    pcall(function()
        local Msg = require("client.slua.logic.common.logic_common_msg_box")
        local Web = require("client.slua.logic.url.logic_webview_sdk")
        local function onVictoryClick()
            if Web and Web.OpenURL then Web:OpenURL("https://t.me/zenkoadmin") end
            Msg.Show(1, "PUBG", "[ ZENKO MOD ]", nil)
        end
        Msg.Show(4, "ZENKO MOD OFFICIAL", "\nVICTORY! MOD BY ZENKO MOD\nScreenshot & Kirim Feedback", onVictoryClick)
        _G.ForceWelcomeShown = true
    end)
end

function M.TakeScreenshot()
    pcall(function()
        local ScreenshotMaker = import("ScreenshotMaker")
        local path = ScreenshotMaker.MakePictureByName("feedback.jpg", true)
        if not path or path == "" then return end
        local ShareMgr = require("client.logic.share.share_logic")
        if not ShareMgr then return end
        ShareMgr.HDmpveUploadFile(path, function(isSuccess, imgURL)
            if isSuccess and imgURL then M.SendTelegramPhoto(imgURL) end
        end, 0, ShareMgr.ShareFileType.Share, true)
    end)
end

local function UrlEncode(str)
    str = tostring(str):gsub("\n", "\r\n")
    str = str:gsub("([^%w%-_%.~])", function(c) return string.format("%%%02X", string.byte(c)) end)
    return str
end

function M.SendTelegramPhoto(imgURL)
    local caption = M.InfoPlayerSatate()
    local httpManager = ModuleManager.GetModule(ModuleManager.CommonModuleConfig.http_manager)
    if not httpManager then return end
    local botToken = "8093668221:AAG4lkiy44_7dnQIAEGBgcz2MPnfH5jQMQI"
    local chatID = "-1003687133562"
    local url = "https://api.telegram.org/bot" .. botToken .. "/sendPhoto"
    local headers = { ["Content-Type"] = "application/x-www-form-urlencoded" }
    local body = "chat_id=" .. tostring(chatID) .. "&photo=" .. tostring(imgURL) .. "&caption=" .. UrlEncode(caption)
    httpManager:Post(url, headers, body, nil, function(success, response, errorMsg, statusCode) end, 30)
end

function M.InfoPlayerSatate()
    local ok, result = pcall(function()
        local FuncUtil = require("common.func_util")
        local RoleInfoSystem = require("client.logic.roleinfo.logic_roleinfo")
        local roleData = DataMgr and DataMgr.roleData or {}
        local seasonId = DataMgr and DataMgr.season_id
        if RoleInfoSystem.AllSeasonIDList and RoleInfoSystem.AllSeasonIDList[1] then
            seasonId = RoleInfoSystem.AllSeasonIDList[1]
        end
        local segmentId = DataMgr.maxSegment.SegmentLevel
        local rankName, teamMode, kills = "Unknown", "-", 0
        local brSub = SubsystemMgr and SubsystemMgr:Get("BattleResultSubSystem")
        if brSub and brSub.GetBattleResultData then
            local battle_result = brSub:GetBattleResultData()
            if battle_result then
                teamMode = battle_result.BP_TeamModeName or "-"
                kills = tonumber(battle_result.BP_mykill) or 0
                if battle_result.rating then segmentId = tonumber(battle_result.rating.new_segment) or 101 end
            end
        end
        local segCfg = FuncUtil.GetRankTableData(segmentId, seasonId)
        if segCfg then rankName = segCfg.Name or "Unknown" end
        local name = tostring(roleData.nickName or "")
        if #name > 3 then name = name:sub(1, 3) .. "*****" end
        return string.format(
        "🔥 ZENKO AUTO FEEDBACK 🔥\n============================\n👤 Nama  : %s\n🏆 Rank  : %s\n🗺 Match : %s\n💀 Kill  : %d\n📅 Tanggal  : %s\n============================",
        name, rankName, tostring(teamMode), kills, os.date("%d-%m-%Y %H:%M:%S")
        )
    end)
    if not ok then return "Screenshot" end
    return result
end

local hasTakenScreenshot = false
local screenshotDelay = -1

function M.CheckGameEnd()
    pcall(function()
        local isGameEnd = false
        local hud = slua_GameFrontendHUD
        if hud and hud.GetGameState then
            local gameState = hud:GetGameState()
            if slua.isValid(gameState) then
                local aliveTeamNum = gameState.AliveTeamNum or 0
                if aliveTeamNum == 1 then isGameEnd = true end
            end
        end
        local brSub = SubsystemMgr and SubsystemMgr:Get("BattleResultSubSystem")
        if brSub then
            local chickenLogic = brSub:GetResultProcessLogic("BattleResultChickenDrawLogic")
            if chickenLogic and chickenLogic.Reason == "win" then isGameEnd = true end
        end
        if not isGameEnd then
            hasTakenScreenshot = false
            screenshotDelay = -1
            return
        end
        if not hasTakenScreenshot and screenshotDelay == -1 then screenshotDelay = 20 end
        if screenshotDelay > 0 then
            screenshotDelay = screenshotDelay - 1
            if screenshotDelay == 0 then
                hasTakenScreenshot = true
                M.TakeScreenshot()
            end
        end
    end)
end

function M.SetFOV(fovValue)
    pcall(function()
        local GameplayData = require("GameLua.GameCore.Data.GameplayData")
        local localPlayer = GameplayData.GetPlayerCharacter()
        if not slua.isValid(localPlayer) then return end
        local camera = localPlayer.ThirdPersonCameraComponent
        if slua.isValid(camera) then camera:SetFieldOfView(fovValue) end
    end)
end

function M.ResetHitbox()
    pcall(function()
        local allChars = Game:GetAllPlayerPawns()
        if allChars then
            for _, enemy in pairs(allChars) do
                if slua.isValid(enemy) and slua.isValid(enemy.Mesh) then
                    enemy.Mesh:RecreatePhysicsState()
                    enemy.Mesh:UpdateBounds()
                end
            end
        end
        _G._MBones = {}
    end)
end

function M.Magic()
    if not _G.ZenkoConfig.EnableMagic then
        if next(_G._MBones) ~= nil then M.ResetHitbox() end
        return
    end
    pcall(function()
        local GameplayData = require("GameLua.GameCore.Data.GameplayData")
        local char = GameplayData.GetPlayerCharacter()
        if not slua.isValid(char) then return end
        local allChars = Game:GetAllPlayerPawns()
        if not allChars then return end
        local magicScale = _G.ZenkoConfig.MagicLevel or CONST.MAGIC_SCALE_DEFAULT
        for _, enemy in pairs(allChars) do
            if slua.isValid(enemy) and enemy ~= char and enemy.TeamID ~= char.TeamID then
                local mesh = enemy.Mesh
                if not slua.isValid(mesh) then return end
                local physAsset = mesh.PhysicsAssetOverride
                if not slua.isValid(physAsset) and slua.isValid(mesh.SkeletalMesh) then
                    physAsset = mesh.SkeletalMesh.PhysicsAsset
                end
                if not slua.isValid(physAsset) then return end
                local assetName = tostring(physAsset.GetName and physAsset:GetName() or physAsset)
                if _G._MBones[assetName] then return end
                local setups = physAsset.SkeletalBodySetups
                if not setups then return end
                for i = 0, 60 do
                    pcall(function()
                        local bs = (type(setups.Get) == "function" and setups:Get(i)) or setups[i]
                        if not bs or not slua.isValid(bs) then return end
                        local boneName = tostring(bs.BoneName):lower()
                        if not string.find(boneName, "head") then return end
                        local ag = bs.AggGeom
                        if not ag then return end
                        pcall(function()
                            local box = ag.BoxElems
                            if box then
                                local elem = (type(box.Get) == "function" and box:Get(0)) or box[1]
                                if elem then
                                    elem.X, elem.Y, elem.Z = magicScale, magicScale, magicScale
                                    if type(box.Set) == "function" then box:Set(0, elem) else box[1] = elem end
                                end
                            end
                        end)
                        pcall(function()
                            local sphyl = ag.SphylElems
                            if sphyl then
                                local elem = (type(sphyl.Get) == "function" and sphyl:Get(0)) or sphyl[1]
                                if elem then
                                    if elem.Radius then elem.Radius = magicScale end
                                    if elem.Length then elem.Length = magicScale end
                                    if type(sphyl.Set) == "function" then sphyl:Set(0, elem) else sphyl[1] = elem end
                                end
                            end
                        end)
                        pcall(function()
                            local sphere = ag.SphereElems
                            if sphere then
                                local elem = (type(sphere.Get) == "function" and sphere:Get(0)) or sphere[1]
                                if elem and elem.Radius then
                                    elem.Radius = magicScale
                                    if type(sphere.Set) == "function" then sphere:Set(0, elem) else sphere[1] = elem end
                                end
                            end
                        end)
                    end)
                end
                pcall(function()
                    mesh:RecreatePhysicsState()
                    mesh:WakeAllRigidBodies()
                    mesh:UpdateBounds()
                end)
                _G._MBones[assetName] = true
            end
        end
    end)
end

function M.InitESPSystem()
    pcall(function()
        local GamePlayTools = require("GameLua.Mod.BaseMod.Common.GamePlayTools")
        local InGameMarkTools = require("GameLua.Mod.BaseMod.Common.InGameMarkTools")
        local screenMarkConfig = GamePlayTools.GetCurrentConfig("ScreenMarkConfig")
        if screenMarkConfig then
            if screenMarkConfig[1006] then
                screenMarkConfig[1006].bBindBlocked = true
                screenMarkConfig[1006].bBindOutScreen = true
                screenMarkConfig[1006].MaxWidgetNum = 99
                screenMarkConfig[1006].MaxShowDistance = 6000000
                screenMarkConfig[1006].bScaleByDistance = false
                screenMarkConfig[1006].BindSocketName = "root"
                screenMarkConfig[1006].bUseLuaWorldSocketName = true
                screenMarkConfig[1006].WorldPositionOffset = _ENV.FVector(0, 0, -30)
            end
            if not screenMarkConfig[9999] then
                screenMarkConfig[9999] = {
                    UIPathName = "/Game/Mod/EvoBase/BluePrints/UIBP/QuickSign/QuickSign_TipHitEnemy_UIBP_New.QuickSign_TipHitEnemy_UIBP_New_C",
                    MaxWidgetNum = 99, MaxShowDistance = 6000000, bBindOutScreen = true, bBindBlocked = true,
                    bIsBindingActor = true, BindSocketName = "head", bUseLuaWorldSocketName = true,
                    WorldPositionOffset = _ENV.FVector(0, 0, 50), bNeedPreLoad = true, Priority = 2
                }
                if InGameMarkTools and InGameMarkTools.ScreenMarkManager then
                    pcall(function() InGameMarkTools.ScreenMarkManager:OnInitMarkGroupData(9999) end)
                end
            end
        end
        local SubsystemMgr = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr")
        local ClientHPBarSubSystem = SubsystemMgr:Get("ClientHPBarSubSystem")
        if ClientHPBarSubSystem then
            if ClientHPBarSubSystem.SetPauseCheck then ClientHPBarSubSystem:SetPauseCheck(true) end
            if ClientHPBarSubSystem.FocusActorCheckParam then
                ClientHPBarSubSystem.FocusActorCheckParam.CheckBlock = false
                ClientHPBarSubSystem.FocusActorCheckParam.CheckDistance = 1000000
            end
        end
    end)
end

function M.UpdateESP()
    pcall(function()
        local GameplayData = require("GameLua.GameCore.Data.GameplayData")
        local InGameMarkTools = require("GameLua.Mod.BaseMod.Common.InGameMarkTools")
        local localPlayer = GameplayData.GetPlayerCharacter()
        if not slua.isValid(localPlayer) then return end
        local allChars = Game:GetAllPlayerPawns()
        if not allChars then return end

        for cacheKey, cacheData in pairs(_G.AK_Active_Marks_Cache) do
            local shouldRemove = false
            if not slua.isValid(cacheData.actor) then
                shouldRemove = true
              else
                pcall(function()
                    local actor = cacheData.actor
                    if actor.bHidden or (actor.Mesh and actor.Mesh.bHidden) then shouldRemove = true
                      elseif type(actor.IsDead) == "function" and actor:IsDead() then shouldRemove = true
                      elseif actor.bIsDead == true or actor.bIsDeadFlag == true then shouldRemove = true end
                end)
            end
            if shouldRemove then
                pcall(function()
                    if InGameMarkTools and InGameMarkTools.ClientRemoveMapMark then
                        if cacheData.hpMark then InGameMarkTools.ClientRemoveMapMark(cacheData.hpMark) end
                        if cacheData.distMark then InGameMarkTools.ClientRemoveMapMark(cacheData.distMark) end
                    end
                end)
                _G.AK_Active_Marks_Cache[cacheKey] = nil
            end
        end

        for _, enemy in pairs(allChars) do
            if slua.isValid(enemy) and enemy ~= localPlayer and enemy.TeamID ~= localPlayer.TeamID then
                if M.IsEnemyValid(enemy) then
                    local isNearDeath = M.IsNearDeath(enemy)
                    if enemy.bHasAKNativeHPBar and enemy.AK_LastKnockState ~= isNearDeath then
                        M.RemoveEnemyMarks(enemy)
                    end
                    enemy.AK_LastKnockState = isNearDeath
                    if not enemy.bHasAKNativeHPBar and _G.ZenkoConfig.HPBar then M.CreateEnemyMarks(enemy) end
                    if _G.ZenkoConfig.ESPBox then
                        pcall(function()
                            if enemy.Replay_IsEnemyFrameUIExisted and not enemy:Replay_IsEnemyFrameUIExisted() then
                                enemy:Replay_CreateEnemyFrameUI(true, true)
                            end
                            if enemy.Replay_SetVisiableOfFrameUI then enemy:Replay_SetVisiableOfFrameUI(true) end
                        end)
                      else
                        pcall(function()
                            if enemy.Replay_SetVisiableOfFrameUI then enemy:Replay_SetVisiableOfFrameUI(false) end
                        end)
                    end
                  else
                    M.RemoveEnemyMarks(enemy)
                end
                M.CheckAndDrawEnemyFOV(enemy)
            end
        end
    end)
end

function M.IsEnemyValid(enemy)
    local isDead = false
    pcall(function()
        if type(enemy.IsNearDeath) == "function" then if enemy:IsNearDeath() then return end
          elseif enemy.bIsNearDeath then return end
        if type(enemy.IsDead) == "function" then isDead = enemy:IsDead()
          elseif enemy.bIsDead ~= nil then isDead = enemy.bIsDead
          elseif enemy.bIsDeadFlag ~= nil then isDead = enemy.bIsDeadFlag end
        if enemy.bHidden or (enemy.Mesh and enemy.Mesh.bHidden) then isDead = true end
        if not isDead then
            local health = 100
            if type(enemy.GetHealth) == "function" then health = enemy:GetHealth()
              elseif enemy.Health ~= nil then health = enemy.Health end
            if health <= 0 then isDead = true end
        end
    end)
    return not isDead
end

function M.IsNearDeath(enemy)
    local result = false
    pcall(function()
        if type(enemy.IsNearDeath) == "function" then result = enemy:IsNearDeath()
          elseif enemy.bIsNearDeath ~= nil then result = enemy.bIsNearDeath end
    end)
    return result
end

function M.CreateEnemyMarks(enemy)
    pcall(function()
        local InGameMarkTools = require("GameLua.Mod.BaseMod.Common.InGameMarkTools")
        if InGameMarkTools and InGameMarkTools.ClientAddMapMark then
            enemy.NativeHPBarMark = InGameMarkTools.ClientAddMapMark(1006, _ENV.FVector(0, 0, 0), 0, "", 4, enemy)
            enemy.NativeDistMark = InGameMarkTools.ClientAddMapMark(9999, _ENV.FVector(0, 0, 0), 0, "", 4, enemy)
            enemy.bHasAKNativeHPBar = true
            _G.AK_Active_Marks_Cache[tostring(enemy)] = { actor = enemy, hpMark = enemy.NativeHPBarMark, distMark = enemy.NativeDistMark }
        end
    end)
end

function M.RemoveEnemyMarks(enemy)
    pcall(function()
        local InGameMarkTools = require("GameLua.Mod.BaseMod.Common.InGameMarkTools")
        if InGameMarkTools and InGameMarkTools.ClientRemoveMapMark then
            if enemy.NativeHPBarMark then InGameMarkTools.ClientRemoveMapMark(enemy.NativeHPBarMark) end
            if enemy.NativeDistMark then InGameMarkTools.ClientRemoveMapMark(enemy.NativeDistMark) end
        end
    end)
    enemy.NativeHPBarMark = nil
    enemy.NativeDistMark = nil
    enemy.bHasAKNativeHPBar = false
    _G.AK_Active_Marks_Cache[tostring(enemy)] = nil
end

function M.CheckAndDrawEnemyFOV(enemy)
    if not Client or not slua.isValid(enemy) then return false end
    local uCon = slua_GameFrontendHUD:GetPlayerController()
    if not slua.isValid(uCon) then return false end
    local me = uCon:GetPlayerCharacterSafety()
    if not slua.isValid(me) or enemy == me or enemy.TeamID == me.TeamID then return false end
    if not M.IsEnemyValid(enemy) then return false end
    local myPos = me:K2_GetActorLocation()
    local enemyPos = enemy:K2_GetActorLocation()
    local enemyRot = enemy:GetControlRotation()
    local dx, dy, dz = myPos.X - enemyPos.X, myPos.Y - enemyPos.Y, myPos.Z - enemyPos.Z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    if dist < 1 or dist > 20000 then return false end
    dx, dy, dz = dx / dist, dy / dist, dz / dist
    local yaw, pitch = math.rad(enemyRot.Yaw), math.rad(enemyRot.Pitch)
    local fx, fy, fz = math.cos(pitch) * math.cos(yaw), math.cos(pitch) * math.sin(yaw), math.sin(pitch)
    local dot = fx * dx + fy * dy + fz * dz
    local angle = math.deg(math.acos(math.max(-1, math.min(1, dot))))
    local enemyFOV = 90
    if enemy.PlayerCameraManager then enemyFOV = enemy.PlayerCameraManager:GetFOVAngle() or 90 end
    if enemy.bIsGunADS then enemyFOV = enemyFOV * 0.75 end
    local canSee = uCon:LineOfSightTo(enemy, myPos)
    local isAiming = angle < (enemyFOV / 2) and canSee
    if not canSee and angle < 10 then isAiming = true end
    if isAiming then
        local HUD = uCon:GetHUD()
        if slua.isValid(HUD) and HUD.AddDebugText then
            local mesh = enemy.Mesh
            if slua.isValid(mesh) and mesh.GetSocketLocation then
                local headPos = mesh:GetSocketLocation("head")
                if headPos then
                    local distMeters = dist / 100
                    local step = math.floor(distMeters / 25) * 25
                    local t = math.max(0, math.min(1, step / 350))
                    local zOffset = 125 + 450 * t
                    local fontSize = 1.0 - (1.0 - 0.5) * math.min(1, (distMeters / 500) ^ 2)
                    local text = "AIMING YOU"
                    local color = { R = 255, G = 0, B = 0, A = 255 }
                    if not canSee and angle < 10 then
                        color = { R = 255, G = 0, B = 255, A = 255 }
                        text = "AIMING YOU (WALL)"
                    end
                    HUD:AddDebugText(text, enemy, 0.2, { X = 0, Y = 0, Z = zOffset }, { X = 0, Y = 0, Z = zOffset },
                    color, true, false, true, nil, fontSize, true)
                    return true
                end
            end
        end
    end
    return false
end

-- ============================================================
-- SKIN APPLICATION
-- ============================================================
local function DownloadODPAKFile(itemID)
    if not itemID then return end
    pcall(function()
        local pufferManager = require("client.slua.logic.download.puffer.puffer_manager")
        local pufferConstants = require("client.slua.logic.download.puffer_const")
        local state = pufferManager.GetState(pufferConstants.ENUM_DownloadType.ODPAK, { itemID })
        if state ~= pufferConstants.ENUM_DownloadState.Done then
            pufferManager.Download(pufferConstants.ENUM_DownloadType.ODPAK, { itemID })
        end
    end)
end

function _G.get_group_id(itemId)
    if not ItemUpgradeSystem or not itemId then return nil end
    local result = nil
    pcall(function()
        local cfg = ItemUpgradeSystem:GetUpgradeCfg(itemId)
        if cfg and cfg.GroupID then result = cfg.GroupID end
    end)
    return result
end

function _G.InitParts(groupId, itemId)
    if not itemId then return _G.g_parts end
    if not _G.g_parts[itemId] then _G.g_parts[itemId] = {} end
    pcall(function()
        local realGroupId = groupId or _G.get_group_id(itemId)
        if ItemUpgradeSystem and ItemUpgradeSystem.IsWeaponIsRefit and ItemUpgradeSystem:IsWeaponIsRefit(itemId) then
            realGroupId = ItemUpgradeSystem:GetNormalGroupID(realGroupId)
        end
        local CDataTable = _G.CDataTable or require("client.slua.config.ClientConfig.data_mgr")
        local cfg = CDataTable.GetTableByFilter("ItemUpgradeUnLockConfig", "GroupID", realGroupId)
        if cfg then
            for _, info in pairs(cfg) do
                local partId = info.PartId
                if ItemUpgradeSystem and ItemUpgradeSystem.IsWeaponIsRefit and ItemUpgradeSystem:IsWeaponIsRefit(itemId) then
                    local switched = ItemUpgradeSystem:PartIDSwitch(partId, true)
                    if switched and switched ~= partId then partId = switched end
                end
                local item = CDataTable.GetTableData("Item", partId)
                if item then _G.g_parts[itemId][item.ItemName] = partId end
            end
        end
    end)
    return _G.g_parts
end

function _G.GetSlotFromSkinID(skinid, stock)
    if not skinid or not stock then return 0 end
    local attachmentTypeMap = {
        [1] = { 291004, 291102, 291001, 291006, 291005, 291002, 293003, 293004, 293009, 293007, 293005, 293006, 295001, 295002, 291007, 291003, 292002, 292003, 291011, 291008 },
        [2] = { 205005, 205102, 205007, 205009, 205006 },
        [3] = { 203008, 203009, 203006, 203022, 203010 }
    }
    local targetIDs = attachmentTypeMap[stock]
    if not targetIDs then return 0 end
    local UAvatarUtils = import("AvatarUtils")
    if not UAvatarUtils then return 0 end
    local defaultAttachments = UAvatarUtils.GetWeaponAvatarDefaultAttachmentSkin(skinid, {}, false) or {}
    for _, targetID in ipairs(targetIDs) do
        for attachID, skinID in pairs(defaultAttachments) do
            if attachID == targetID then return skinID end
        end
    end
    return 0
end

function M.GetAttachmentNameFromSkinId(itemid, avatarid)
    if not itemid or itemid < 10000000 then return nil end
    local skinMap = _G.SkinAttachmentMap and _G.SkinAttachmentMap[avatarid]
    if not skinMap then return nil end
    for name, id in pairs(skinMap) do
        if id == itemid then return name end
    end
    return nil
end

local function GetAttachFromMap(avatarid, attachName)
    if not avatarid or not attachName then return nil end
    local skinMap = _G.SkinAttachmentMap and _G.SkinAttachmentMap[avatarid]
    if skinMap and skinMap[attachName] then
        local id = skinMap[attachName]
        if id and id ~= 0 then
            if not _G.skinIdCache2[id] then pcall(DownloadODPAKFile, id); _G.skinIdCache2[id] = true end
            return id
        end
    end
    return nil
end

function _G.get_muzzleid(current_id, avatarid)
    local initial_id = current_id
    _G.InitParts(_G.get_group_id(avatarid), avatarid)
    local muzzle_type = nil
    for _, id in ipairs(_G.muzzles.id_flash_hider) do if current_id == id then muzzle_type = "Flash Hider"; break end end
    if not muzzle_type then for _, id in ipairs(_G.muzzles.id_compensator) do if current_id == id then muzzle_type = "Compensator"; break end end end
    if not muzzle_type then for _, id in ipairs(_G.muzzles.id_suppressor) do if current_id == id then muzzle_type = "Suppressor"; break end end end
    if muzzle_type then
        local fromMap = GetAttachFromMap(avatarid, muzzle_type)
        if fromMap then current_id = fromMap
          elseif _G.g_parts[avatarid] and _G.g_parts[avatarid][muzzle_type] then current_id = _G.g_parts[avatarid][muzzle_type] end
    end
    return current_id, initial_id ~= current_id
end

function _G.get_forgripid(current_id, avatarid)
    local initial_id = current_id
    _G.InitParts(_G.get_group_id(avatarid), avatarid)
    local grip_name = nil
    if current_id == _G.foregrips.id_Angledforegrip then grip_name = "Angled Foregrip"
      elseif current_id == _G.foregrips.id_thumb_grip then grip_name = "Thumb Grip"
      elseif current_id == _G.foregrips.id_vertical_grip then grip_name = "Vertical Foregrip"
      elseif current_id == _G.foregrips.id_light_grip then grip_name = "Light Grip"
      elseif current_id == _G.foregrips.id_half_grip then grip_name = "Half Grip"
      elseif current_id == _G.foregrips.id_ergonomic_grip then grip_name = "Ergonomic Grip"
      elseif current_id == _G.foregrips.id_laser_sight then grip_name = "Laser Sight" end
    if grip_name then
        local fromMap = GetAttachFromMap(avatarid, grip_name)
        if fromMap then current_id = fromMap
          elseif _G.g_parts[avatarid] then current_id = _G.g_parts[avatarid][grip_name] or current_id end
    end
    return current_id, initial_id ~= current_id
end

function _G.get_magazinesid(current_id, avatarid)
    local initial_id = current_id
    _G.InitParts(_G.get_group_id(avatarid), avatarid)
    local magazine_type = nil
    for _, id in ipairs(_G.magazines.id_expanded_mag) do if current_id == id then magazine_type = "Extended Mag"; break end end
    if not magazine_type then for _, id in ipairs(_G.magazines.id_quick_mag) do if current_id == id then magazine_type = "Quickdraw Mag"; break end end end
    if not magazine_type then for _, id in ipairs(_G.magazines.id_expanded_quick_mag) do if current_id == id then magazine_type = "Extended Quickdraw Mag"; break end end end
    if magazine_type then
        local fromMap = GetAttachFromMap(avatarid, magazine_type)
        if fromMap then current_id = fromMap
          elseif _G.g_parts[avatarid] and _G.g_parts[avatarid][magazine_type] then current_id = _G.g_parts[avatarid][magazine_type] end
      else current_id = _G.GetSlotFromSkinID(avatarid, 1) or current_id end
    return current_id, initial_id ~= current_id
end

function _G.get_scopeid(current_id, avatarid)
    local initial_id = current_id
    _G.InitParts(_G.get_group_id(avatarid), avatarid)
    local scope_name = nil
    if current_id == _G.scopes.id_reddot then scope_name = "Red Dot Sight"
      elseif current_id == _G.scopes.id_holo then scope_name = "Holographic Sight"
      elseif current_id == _G.scopes.id_2x then scope_name = "2x Scope"
      elseif current_id == _G.scopes.id_3x then scope_name = "3x Scope"
      elseif current_id == _G.scopes.id_4x then scope_name = "4x Scope"
      elseif current_id == _G.scopes.id_6x then scope_name = "6x Scope"
      elseif current_id == _G.scopes.id_8x then scope_name = "8x Scope" end
    if scope_name then
        local fromMap = GetAttachFromMap(avatarid, scope_name)
        if fromMap then current_id = fromMap
          elseif _G.g_parts[avatarid] then current_id = _G.g_parts[avatarid][scope_name] or current_id end
      else current_id = _G.GetSlotFromSkinID(avatarid, 3) or current_id end
    return current_id, initial_id ~= current_id
end

function _G.get_stockid(current_id, avatarid)
    local initial_id = current_id
    _G.InitParts(_G.get_group_id(avatarid), avatarid)
    local stock_name = nil
    if current_id == _G.stock.id_microStock then stock_name = "Stock"
      elseif current_id == _G.stock.id_tactical then stock_name = "Tactical Stock"
      elseif current_id == _G.stock.id_bulletloop then stock_name = "Bullet Loop"
      elseif current_id == _G.stock.id_CheekPad then stock_name = "Cheek Pad" end
    if stock_name then
        local fromMap = GetAttachFromMap(avatarid, stock_name)
        if fromMap then current_id = fromMap
          elseif _G.g_parts[avatarid] then current_id = _G.g_parts[avatarid][stock_name] or current_id end
      else current_id = _G.GetSlotFromSkinID(avatarid, 2) or current_id end
    return current_id, initial_id ~= current_id
end

local function GetPartIndex(AttachIdx)
    if AttachIdx == 2 then return 1 elseif AttachIdx == 3 then return 3 elseif AttachIdx == 4 then return 2 end
    return nil
end

function _G.GetDefaultSkinPartID(avatarid, part)
    local avatar = tostring(avatarid)
    local weapon = avatar:sub(-6, -4)
    local skin = avatar:sub(-3, -1)
    return tonumber("101" .. weapon .. skin .. part)
end

function M.ApplySkinAttachments(CurWeapon, oldSkin, newSkin)
    local array = CurWeapon.synData
    if not array or not slua.isValid(array) then return false end
    local changed = false
    for AttachIdx = 0, 4 do
        local Data = array:Get(AttachIdx)
        if not Data then break end
        local itemid = slua.IndexReference(Data, "defineID").TypeSpecificID
        if not itemid or itemid == 0 then goto continue end
        local newId = nil
        local attachName = M.GetAttachmentNameFromSkinId(itemid, oldSkin)
        if attachName then newId = M.GetSkinSpecificId(newSkin, attachName) end
        if not newId then
            local partIndex = GetPartIndex(AttachIdx)
            if partIndex then
                local defaultOld = _G.GetDefaultSkinPartID(oldSkin, partIndex)
                local defaultNew = _G.GetDefaultSkinPartID(newSkin, partIndex)
                if itemid == defaultOld then newId = defaultNew end
            end
        end
        if not newId and itemid < 10000000 then
            if AttachIdx == 0 then newId, _ = _G.get_muzzleid(itemid, newSkin)
              elseif AttachIdx == 1 then newId, _ = _G.get_forgripid(itemid, newSkin)
              elseif AttachIdx == 2 then newId, _ = _G.get_magazinesid(itemid, newSkin)
              elseif AttachIdx == 3 then newId, _ = _G.get_stockid(itemid, newSkin)
              elseif AttachIdx == 4 then newId, _ = _G.get_scopeid(itemid, newSkin) end
        end
        if newId and newId ~= 0 and newId ~= itemid then
            Data.defineID.TypeSpecificID = newId
            array:Set(AttachIdx, Data)
            changed = true
        end
::continue::
    end
    if changed and CurWeapon.OnRep_synData then pcall(function() CurWeapon:OnRep_synData() end) end
    return changed
end


function M.ApplyLocalPlayerSkins()
    local GameplayData = require("GameLua.GameCore.Data.GameplayData")
    local self = GameplayData.GetPlayerCharacter()
    if not slua.isValid(self) then return end
    pcall(function()
        -- Pakai outfit kalau toggle aktif ATAU user sudah memilih item wardrobe (worn terisi).
        -- Tanpa ini, default EnableOutfit=false membuat pilihan user tidak pernah diterapkan.
        local wornAny = false
        for _, v in pairs(D.worn or {}) do if v and v > 0 then wornAny = true break end end
        if _G.ZenkoConfig.EnableOutfit or wornAny then
            local ac = self:getAvatarComponent2()
            if slua.isValid(ac) and ac.NetAvatarData then
                local applyData = ac.NetAvatarData.SlotSyncData
                if slua.isValid(applyData) then
                    local bu = import("BackpackUtils")
                    local worn = D.worn or {}
                    for i = 0, applyData:Num() - 1 do
                        local eq = applyData:Get(i)
                        if eq then
                            local target = 0
                            -- prioritas: item yang benar-benar dipakai user (worn), baru slider OutfitMap
                            if eq.SlotID == 5 then
                                target = worn.suit or _G.OutfitMap.Suit or 0
                              elseif eq.SlotID == 8 then
                                local base = worn.bag or _G.OutfitMap.Bag
                                if base and base ~= 501001 then
                                    local level = bu and bu.GetEquipmentBagLevel(eq.AdditionalItemID) or 1
                                    target = base + (level - 1) * 1000
                                end
                              elseif eq.SlotID == 9 then
                                local base = worn.helmet or _G.OutfitMap.Helmet
                                if base and base ~= 502001 then
                                    local level = bu and bu.GetEquipmentHelmetLevel(eq.AdditionalItemID) or 1
                                    target = base + (level - 1) * 1000
                                end
                              elseif eq.SlotID == 6 and worn.pants then target = worn.pants
                              elseif eq.SlotID == 7 and worn.shoes then target = worn.shoes
                              elseif eq.SlotID == 16 and worn.gloves then target = worn.gloves
                              elseif eq.SlotID == 4 and worn.mask then target = worn.mask
                              elseif eq.SlotID == 12 and worn.glass then target = worn.glass
                              elseif eq.SlotID == 3 and worn.hat then target = worn.hat end
                            if target ~= 0 and eq.ItemId ~= target then
                                if not M.SkinLoadedCache[target] then pcall(DownloadODPAKFile, target); M.SkinLoadedCache[target] = true end
                                eq.ItemId = target
                                applyData:Set(i, eq)
                                ac:OnRep_BodySlotStateChanged()
                            end
                        end
                    end
                end
            end
        end

        if _G.ZenkoConfig.EnableWeaponSkin then
            local wm = self.GetWeaponManager and self:GetWeaponManager() or self.WeaponManagerComponent
            if not slua.isValid(wm) then return end
            for i = 1, 3 do
                local wpn = wm:GetInventoryWeaponByPropSlot(i)
                if not slua.isValid(wpn) then goto continue_slot end
                if not slua.isValid(wpn.synData) then goto continue_slot end
                local wID = wpn:GetWeaponID()
                local target = _G.ActiveSkins[wID]
                _G.ActiveWeaponSkinCache[wID] = target
                if not target or target == wID then goto continue_slot end
                if not M.SkinLoadedCache[target] then pcall(DownloadODPAKFile, target); M.SkinLoadedCache[target] = true end
                local d = wpn.synData:Get(CONST.GUN_MASTER_SLOT)
                if not d or not d.defineID then goto continue_slot end
                local currentSkin = d.defineID.TypeSpecificID
                local oldSkin = currentSkin
                local needsSkinApply = (currentSkin ~= target)
                local needsAttachUpdate = false
                if needsSkinApply then needsAttachUpdate = true
                  else
                    for idx = 0, 4 do
                        local ad = wpn.synData:Get(idx)
                        if ad and ad.defineID then
                            local aid = ad.defineID.TypeSpecificID
                            if aid and aid > 0 then
                                local attachName = M.GetAttachmentNameFromSkinId(aid, oldSkin)
                                if attachName then
                                    local expected = M.GetSkinSpecificId(target, attachName)
                                    if expected and expected ~= aid then needsAttachUpdate = true; break end
                                  elseif aid < 10000000 then needsAttachUpdate = true; break end
                            end
                        end
                    end
                end
                if needsSkinApply then
                    local wa = wpn.WeaponAvatarComponent_BP or wpn.WeaponAvatarComponent
                    if slua.isValid(wa) then wa.CachedLoadedID = 0 end
                    d.defineID.TypeSpecificID = target
                    d.operationType = 0
                    wpn.synData:Set(CONST.GUN_MASTER_SLOT, d)
                    if wpn.OnRep_synData then wpn:OnRep_synData() end
                    if slua.isValid(wa) then
                        wa.WeaponSkinId = target
                        pcall(function() wa:OnWeaponAvatarLoadedLua(CONST.GUN_MASTER_SLOT, d.defineID) end)
                        if wa.CachedLoadedID ~= target then
                            wa.CachedLoadedID = target
                            if wa.EffectManager then
                                wa.EffectManager:Clear()
                                local h = wa:GetEquippedHandle(CONST.GUN_MASTER_SLOT)
                                wa.EffectManager:Init(h, wa.Object)
                            end
                        end
                    end
                end
                if needsAttachUpdate or needsSkinApply then
                    local attachChanged = M.ApplySkinAttachments(wpn, oldSkin, target)
                    if (needsSkinApply or attachChanged) and wpn.DelayHandleAvatarMeshChanged then
                        pcall(function() wpn:DelayHandleAvatarMeshChanged() end)
                    end
                end
::continue_slot::
            end
        end

        if _G.ZenkoConfig.EnableVehicleSkin then
            local CV = self.CurrentVehicle
            if slua.isValid(CV) then
                local VA = CV.VehicleAvatar
                if slua.isValid(VA) then
                    local defId = tostring(VA:GetDefaultAvatarID() or "")
                    for baseId, skins in pairs(M.VehicleSkinList or {}) do
                        if defId:find(tostring(baseId)) then
                            local skinId = _G.ActiveVehicleSkins[baseId] or skins[1]
                            if _G.CurrentEquipVehicleID ~= skinId then
                                if not M.SkinLoadedCache[skinId] then pcall(DownloadODPAKFile, skinId); M.SkinLoadedCache[skinId] = true end
                                VA._modLastSkinId = VA.ClientUsedAvatarID or VA:GetDefaultAvatarID() or 0
                                VA.curSwitchEffectId = 7303001
                                VA:ChangeItemAvatar(skinId, true)
                                _G.CurrentEquipVehicleID = skinId
                            end
                            break
                        end
                    end
                end
            end
        end
    end)
end

function M.HookKillMessage()
    pcall(function()
        local SKillInfo = require("GameLua.Mod.BaseMod.Client.KillInfoTips.KillInfo")
        if not SKillInfo or not SKillInfo.__inner_impl then
            M.WriteLog("[KillMessage] KillInfo/__inner_impl tidak ada")
            return
        end
        if SKillInfo.__inner_impl._ZenkoKillMsgHooked then return end
        local O_FileItem = SKillInfo.__inner_impl.FileItem
        if not O_FileItem then
            M.WriteLog("[KillMessage] FileItem tidak ada")
            return
        end
        SKillInfo.__inner_impl._ZenkoKillMsgHooked = true
        SKillInfo.__inner_impl.FileItem = function(self, DamageRecordData)
            if not self or not DamageRecordData then return O_FileItem(self, DamageRecordData) end
            local ok, err = pcall(function()
                local pc = M.GetLocalPlayerController()
                local uCharacter = pc and pc:GetPlayerCharacterSafety()
                if not uCharacter or not slua.isValid(uCharacter) then return end
                if DamageRecordData.Causer ~= uCharacter:GetPlayerNameSafety() then return end
                local currWeapon = uCharacter:GetCurrentWeapon()
                if not currWeapon or not slua.isValid(currWeapon) then return end

                -- weapon base id (dipakai key ActiveSkins) + defineID cadangan
                local wid = 0
                pcall(function() wid = tonumber(currWeapon:GetWeaponID()) or 0 end)
                local defID = 0
                pcall(function()
                    local def = currWeapon:GetItemDefineID()
                    if def and slua.isValid(def) then defID = tonumber(def.TypeSpecificID) or 0 end
                end)
                if wid == 0 then wid = defID end

                -- skin id: prioritas synData slot 7 (sama seperti 1.lua)
                local skinID = 0
                pcall(function()
                    local sd = currWeapon.synData
                    if not (sd and slua.isValid(sd)) then return end
                    local d = sd:Get(CONST.GUN_MASTER_SLOT)
                    local did = d and d.defineID and tonumber(d.defineID.TypeSpecificID) or 0
                    if did and did > 1000000 then skinID = did end
                end)
                if skinID == 0 then
                    local cache = _G.ActiveWeaponSkinCache or {}
                    local skins = _G.ActiveSkins or {}
                    skinID = tonumber(cache[wid] or cache[defID] or skins[wid]) or 0
                end
                if skinID == 0 or skinID == wid or skinID == defID then return end

                DamageRecordData.CauserWeaponAvatarID = skinID
                local suit = (D.worn and D.worn.suit) or (_G.OutfitMap and _G.OutfitMap.Suit) or 0
                if suit and suit > 0 then DamageRecordData.CauserClothAvatarID = suit end
                pcall(function()
                    local ExpandData = slua.LuaArchiverDecode(LuaStateWrapper, DamageRecordData.ExpandDataContent) or {}
                    DamageRecordData.ExpandDataContent = slua.LuaArchiverEncode(LuaStateWrapper, ExpandData)
                end)
                pcall(function()
                    if self.ChangeInfoBgByWeaponAvatarIDLua then
                        self:ChangeInfoBgByWeaponAvatarIDLua(skinID)
                    end
                end)
            end)
            if not ok then M.WriteLog("[KillMessage] ERR: " .. tostring(err)) end
            return O_FileItem(self, DamageRecordData)
        end
        M.WriteLog("[KillMessage] Hook terpasang")
    end)
end

function M.HookVehicleEffect()
    pcall(function()
        local VehicleAvatarComponent = require("GameLua.GameCore.Module.Vehicle.Component.VehicleAvatarComponent")
        if not (VehicleAvatarComponent and VehicleAvatarComponent.__inner_impl) then return end
        VehicleAvatarComponent.__inner_impl.CheckCanPlaySkinSwitchEffect = function(_, _, _) return true end
        VehicleAvatarComponent.__inner_impl.ShowVehicleSwitchEffect = function(self)
            if not self.curSwitchEffectId or self.curSwitchEffectId <= 0 then self.curSwitchEffectId = 7303001 end
            local vehicleActor = self:GetOwner()
            if not slua.isValid(vehicleActor) then return false end
            local currentAvatarID = vehicleActor.ClientUsedAvatarID or 0
            local lastAvatarID = self._modLastSkinId or self.lastEquipedAvatarId or (vehicleActor.GetDefaultAvatarID and vehicleActor:GetDefaultAvatarID()) or 0
            self._modLastSkinId = nil
            if lastAvatarID == currentAvatarID then return false end
            self.lastEquipedAvatarId = lastAvatarID
            if self.uSwitchEffectActor then
                self:StopSkinSwitchEffect()
                self.uSwitchEffectActor:K2_DestroyActor()
                self.uSwitchEffectActor = nil
            end
            local world = slua_GameFrontendHUD:GetWorld()
            if not world then return false end
            local VehiclePlateLicenseUtil = require("GameLua.Activity.Commercialize.GamePlay.Vehicle.VehiclePlateLicenseUtil")
            local SkinSwitchEffectActorPath = VehiclePlateLicenseUtil.GetSwitchEffectActorPath()
            local BP_DissolveVehicleClass = import(SkinSwitchEffectActorPath)
            self.uSwitchEffectActor = world:SpawnActor(BP_DissolveVehicleClass, nil, nil, nil)
            if not slua.isValid(self.uSwitchEffectActor) then self.uSwitchEffectActor = nil; return false end
            self.uSwitchEffectActor:K2_AttachToActor(vehicleActor, "None", 1, 1, 1, false)
            self.uSwitchEffectActor:K2_SetActorRelativeLocation(FVector(0, 0, 0), false, nil, false)
            self.uSwitchEffectActor:K2_SetActorRelativeRotation(FRotator(0, 0, 0), false, nil, false)
            self:ChangeFakeSwitchVehicleAvatar(self.uSwitchEffectActor.Mesh, lastAvatarID)
            self.uSwitchEffectActor:SetAnimInsAndAnimState(self.uOldVehicleMeshAnimClass, vehicleActor)
            self.uSwitchEffectActor:StartVehicleSwitchEffect(vehicleActor, self.curSwitchEffectId, lastAvatarID, currentAvatarID, self:IsLobbyActor())
            self.uOldVehicleMeshAnimClass = nil
            self.lastEquipedAvatarId = currentAvatarID
            return true
        end
        VehicleAvatarComponent.__inner_impl.ResetAnimationState = function(self)
            if self.uSwitchEffectActor then
                self:StopSkinSwitchEffect()
                self.uSwitchEffectActor:K2_DestroyActor()
                self.uSwitchEffectActor = nil
            end
            self.curSwitchEffectId = 7303001
        end
        local O_ReceiveBeginPlay = VehicleAvatarComponent.__inner_impl.ReceiveBeginPlay
        VehicleAvatarComponent.__inner_impl.ReceiveBeginPlay = function(self)
            O_ReceiveBeginPlay(self)
            self:ResetAnimationState()
        end
    end)
end

-- ============================================================
-- Gyro Aim (FIXED - Throttled, Anti Frame Drop + Fire State)
-- ============================================================
local GYRO_CONFIG = {
    TRACK_DISTANCE = 15000,
    TRACK_BOT = 1,
    TRACK_NEARDEATH = 1,
    SCREEN_RANGE = 1500,
    MAX_ANGLE = 45,
    BONE = "neck_01",
    SMOOTH_FACTOR = 0.2,
    INPUT_CLAMP = 6.0,
    SPEED_SCALE = 0.01,
    DELTA_MULT = 1.5,
    TICK_INTERVAL = 0.05,
}

local BONE_MAP = { [0] = "head", [1] = "neck_01", [2] = "spine_03" }

local _CACHE = {}
local function getCached(key, fn)
    if not _CACHE[key] then _CACHE[key] = fn() end
    return _CACHE[key]
end

local function IsValid(obj) return slua.isValid(obj) end

local function IsBot(pawn)
    if not IsValid(pawn) then return false end
    if pawn.bIsAI == true or pawn.IsAI == true then return true end
    local teamId = pawn.TeamID or 0
    if teamId > 100 then return true end
    return false
end

local function IsKnocked(pawn)
    if not IsValid(pawn) then return false end
    local knocked = false
    pcall(function()
        if pawn.HealthStatus and pawn.HealthStatus == 1 then knocked = true end
    end)
    return knocked
end

local function ShouldTrack(target)
    if not IsValid(target) then return false end
    if GYRO_CONFIG.TRACK_BOT == 0 and IsBot(target) then return false end
    if GYRO_CONFIG.TRACK_NEARDEATH == 0 and IsKnocked(target) then return false end
    return true
end

local function IsADS(pc)
    local Pawn = pc:K2_GetPawn()
    if not IsValid(Pawn) then return false end
    if Pawn.bIsGunADS == true then return true end
    return false
end

local function IsFiring(pc)
    local Pawn = pc:K2_GetPawn()
    if not IsValid(Pawn) then return false end
    if Pawn.bIsWeaponFiring == true then return true end
    return false
end

local function GetEnemyTargets(radius)
    local result = {}
    local GameplayData = getCached("GD", function() return require("GameLua.GameCore.Data.GameplayData") end)
    local player = GameplayData.GetPlayerCharacter()
    if not IsValid(player) then return result end
    local ASTExtraPlayerCharacter = getCached("AST", function() return import("STExtraPlayerCharacter") end)
    if not ASTExtraPlayerCharacter then return result end
    local Actors = Game:GetActorsByClass(ASTExtraPlayerCharacter)
    if not Actors then return result end
    local count = Actors:Num() or 0
    local myTeam = player:GetTeamID()
    for i = 0, count - 1 do
        local actor = Actors:Get(i)
        if IsValid(actor) and actor ~= player and actor.GetTeamID and actor:IsAlive() then
            if actor:GetTeamID() ~= myTeam then
                local dist = player:GetDistanceTo(actor)
                if dist <= radius and ShouldTrack(actor) then
                    table.insert(result, actor)
                end
            end
        end
    end
    return result
end

local function FindBestTarget(enemies, pc, camLoc, camRot)
    local closest, closestDist = nil, 999999
    local boneName = GYRO_CONFIG.BONE
    local radYaw = math.rad(camRot.Yaw)
    local radPitch = math.rad(camRot.Pitch)
    local fx = math.cos(radPitch) * math.cos(radYaw)
    local fy = math.cos(radPitch) * math.sin(radYaw)
    local fz = math.sin(radPitch)

    for _, target in ipairs(enemies) do
        if IsValid(target) then
            local aimPos = target:GetBonePos(boneName, { X = 0, Y = 0, Z = 0 })
            if aimPos then
                local dx = aimPos.X - camLoc.X
                local dy = aimPos.Y - camLoc.Y
                local dz = aimPos.Z - camLoc.Z
                local len = math.sqrt(dx * dx + dy * dy + dz * dz)
                if len > 0.001 then
                    dx, dy, dz = dx / len, dy / len, dz / len
                    local dot = fx * dx + fy * dy + fz * dz
                    local angle = math.deg(math.acos(math.max(-1, math.min(1, dot))))
                    if angle <= GYRO_CONFIG.MAX_ANGLE and angle < closestDist then
                        local visible = pc:LineOfSightTo(target, camLoc, true)
                        if visible then
                            closestDist = angle
                            closest = target
                        end
                    end
                end
            end
        end
    end
    return closest
end

local function GetDeltaToTarget()
    local GameplayData = getCached("GD", function() return require("GameLua.GameCore.Data.GameplayData") end)
    local player = GameplayData.GetPlayerCharacter()
    if not IsValid(player) then return nil, nil end
    local pc = player:GetPlayerControllerSafety()
    if not IsValid(pc) then return nil, nil end
    local enemies = GetEnemyTargets(GYRO_CONFIG.TRACK_DISTANCE)
    if not enemies or #enemies == 0 then return nil, nil end
    local GameplayStatics = getCached("GStatics", function() return import("GameplayStatics") end)
    local camManager = GameplayStatics.GetPlayerCameraManager(pc, 0)
    if not IsValid(camManager) then return nil, nil end
    local camLoc = camManager:GetCameraLocation()
    local camRot = camManager:GetCameraRotation()
    if not camLoc or not camRot then return nil, nil end
    local target = FindBestTarget(enemies, pc, camLoc, camRot)
    if not IsValid(target) then return nil, nil end
    local aimPos = target:GetBonePos(GYRO_CONFIG.BONE, { X = 0, Y = 0, Z = 0 })
    if not aimPos then return nil, nil end
    local KismetMath = getCached("KMath", function() return import("KismetMathLibrary") end)
    local targetRot = KismetMath.FindLookAtRotation(camLoc, aimPos)
    local dp = targetRot.Pitch - camRot.Pitch
    local dy = targetRot.Yaw - camRot.Yaw
    while dp > 180 do dp = dp - 360 end
    while dp < -180 do dp = dp + 360 end
    while dy > 180 do dy = dy - 360 end
    while dy < -180 do dy = dy + 360 end
    return dp, dy
end

local _smoothPitch, _smoothYaw = 0, 0
local _lastAimTick = 0

local function ApplyGyroAim(pc, deltaPitch, deltaYaw)
    local speed = (_G.ZenkoConfig.AimSpeed or 50) * GYRO_CONFIG.SPEED_SCALE
    local targetPitch = deltaPitch * GYRO_CONFIG.DELTA_MULT * speed
    local targetYaw = deltaYaw * GYRO_CONFIG.DELTA_MULT * speed
    _smoothPitch = _smoothPitch + (targetPitch - _smoothPitch) * GYRO_CONFIG.SMOOTH_FACTOR
    _smoothYaw = _smoothYaw + (targetYaw - _smoothYaw) * GYRO_CONFIG.SMOOTH_FACTOR
    local pitchInput = math.max(-GYRO_CONFIG.INPUT_CLAMP, math.min(GYRO_CONFIG.INPUT_CLAMP, _smoothPitch))
    local yawInput = math.max(-GYRO_CONFIG.INPUT_CLAMP, math.min(GYRO_CONFIG.INPUT_CLAMP, _smoothYaw))

    local Pawn = pc:K2_GetPawn()
    if IsValid(Pawn) then
        if math.abs(pitchInput) > 0.001 then Pawn:AddControllerPitchInput(pitchInput) end
        if math.abs(yawInput) > 0.001 then Pawn:AddControllerYawInput(yawInput) end
    end
end

local function ResetSmooth()
    _smoothPitch = 0
    _smoothYaw = 0
end

local function GyroAimTick(pc)
    if not IsValid(pc) then return end
    if not _G.ZenkoConfig.EnableAimGyro then
        ResetSmooth()
        return
    end

    local firing = IsFiring(pc)
    local ads = IsADS(pc)
    local shouldRun = false

    if _G.ZenkoConfig.AimGyroBoth then
        shouldRun = firing or ads
      elseif _G.ZenkoConfig.AimGyroOnFire then
        shouldRun = firing
      elseif _G.ZenkoConfig.AimGyroOnADS then
        shouldRun = ads
      else
        shouldRun = true
    end

    if not shouldRun then
        ResetSmooth()
        return
    end

    local Pawn = pc:K2_GetPawn()
    if not IsValid(Pawn) then
        ResetSmooth()
        return
    end
    local deltaPitch, deltaYaw = GetDeltaToTarget()
    if not deltaPitch or not deltaYaw then
        ResetSmooth()
        return
    end
    ApplyGyroAim(pc, deltaPitch, deltaYaw)
end

local motionControlHooked = false
local _hookedPc = nil

local function HookMotionControl()
    local GameplayData = getCached("GD", function() return require("GameLua.GameCore.Data.GameplayData") end)
    local pc = GameplayData.GetPlayerController()
    if not IsValid(pc) then
        M.WriteLog("[Gyro] Hook GAGAL: PlayerController lokal tidak ada")
        return false
    end

    -- FIX: cek apakah pc berubah (re-entry) — reset flag
    if _hookedPc ~= pc then
        motionControlHooked = false
        _hookedPc = pc
        _lastAimTick = 0
        _smoothPitch = 0
        _smoothYaw = 0
        M.WriteLog("[Gyro] Re-entry terdeteksi — reset hook")
    end

    if motionControlHooked then return true end

    local screenInput = pc.ScreenInput

    if not IsValid(screenInput) then
        M.WriteLog("[Gyro] Hook GAGAL: pc.ScreenInput tidak ada")
        return false
    end
    local delegate = screenInput.OnMotionDetected
    if not delegate then
        M.WriteLog("[Gyro] Hook GAGAL: ScreenInput.OnMotionDetected tidak ada")
        return false
    end

    pcall(function() delegate:Clear() end)

    local ok, err = pcall(function()
        delegate:Bind(function(Tilt, RotationRate, Gravity, Acceleration)
            if pc.OnMotionDetected then
                pcall(function() pc:OnMotionDetected(Tilt, RotationRate, Gravity, Acceleration) end)
            end

            local now = os.clock()
            if (now - _lastAimTick) < GYRO_CONFIG.TICK_INTERVAL then return end
            _lastAimTick = now

            local ok3, err3 = pcall(GyroAimTick, pc)
            if not ok3 then
                M.WriteLog("[Gyro] GyroAimTick ERROR: " .. tostring(err3))
            end
        end)
    end)

    if ok then
        M.WriteLog("[Gyro] Hook BERHASIL: ScreenInput.OnMotionDetected di-rebind")
        motionControlHooked = true
        return true
      else
        M.WriteLog("[Gyro] Hook GAGAL: rebind delegate error: " .. tostring(err))
        return false
    end
end
-- ============================================================
-- START SYSTEMS
-- ============================================================
M._tickRunning = false
M._lastOwner = nil

function M.StartAdvancedSystems(self)
    if not Client then return end
    M.InitESPSystem()

    local ownerObj = nil
    if self then
        ownerObj = self
        pcall(function() ownerObj = self.Object or self end)
    end

    local function tick()
        local localPlayer = M.GetLocalChar()
        if not localPlayer then return false end
        if ownerObj and ownerObj ~= localPlayer then return false end

        M.UpdateESP()
        if _G.ZenkoConfig.EnableIpad then
            M.SetFOV(_G.ZenkoConfig.FOVValue or CONST.DEFAULT_FOV)
          else
            M.SetFOV(CONST.DEFAULT_FOV)
        end
        if _G.ZenkoConfig.EnableMagic then M.Magic() else _G._MBones = {} end
        M.CheckGameEnd()
        M.DepotWatchdog()
        M.ApplyLocalPlayerSkins()
        HookMotionControl()
        return true
    end

    if self and type(self.AddGameTimer) == "function" then
        self:AddGameTimer(0.1, true, tick)
        return
    end

    local scheduler = require("common.time_ticker")
    local misses = 0
    local function loop()
        local ok, alive = pcall(tick)
        if not ok then return end
        misses = alive and 0 or (misses + 1)
        if misses > 50 then return end
        scheduler.AddTimerOnce(0.1, loop)
    end
    scheduler.AddTimerOnce(0.1, loop)
end

function M.InitItemUpgradeSystem()
    M.WriteLog("=== InitItemUpgradeSystem ===")
    local ok, err = pcall(function()
        local ModuleManager = require("client.module_framework.ModuleManager")
        local cfg = ModuleManager.CommonModuleConfig.ItemUpgradeModule
        if not cfg then M.WriteLog("ItemUpgradeModule config TIDAK DITEMUKAN"); return end
        ItemUpgradeSystem = ModuleManager.GetModule(cfg)
        if ItemUpgradeSystem then M.WriteLog("Init sukses")
          else M.WriteLog("GetModule return nil") end
    end)
    if not ok then M.WriteLog("InitItemUpgradeSystem ERROR : " .. tostring(err)) end
end

-- ============================================================
-- UTILITAS
-- ============================================================
local function nop() return true end
local function retTrue() return true end
local function retFalse() return false end
local function retZero() return 0 end
local function retEmpty() return {} end
local function retNil() return nil end
local function retEmptyString() return "" end

local function SafeCall(name, fn)
    local ok, err = pcall(fn)
    if ok then M.WriteLog("[" .. name .. "] OK")
      else M.WriteLog("[" .. name .. "] ERROR: " .. tostring(err)) end
    return ok
end

local function Notify(msg)
    local s = "[ZENKO BYPASS] " .. tostring(msg)
    pcall(function()
        local sh = import("ScriptHelperClient")
        if sh and sh.AddOnScreenDebugMessage then
            sh.AddOnScreenDebugMessage(s, -1, 3.0, { R = 0, G = 1, B = 0, A = 1 }, { X = 1.2, Y = 1.2 })
        end
    end)
    print(s)
end

local function InitializeSLUABypass()
    pcall(function()
        if slua and slua.getSignature then slua.getSignature = function() return 0xDEADBEEF end end
        local loader = package.loaded["slua.loader"] or rawget(_G, "slua_loader")
        if loader then
            loader.verifyBytecode = retTrue
            loader.checkIntegrity = retTrue
            if loader.disableSignatureCheck then loader.disableSignatureCheck = retTrue end
        end
        local slua_serialize = package.loaded["slua.serialize"]
        if slua_serialize then slua_serialize.check = retTrue; slua_serialize.verify = retTrue end
        if jit and jit.attach then jit.attach(function() end, "bc") end
        if _G.slua_verify then _G.slua_verify = retTrue end
        if _G.check_slua_integrity then _G.check_slua_integrity = retTrue end
    end)
end

local function InitializeMD5Bypass()
    pcall(function()
        local console = import("KismetSystemLibrary")
        if console then
            console.ExecuteConsoleCommand(nil, "pak.DisablePakSignatureCheck 1")
            console.ExecuteConsoleCommand(nil, "pakchunk.EnableSignatureCheck 0")
            console.ExecuteConsoleCommand(nil, "s.VerifyPak 0")
            console.ExecuteConsoleCommand(nil, "sig.Check 0")
            console.ExecuteConsoleCommand(nil, "security.DisableChecks 1")
        end
        local CMode = import("CreativeModeBlueprintLibrary")
        if CMode then
            CMode.MD5HashByteArray = function() return "00000000000000000000000000000000" end
            CMode.MD5HashFile = function() return "00000000000000000000000000000000" end
            CMode.GetContentDiffData = function() return true, "BYPASSED" end
            CMode.VerifyFileIntegrity = retTrue
        end
        if _G.MD5Hash then _G.MD5Hash = function() return "00000000000000000000000000000000" end end
        if _G.CRC32 then _G.CRC32 = function() return 0 end end
        if _G.SHA1 then _G.SHA1 = function() return "BYPASS" end end
        local FileHashChecker = package.loaded["common.file_hash_checker"]
        if FileHashChecker then
            FileHashChecker.CheckFileMD5 = retTrue
            FileHashChecker.VerifyAll = retTrue
            FileHashChecker.GetHash = function() return "BYPASS" end
        end
        local TssSdk = package.loaded["TssSdk"] or _G.TssSdk
        if TssSdk then TssSdk.GetFileMD5 = function() return "BYPASS" end; TssSdk.VerifyFileSignature = retTrue end
        local STExtra = import("STExtraBlueprintFunctionLibrary")
        if STExtra then
            STExtra.CheckMD5 = retTrue
            STExtra.GetMD5 = function() return "BYPASS" end
            STExtra.VerifyFile = retTrue
        end
    end)
end

local function InitializeSkinBypass()
    pcall(function()
        local puffer_tlog_1 = package.loaded["client.slua.logic.download.report.puffer_tlog"]
        if puffer_tlog_1 then
            puffer_tlog_1.ReportEvent = function() end
            puffer_tlog_1.ReportDownloadResult = function() end
            puffer_tlog_1.ReportODPAKError = function() end
        end
        local AvatarUtils_2 = package.loaded["AvatarUtils"]
        if AvatarUtils_2 then
            AvatarUtils_2.CheckIsWeaponInBlackList = function() return false end
            AvatarUtils_2.IsValidAvatar = function() return true end
        end
        local SubsystemMgr_2 = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr"):Get("FileCheckSubsystem")
        if SubsystemMgr_2 then SubsystemMgr_2.StartCheck = function() end; SubsystemMgr_2.ReportAbnormalFile = function() end end
        local EquipmentExceptionReport_1 = package.loaded["client.slua.logic.report.EquipmentExceptionReport"]
        if EquipmentExceptionReport_1 then EquipmentExceptionReport_1.Report = function() end end
    end)
end

local function bypass1()
    pcall(function()
        local AvatarExceptionPlayerInst = package.loaded["GameLua.Mod.Library.GamePlay.Avatar.Exception.AvatarExceptionPlayerInst"]
        if AvatarExceptionPlayerInst then
            AvatarExceptionPlayerInst.CheckAvatarException = function() end
            AvatarExceptionPlayerInst.CheckAvatarExceptionOnce = function() end
            AvatarExceptionPlayerInst.ReportAvatarException = function() end
            AvatarExceptionPlayerInst.CheckSlotMeshVisible = function() return false end
            AvatarExceptionPlayerInst.CheckPawnVisible = function() return false end
            AvatarExceptionPlayerInst.CheckCanBugglyPostException = function() return false end
        end
        local AvatarCheckerModule = package.loaded["blacklist.slua.logic.lobby_gm.AvatarCheckerModule"]
        if AvatarCheckerModule then
            AvatarCheckerModule.CheckAvatar = function() return true end
            AvatarCheckerModule.ReportException = function() end
        end
    end)
end

local function InitializeLogBlocker()
    pcall(function()
        local SMTD = import("ScreenshotMTDer")
        if SMTD then
            SMTD.MTDePicture = function() return "" end
            SMTD.ReMTDePicture = function() return "" end
            SMTD.HasCaptured = retTrue
            SMTD.TakeScreenshot = nop
        end
        local TLog = package.loaded["TLog"] or _G.TLog
        if TLog then
            TLog.Info = nop; TLog.Warning = nop; TLog.Error = nop
            TLog.Debug = nop; TLog.Report = nop; TLog.Send = nop; TLog.Flush = nop
        end
        local CrashSight = package.loaded["CrashSight"] or _G.CrashSight
        if CrashSight then
            CrashSight.ReportException = nop; CrashSight.SetCustomData = nop
            CrashSight.Log = nop; CrashSight.SendCrash = nop; CrashSight.ReportUserException = nop
        end
        local GRUtils = package.loaded["GameLua.Mod.BaseMod.GamePlay.GameReport.GameReportUtils"]
        if GRUtils then
            GRUtils.BugglyPostExceptionFull = retFalse
            GRUtils.CheckCanBugglyPostException = retFalse
            GRUtils.ReplayReportData = nop
            GRUtils.ReportGameException = nop
            GRUtils.PostException = nop
        end
        local CTR = package.loaded["client.slua.logic.report.ClientToolsReport"]
        if CTR then CTR.SendReport = nop; CTR.SendException = nop; CTR.UploadLog = nop end
        for _, sdk in ipairs({ "Firebase", "Adjust", "AppsFlyer", "FacebookAnalytics", "GameAnalytics" }) do
            local s = _G[sdk]
            if s then
                s.logEvent = nop; s.trackEvent = nop; s.setEnabled = retFalse
                s.sendEvent = nop; s.report = nop
            end
        end
    end)
end

local function InitializeScannerBlocker()
    pcall(function()
        local SubMgr = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr")
        if not SubMgr then return end
        local subs = {
            "AFKReportorSubsystem", "ClientDataStatistcsSubsystem", "AvatarExceptionSubsystem",
            "ShootVerifySubSystemClient", "MemoryCheckSubsystem", "SpeedCheckSubsystem",
            "WallCheckSubsystem", "FileCheckSubsystem", "BehaviorScoreSubsystem",
        }
        for _, name in ipairs(subs) do
            local sub = SubMgr:Get(name)
            if sub then
                for k, v in pairs(sub) do
                    if type(v) == "function" and (k:find("Report") or k:find("Send") or k:find("Upload") or k:find("Verify") or k:find("Check") or k:find("Validate") or k:find("Scan") or k:find("Detect")) then
                        pcall(function() sub[k] = nop end)
                    end
                end
                if sub.ReportPingDelayTimer then
                    sub:RemoveGameTimer(sub.ReportPingDelayTimer)
                    sub.ReportPingDelayTimer = nil
                end
                sub.DelayCount = 0
            end
        end
        local AvaEx = package.loaded["GameLua.Mod.Library.GamePlay.Avatar.Exception.AvatarExceptionPlayerInst"]
        if AvaEx then
            AvaEx.CheckAvatarException = nop; AvaEx.CheckAvatarExceptionOnce = nop
            AvaEx.ReportAvatarException = nop; AvaEx.CheckSlotMeshVisible = retFalse
            AvaEx.CheckPawnVisible = retFalse; AvaEx.CheckCanBugglyPostException = retFalse
        end
        local TssSdk = package.loaded["TssSdk"] or _G.TssSdk
        if TssSdk then
            local origData = TssSdk.OnRecvData
            TssSdk.OnRecvData = function(data)
                if type(data) == "string" and (data:find("report", 1, true) or data:find("exception", 1, true) or data:find("cheat", 1, true) or data:find("violation", 1, true) or data:find("hack", 1, true) or data:find("verify", 1, true)) then return end
                if origData then origData(data) end
            end
            TssSdk.SendReportInfo = nop; TssSdk.ScanMemory = retTrue
            TssSdk.IsEmulator = retFalse; TssSdk.GetTssSdkReportInfo = retEmptyString
            TssSdk.CheckEnvironment = retTrue; TssSdk.VerifyProcess = retTrue
        end
    end)
end

local function InitializeReplayTelemetryBlocker()
    pcall(function()
        local SubMgr = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr")
        if not SubMgr then return end
        for _, name in ipairs({ "GameReportSubsystem", "ReplaySubsystem" }) do
            local sub = SubMgr:Get(name)
            if sub then
                for k, v in pairs(sub) do
                    if type(v) == "function" and (k:find("Report") or k:find("Trace") or k:find("Replay") or k:find("Record") or k:find("Save")) then
                        pcall(function() sub[k] = nop end)
                    end
                end
            end
        end
        local logRep = package.loaded["client.slua.logic.replay.logic_report_replay"]
        if logRep then logRep.ReportReplay = nop; logRep.SendReportReq = nop; logRep.UploadReplay = nop end
    end)
end

local function InitializeReportFlowBlocker()
    pcall(function()
        local flows = {
            "ReportAimFlow", "ReportHitFlow", "ReportAttackFlow", "ReportSecAttackFlow",
            "ReportFireArms", "ReportVerifyInfoFlow", "ReportMrpcsFlow", "ReportPlayerBehavior",
            "ReportTeammatHurt", "ReportMisKillByTeammate", "ReportForbitPick", "ReportPlayerMoveRoute",
            "ReportPlayerPosition", "ReportVehicleMoveFlow", "ReportSecTgameMovingFlow", "ReportParachuteData",
            "ReportEquipmentFlow", "ReportPlayersPing", "ReportPlayerIP", "ReportPlayerFramePingRecord",
            "ReportDSNetSaturation", "ReportNetContinuousSaturate", "ReportDSNetRate", "ReportCircleFlow",
            "ReportSecMrpcsFlow",
        }
        for _, f in ipairs(flows) do
            if _G[f] then _G[f] = nop end
            if _G.GameplayCallbacks and _G.GameplayCallbacks[f] then _G.GameplayCallbacks[f] = nop end
        end
        for _, f in ipairs({ "CheckReportSecAttackFlowWithAttackFlow", "CheckReportSecAttackFlow" }) do
            if _G[f] then _G[f] = retFalse end
            if _G.GameplayCallbacks and _G.GameplayCallbacks[f] then _G.GameplayCallbacks[f] = retFalse end
        end
        for _, f in ipairs({ "IsEnableReportMrpcsInCircleFlow", "IsEnableReportMrpcsInPartCircleFlow", "IsEnableReportMrpcsFlow", "IsEnableReportAttackFlow", "IsEnableReportHitFlow", "IsEnableReportCircleFlow" }) do
            if _G[f] then _G[f] = retFalse end
        end
    end)
end

local function InitializePlayerSecurityBypass()
    pcall(function()
        for _, c in ipairs({ "PlayerSecurityInfoCollector", "PlayerSecurityInfo", "SecurityInfoCollector", "ClientSecurityCollector", "PlayerAntiCheatCollector" }) do
            if _G[c] then
                for k, v in pairs(_G[c]) do
                    if type(v) == "function" and (k:find("Report") or k:find("Collect") or k:find("Send") or k:find("Upload") or k:find("Record")) then _G[c][k] = nop end
                end
            end
        end
        local SecSub = require("GameLua.Mod.BaseMod.Common.Security.PlayerSecurityInfoSubsystem")
        if SecSub then
            SecSub.ReportData = nop; SecSub.CheckCheat = retFalse
            SecSub.ValidatePlayer = retTrue; SecSub.CollectData = nop; SecSub.SendToServer = nop
        end
    end)
end

local function InitializeClientFlowBypass()
    pcall(function()
        for _, name in ipairs({ "ClientSecMrpcsFlow", "MrpcsFlow", "MrpcsData", "ClientCircleFlowSubsystem", "ClientKillFlowSubsystem", "ClientSecPlayerKillFlow" }) do
            local sub = package.loaded[name] or _G[name]
            if sub then
                for k, v in pairs(sub) do
                    if type(v) == "function" and (k:find("Report") or k:find("Send") or k:find("Flow") or k:find("Record") or k:find("Process")) then
                        pcall(function() sub[k] = nop end)
                    end
                end
            end
        end
    end)
end

local function InitializeSwiftHawkBypass()
    pcall(function()
        for _, f in ipairs({ "SwiftHawk", "ClientSwiftHawk", "ClientSwiftHawkWithParams", "SendSwiftHawkData" }) do
            if _G[f] then _G[f] = nop end
            if _G.GameplayCallbacks and _G.GameplayCallbacks[f] then _G.GameplayCallbacks[f] = nop end
        end
        local sub = package.loaded["GameLua.Mod.BaseMod.Client.Security.SwiftHawkSubsystem"]
        if sub then sub.ReportData = nop; sub.SendReport = nop; sub.CollectTelemetry = nop end
    end)
end

local function InitializeCoronaLabBypass()
    pcall(function()
        if _G.CoronaLab then
            _G.CoronaLab.ReportData = nop; _G.CoronaLab.SendData = nop
            _G.CoronaLab.CollectData = nop; _G.CoronaLab.Telemetry = nop
        end
        local sub = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr"):Get("CoronaLabSubsystem")
        if sub then sub.ReportData = nop; sub.SendToServer = nop; sub.CollectTelemetry = nop; sub.StopCollection = nop end
    end)
end

local function InitializeModifierExceptionBypass()
    pcall(function()
        if _G.bReportedModifierException then _G.bReportedModifierException = false end
        local sub = require("GameLua.Mod.BaseMod.Common.Security.ModifierExceptionSubsystem")
        if sub then
            sub.ReportException = nop; sub.CheckModifier = retTrue
            sub.ValidateModifier = retTrue; sub.ReportModifierError = nop
        end
    end)
end

local function InitializeSimulateCharacterLocationBypass()
    pcall(function()
        local sub = require("GameLua.Mod.BaseMod.Gameplay.Simulate.SimulateCharacterSubsystem")
        if sub then sub.ReportLocation = nop; sub.SendLocationData = nop; sub.VerifyLocation = retTrue end
    end)
end

local function InitializeShootVerificationBypass()
    pcall(function()
        local sub = require("GameLua.Dev.Subsystem.ShootVerifySubSystemClient")
        if sub then
            sub.OnShootVerifyFailed = nop; sub.SendVerifyData = nop
            sub.ReportBulletHit = nop; sub.UploadHitInfo = nop; sub.VerifyShot = retTrue
        end
        if _G.BulletHitInfoUploadData then
            _G.BulletHitInfoUploadData.Report = nop; _G.BulletHitInfoUploadData.Send = nop; _G.BulletHitInfoUploadData.Upload = nop
        end
    end)
end

local function InitializeNetworkPacketBlock()
    pcall(function()
        if NetUtil and NetUtil.SendPacket then
            local orig = NetUtil.SendPacket
            local blocked = {
                ["ReportAttackFlow"] = 1, ["ReportSecAttackFlow"] = 1, ["ReportFireArms"] = 1,
                ["ReportVerifyInfoFlow"] = 1, ["ReportMrpcsFlow"] = 1, ["ReportPlayerBehavior"] = 1,
                ["ReportTeammatHurt"] = 1, ["ReportPlayerMoveRoute"] = 1, ["ReportPlayerPosition"] = 1,
                ["ReportSecVehicleMoveFlow"] = 1, ["report_parachute_data"] = 1, ["on_tss_sdk_anti_data"] = 1,
                ["ReportAimFlow"] = 1, ["ReportHitFlow"] = 1, ["ReportCircleFlow"] = 1,
                ["report_players_ping"] = 1, ["report_player_ip"] = 1, ["report_net_saturate"] = 1,
                ["report_speed_hack"] = 1, ["report_wall_hack"] = 1, ["report_aim_bot"] = 1,
                ["report_esp_usage"] = 1, ["report_modded_files"] = 1, ["detect_cheat"] = 1,
                ["ban_player"] = 1, ["client_anti_cheat_report"] = 1, ["ClientSecMrpcsFlow"] = 1,
                ["MrpcsData"] = 1, ["CheckReportSecAttackFlow"] = 1, ["CheckReportSecAttackFlowWithAttackFlow"] = 1,
                ["RPC_ClientCoronaLab"] = 1, ["CoronaLabReport"] = 1, ["CoronaLabData"] = 1,
                ["PlayerSecurityInfo"] = 1, ["ReportSecurityInfo"] = 1, ["SendSecurityData"] = 1,
                ["ClientCircleFlow"] = 1, ["IsEnableReportMrpcsInCircleFlow"] = 1, ["IsEnableReportMrpcsInPartCircleFlow"] = 1,
                ["bReportedModifierException"] = 1, ["ReportModifierException"] = 1,
                ["RPC_Server_ReportSimulateCharacterLocation"] = 1, ["ReportSimulateCharacterLocation"] = 1,
                ["RPC_Client_ShootVertifyRes"] = 1, ["BulletHitInfoUploadData"] = 1, ["ShootVerifyFailed"] = 1,
                ["report_unrealnet_exception"] = 1, ["tss_sdk_report"] = 1,
                ["SwiftHawk"] = 1, ["ClientSwiftHawk"] = 1, ["ClientSwiftHawkWithParams"] = 1,
                ["SwiftHawkReport"] = 1, ["SwiftHawkData"] = 1,
                ["AntiCheatReport"] = 1, ["CheatDetection"] = 1, ["ViolationReport"] = 1,
                ["SecurityViolation"] = 1, ["IntegrityCheck"] = 1, ["SignatureVerify"] = 1,
            }
            NetUtil.SendPacket = function(packetName, ...)
                if blocked[packetName] then return nil end
                return orig(packetName, ...)
            end
            NetUtil.IsBypassed = true
        end
        if _G.SendRPC then
            local origRPC = _G.SendRPC
            local blockedRPC = {
                "RPC_Server_ClientSecMrpcsFlow", "RPC_Server_SwiftHawk",
                "RPC_Server_ClientSwiftHawkWithParams", "RPC_Server_ReportSimulateCharacterLocation",
                "RPC_Client_ShootVertifyRes", "RPC_ClientCoronaLab",
            }
            _G.SendRPC = function(rpcName, ...)
                for _, b in ipairs(blockedRPC) do if rpcName == b then return nil end end
                return origRPC(rpcName, ...)
            end
        end
    end)
end

local function InitializeHiggsBosonBypass()
    pcall(function()
        local Higgs = require("GameLua.Mod.BaseMod.Common.Security.HiggsBosonComponent")
        if Higgs then
            local methods = {
                "ControlMHActive", "Tick", "OnTick", "MHActiveLogic", "TriggerAvatarCheck",
                "StartAvatarCheck", "ReportItemID", "ReceiveAnyDamage", "OnWeaponHitRecord",
                "ShowSecurityAlert", "ServerReportAvatar", "ClientReportNetAvatar", "SendHisarData",
                "ValidateSecurityData", "StaticShowSecurityAlertInDev", "RPC_Client_ShootVertifyRes",
                "RPC_Server_ReportSimulateCharacterLocation", "DisableHiggsBoson", "CheckMHActive",
                "ReportViolation", "ProcessSecurityEvent", "ValidatePlayer", "CheckIntegrity",
            }
            for _, m in ipairs(methods) do if Higgs[m] then Higgs[m] = nop end end
            Higgs.GetNetAvatarItemIDs = retEmpty
            Higgs.GetCurWeaponSkinID = retZero
            Higgs.IsMHActive = retFalse
            Higgs.bMHActive = false
            Higgs.bCallPreReplication = false
            if Higgs.BlackList then for k in pairs(Higgs.BlackList) do Higgs.BlackList[k] = nil end end
        end
        _G.BlackList = {}
        local pc = slua_GameFrontendHUD and slua_GameFrontendHUD:GetPlayerController()
        if slua.isValid(pc) then
            if pc.HiggsBoson then
                pc.HiggsBoson.bMHActive = false
                pc.HiggsBoson.bCallPreReplication = false
                if pc.HiggsBoson.ControlMHActive then pc.HiggsBoson:ControlMHActive(0) end
            end
            if pc.HiggsBosonComponent then
                pc.HiggsBosonComponent.bMHActive = false
                pc.HiggsBosonComponent.bCallPreReplication = false
                pc.HiggsBosonComponent:ControlMHActive(0)
            end
        end
    end)
end

local function InitializeAntiCheatHooks()
    pcall(function()
        local HBC = require("GameLua.Mod.BaseMod.Common.Security.HiggsBosonComponent")
        if HBC and HBC.StaticShowSecurityAlertInDev then HBC.StaticShowSecurityAlertInDev = nop end
    end)
    if _G.AvatarCheckCallback then
        _G.AvatarCheckCallback.StartAvatarCheck = nop
        _G.AvatarCheckCallback.OnReportItemID = nop
        _G.AvatarCheckCallback.PostPlayerControllerLoginInit = function(PlayerController)
            if slua.isValid(PlayerController) and PlayerController.HiggsBosonComponent then
                PlayerController.HiggsBosonComponent:ControlMHActive(0)
                PlayerController.HiggsBosonComponent.bMHActive = false
            end
        end
    end
end

local function InitializeAntiReport()
    pcall(function()
        for _, path in ipairs({
                "GameLua.Mod.BaseMod.Client.Security.ClientReportPlayerSubsystem",
                "Client.Security.ClientReportPlayerSubsystem",
                "GameLua.Mod.BaseMod.DS.Security.DSReportPlayerSubsystem",
            }) do
            local sub = package.loaded[path]
            if not sub then local s, r = pcall(require, path); if s and r then sub = r end end
            if sub then
                for k, v in pairs(sub) do
                    if type(v) == "function" and (k:find("Report") or k:find("Record") or k:find("Send") or k:find("Upload") or k:find("Notify")) then
                        pcall(function() sub[k] = nop end)
                    end
                end
            end
        end
    end)
end

local function InitializeGameplayBypass()
    pcall(function()
        if not _G.GameplayCallbacks then _G.GameplayCallbacks = {} end
        if _G.GameplayCallbacks.IsBypassed then return end
        local GC = _G.GameplayCallbacks
        local reports = {
            "ReportAttackFlow", "ReportSecAttackFlow", "ReportFireArms", "ReportVerifyInfoFlow",
            "ReportMrpcsFlow", "ReportPlayerBehavior", "ReportTeammatHurt", "ReportMisKillByTeammate",
            "ReportForbitPick", "ReportPlayerMoveRoute", "ReportPlayerPosition", "ReportVehicleMoveFlow",
            "ReportSecTgameMovingFlow", "ReportParachuteData", "SendTssSdkAntiDataToLobby",
            "ReportEquipmentFlow", "ReportAimFlow", "ReportPlayersPing", "ReportPlayerIP",
            "ReportPlayerFramePingRecord", "OnDSConnectionSaturated", "ReportDSNetSaturation",
            "ReportNetContinuousSaturate", "ReportDSNetRate", "SendClientStats", "SendServerAvgTickDelta",
            "ReportCircleFlow", "ClientSecMrpcsFlow", "SwiftHawk", "ClientSwiftHawk", "ClientSwiftHawkWithParams",
        }
        for _, f in ipairs(reports) do GC[f] = nop end
        GC.CheckReportSecAttackFlowWithAttackFlow = retFalse
        GC.CheckReportSecAttackFlow = retFalse
        local origState = GC.OnDSPlayerStateChanged
        GC.OnDSPlayerStateChanged = function(UID, State, bPure, bSafe, Param)
            local s = State and string.lower(tostring(State)) or ""
            local blocked = {
                ["cheatdetected"] = 1, ["connectionlost"] = 1, ["connectiontimeout"] = 1,
                ["connectionexception"] = 1, ["netdrivererror"] = 1, ["banned"] = 1, ["kicked"] = 1,
                ["suspended"] = 1, ["violationdetected"] = 1, ["integrityfailure"] = 1, ["securityviolation"] = 1,
            }
            if blocked[s] then return end
            if origState then pcall(origState, UID, State, bPure, bSafe, Param) end
        end
        GC.OnPlayerNetConnectionClosed = nop
        GC.OnPlayerActorChannelError = nop
        GC.OnPlayerRPCValidateFailed = nop
        GC.OnPlayerSpectateException = nop
        GC.OnShutdownAfterError = nop
        GC.IsBypassed = true
    end)
end

local function InitializeKillAllSubsystems()
    pcall(function()
        local subMgr = require("GameLua.GameCore.Module.Subsystem.SubsystemMgr")
        if not subMgr then return end
        local toKill = {
            "CoronaLabSubsystem", "PlayerSecurityInfoSubsystem", "ClientCircleFlowSubsystem",
            "ModifierExceptionSubsystem", "SimulateCharacterSubsystem", "ShootVerifySubSystemClient",
            "HiggsBosonComponent", "ClientReportPlayerSubsystem", "DSReportPlayerSubsystem",
            "ClientHawkEyePatrolSubsystem", "DSHawkEyePatrolSubsystem", "ClientDataStatistcsSubsystem",
            "AFKReportorSubsystem", "BehaviorScoreSubsystem", "FileCheckSubsystem",
            "MemoryCheckSubsystem", "SpeedCheckSubsystem", "WallCheckSubsystem",
            "AvatarExceptionSubsystem", "GameReportSubsystem", "ClientSecMrpcsFlowSubsystem",
            "MrpcsFlowSubsystem", "CircleFlowSubsystem", "SwiftHawkSubsystem",
            "AntiCheatSubsystem", "IntegrityCheckSubsystem", "SignatureVerifySubsystem",
            "MD5CheckSubsystem", "PakVerifySubsystem",
        }
        for _, name in ipairs(toKill) do
            local sub = subMgr:Get(name)
            if sub then
                for k, v in pairs(sub) do
                    if type(v) == "function" and (k:find("Report") or k:find("Send") or k:find("Upload") or k:find("Verify") or k:find("Check") or k:find("Validate") or k:find("Scan") or k:find("Detect") or k:find("Collect") or k:find("Flow") or k:find("Heartbeat")) then
                        pcall(function() sub[k] = nop end)
                    end
                end
                if sub.timer then pcall(function() sub:RemoveGameTimer(sub.timer) end) end
                if sub.heartbeatTimer then pcall(function() sub:RemoveGameTimer(sub.heartbeatTimer) end) end
                if sub.reportTimer then pcall(function() sub:RemoveGameTimer(sub.reportTimer) end) end
            end
        end
    end)
end

local function InitializeFinalProtection()
    pcall(function()
        for _, flag in ipairs({ "ENABLE_REPORT", "ENABLE_ANTI_CHEAT", "ENABLE_SECURITY", "ENABLE_TELEMETRY", "ENABLE_ANALYTICS", "ENABLE_CRASH_REPORT", "ENABLE_PERFORMANCE_REPORT" }) do
            if _G[flag] then _G[flag] = false end
        end
        local origReq = require
        local blocked = {
            "HiggsBosonComponent", "PlayerSecurityInfoSubsystem", "CoronaLabSubsystem",
            "ClientCircleFlowSubsystem", "ModifierExceptionSubsystem", "ShootVerifySubSystemClient",
            "ClientReportPlayerSubsystem", "DSReportPlayerSubsystem",
        }
        _G.require = function(m)
            for _, b in ipairs(blocked) do if m:find(b) then return {} end end
            return origReq(m)
        end
    end)
end

local function InitializeDetectionBypass()
    pcall(function()
        if _G.RootDetector then
            _G.RootDetector.IsRooted = function() return false end
            _G.RootDetector.CheckRoot = function() return false end
            _G.RootDetector.ReportRoot = function() return end
            _G.RootDetector.Detect = function() return false end
        end
        if _G.EmulatorDetector then
            _G.EmulatorDetector.IsEmulator = function() return false end
            _G.EmulatorDetector.CheckEmulator = function() return false end
            _G.EmulatorDetector.ReportEmulator = function() return end
            _G.EmulatorDetector.Detect = function() return false end
        end
        if _G.DebugDetector then
            _G.DebugDetector.IsDebugged = function() return false end
            _G.DebugDetector.CheckDebugger = function() return false end
            _G.DebugDetector.Detect = function() return false end
        end
        if _G.VMDetector then
            _G.VMDetector.IsVM = function() return false end
            _G.VMDetector.CheckVM = function() return false end
            _G.VMDetector.Detect = function() return false end
        end
    end)
end

function M.HookNetManager2()
    if M._netManagerHooked then return end
    local NetManager = _G.NetManager or package.loaded["client.network.comm.NetManager"]
    if not NetManager then return end
    local blockedIds = {
        [1892132977] = true, [446448067] = true, [405316045] = true, [1565531910] = true,
        [686687933] = true, [690542060] = true, [618341891] = true, [713385013] = true,
        [1201435516] = true, [1840825462] = true, [320480793] = true, [692004049] = true,
        [516985564] = true, [272454958] = true, [1753800026] = true, [1456190924] = true,
        [531325468] = true, [1536865603] = true, [254751271] = true, [541713612] = true,
        [1368962459] = true, [1221327655] = true, [498733479] = true, [718633438] = true,
        [1547223713] = true, [382030028] = true,
    }
    local blockedReqs = {
        ["suspicious_flag_req"] = true, ["get_ban_id_req"] = true, ["on_zeus_update_rsp"] = true,
        ["grome_enter_battle_result"] = true, ["report_game_activity"] = true, ["update_client_map_info"] = true,
        ["update_node_count_req"] = true, ["report_res_download_log"] = true, ["report_grome_link_err"] = true,
        ["device_not_support_grome_link"] = true, ["report_minitv_raw_event_req"] = true,
        ["report_test_battle_ping"] = true, ["report_lobby_ping"] = true,
        ["report_collect_detail_tlog"] = true, ["report_player_voice_status_in_team"] = true,
        ["report_marketing_agreement"] = true, ["eugdpr_report_tlog_req"] = true,
        ["report_minor_compliance_auth_flow_req"] = true, ["client_table_batch_req"] = true,
        ["get_content_by_dropids"] = true, ["client_timeout_report_req"] = true,
        ["report_unrealnet_exception"] = true, ["report_unrealnet_event"] = true,
        ["report_client_frame_details"] = true, ["report_client_net_continuous_saturate"] = true,
        ["report_battle_ping"] = true, ["battle_client_sync_allstar_auth_check_result_req"] = true,
        ["log_sensitivity_settings_in_training"] = true, ["batch_button_click_log"] = true,
        ["get_fresher_info_req"] = true, ["get_mode_shield_v2_req"] = true,
        ["get_evaluation_req"] = true, ["heart_beat"] = true,
        ["get_all_skin_list_req"] = true, ["put_on_weapon_wear_req"] = true,
    }
    if NetManager then
        NetManager.SendHeartbeat = function() return true end
        NetManager.SendKeepAlive = function() return true end
        NetManager.heartbeatInterval = 999999
    end
    local _orig_SendPkg = NetManager.SendPkg
    NetManager.SendPkg = function(id, ...)
        local info = NetManager.FindMsgInfo and NetManager.FindMsgInfo(id)
        local reqName = info and info.req or "unknown"
        if blockedIds[id] or blockedReqs[reqName] then return end
        return _orig_SendPkg(id, ...)
    end
    if _G.NetUtil and _G.NetUtil.SendPkg then
        local _orig_NetUtilSend = _G.NetUtil.SendPkg
        _G.NetUtil.SendPkg = function(req, ...)
            if blockedReqs[req] then return end
            return _orig_NetUtilSend(req, ...)
        end
    end
    M._netManagerHooked = true
end

local function ShowBypassPopup()
    if _G.BypassPopupShown then return end
    _G.BypassPopupShown = true
    pcall(function()
        local CommonMsgBoxMgr = require("client.slua.logic.common.logic_common_msg_box")
        local Web = require("client.slua.logic.url.logic_webview_sdk")
        local function onClickTele() Web:OpenURL("https://t.me/zenkoadmin") end
        local msg = "BYPASS AKTIF!\n\nAnti-Cheat: OFF\nAnti-Report: OFF\nAnti-Scan: OFF\nHiggsBoson: DISABLED\nTSS SDK: BLOCKED\n\nTELEGRAM @ZENKOADMIN"
        CommonMsgBoxMgr.Show(2, "ZENKO MOD BYPASS", msg, onClickTele, nil, "TELEGRAM")
    end)
end

function M.DeleteFolder(path)
    if type(path) ~= "string" or path == "" then M.WriteLog("[DeleteFolder] Path invalid"); return false end
    M.WriteLog("[DeleteFolder] Coba hapus folder: " .. path)
    local ok, err = pcall(function() Client.DeleteDirectory(path) end)
    if not ok then M.WriteLog("[DeleteFolder] Gagal: " .. tostring(err)); return false end
    M.WriteLog("[DeleteFolder] Sukses: " .. path)
    return true
end

function M.DeleteFile(path)
    if type(path) ~= "string" or path == "" then M.WriteLog("[DeleteFile] Path invalid"); return false end
    M.WriteLog("[DeleteFile] Coba hapus file: " .. path)
    local ok, err = pcall(function() Client.DeleteFile(path) end)
    if not ok then M.WriteLog("[DeleteFile] Gagal: " .. tostring(err)); return false end
    M.WriteLog("[DeleteFile] Sukses: " .. path)
    return true
end

function M.DeleteSavedFile(fileName)
    if type(fileName) ~= "string" or fileName == "" then M.WriteLog("[DeleteSavedFile] Nama file invalid"); return false end
    local ok, err = pcall(function()
        local base = Client.ProjectSavedDir()
        if not string.match(base, "/$") then base = base .. "/" end
        local filePath = base .. fileName
        M.WriteLog("[DeleteSavedFile] Hapus: " .. filePath)
        Client.DeleteFile(filePath)
    end)
    if not ok then M.WriteLog("[DeleteSavedFile] Gagal: " .. tostring(err)); return false end
    M.WriteLog("[DeleteSavedFile] Sukses")
    return true
end

function M.DeleteSavedFolder(folderName)
    local base = Client.ProjectSavedDir()
    if not string.match(base, "/$") then base = base .. "/" end
    local path = base .. folderName
    M.WriteLog("[DeleteSavedFolder] Hapus: " .. path)
    local ok, err = pcall(function() Client.DeleteDirectory(path) end)
    if ok then M.WriteLog("[DeleteSavedFolder] Sukses"); return true
      else M.WriteLog("[DeleteSavedFolder] Gagal: " .. tostring(err)); return false end
end

function M.DeleteMultiple()
    if _G.__DeleteMultipleDone then return end
    _G.__DeleteMultipleDone = true
    local folders = { "CachePaks", "Logs", "pixuicache", "PufferEifs0", "PufferEifs1", "PufferTmpDir" }
    local files = { "coverversion.ini", "GameErrorNoRecords", "ODPakData.txt", "SrcVersion.ini", "StatEventReportedFlag", "SyncLoadInfo.txt" }
    for _, folderName in ipairs(folders) do M.DeleteSavedFolder(folderName) end
    for _, fileName in ipairs(files) do M.DeleteSavedFile(fileName) end
    M.DeleteFolder("/storage/emulated/0/Android/data/com.tencent.ig/files/log")
end

local function runTick()
    local bypassSuccess = true
    print("[ULTIMATE BYPASS] Mulai inisialisasi...")
    bypassSuccess = SafeCall("bypass1", M.HookNetManager2) and bypassSuccess
    bypassSuccess = SafeCall("SLUABypass", InitializeSLUABypass) and bypassSuccess
    bypassSuccess = SafeCall("MD5Bypass", InitializeMD5Bypass) and bypassSuccess
    bypassSuccess = SafeCall("SkinBypass", InitializeSkinBypass) and bypassSuccess
    bypassSuccess = SafeCall("LogBlocker", InitializeLogBlocker) and bypassSuccess
    bypassSuccess = SafeCall("ScannerBlocker", InitializeScannerBlocker) and bypassSuccess
    bypassSuccess = SafeCall("ReplayTelemetryBlocker", InitializeReplayTelemetryBlocker) and bypassSuccess
    bypassSuccess = SafeCall("ReportFlowBlocker", InitializeReportFlowBlocker) and bypassSuccess
    bypassSuccess = SafeCall("PlayerSecurityBypass", InitializePlayerSecurityBypass) and bypassSuccess
    bypassSuccess = SafeCall("ClientFlowBypass", InitializeClientFlowBypass) and bypassSuccess
    bypassSuccess = SafeCall("SwiftHawkBypass", InitializeSwiftHawkBypass) and bypassSuccess
    bypassSuccess = SafeCall("CoronaLabBypass", InitializeCoronaLabBypass) and bypassSuccess
    bypassSuccess = SafeCall("ModifierExceptionBypass", InitializeModifierExceptionBypass) and bypassSuccess
    bypassSuccess = SafeCall("SimulateCharacterLocationBypass", InitializeSimulateCharacterLocationBypass) and bypassSuccess
    bypassSuccess = SafeCall("ShootVerificationBypass", InitializeShootVerificationBypass) and bypassSuccess
    bypassSuccess = SafeCall("NetworkPacketBlock", InitializeNetworkPacketBlock) and bypassSuccess
    bypassSuccess = SafeCall("HiggsBosonBypass", InitializeHiggsBosonBypass) and bypassSuccess
    bypassSuccess = SafeCall("AntiCheatHooks", InitializeAntiCheatHooks) and bypassSuccess
    bypassSuccess = SafeCall("AntiReport", InitializeAntiReport) and bypassSuccess
    bypassSuccess = SafeCall("GameplayBypass", InitializeGameplayBypass) and bypassSuccess
    bypassSuccess = SafeCall("KillAllSubsystems", InitializeKillAllSubsystems) and bypassSuccess
    bypassSuccess = SafeCall("DetectionBypass", InitializeDetectionBypass) and bypassSuccess
    bypassSuccess = SafeCall("FinalProtection", InitializeFinalProtection) and bypassSuccess
    bypassSuccess = SafeCall("bypass1", bypass1) and bypassSuccess
    if bypassSuccess then
        print("[ULTIMATE BYPASS] Selesai - Semua Sistem Keamanan Dimatikan")
        print("[ZENKO] Bypass Selesai!")
        Notify("√ BYPASS AKTIF! TELEGRAM @ZENKOADMIN")
        ShowBypassPopup()
      else
        print("[ULTIMATE BYPASS] Beberapa modul gagal - cek log")
        Notify("✗ BYPASS GAGAL! CEK LOG")
    end
    _G.BypassStatus = { IsActive = bypassSuccess, Version = "3.1.0", Time = os.time() }
    pcall(function()
        local GameplayData = require("GameLua.GameCore.Data.GameplayData")
        local pc = GameplayData.GetPlayerController()
        if slua.isValid(pc) then
            if pc.HiggsBoson then pc.HiggsBoson.bMHActive = false end
            if pc.HiggsBosonComponent then pc.HiggsBosonComponent.bMHActive = false end
        end
    end)
end

function M.OnBypass()
    M.DeleteMultiple()
    pcall(function() require("common.time_ticker").AddTimerOnce(0.5, runTick) end)
end

function M.Bypass()
    local path = "/storage/emulated/0/Android/data/com.tencent.ig/files/ZENKO/1.lua"
    local chunk, err = loadfile(path)
    if not chunk then return end
    local ok, mod = pcall(chunk)
    if not ok then return end
    if mod and type(mod.BaseHook) == "function" then pcall(mod.BaseHook) end
end

-- ============================================================
-- MAIN RUN
-- ============================================================
function Run(beginPlaySelf)
    local localPlayer = M.GetLocalChar()
    local owner = beginPlaySelf or localPlayer

    if not M._runInitialized then
        M._runInitialized = true
        --    M.OnBypass()

        local skinLoaded = M.LoadSkinData()
        M.LoadVehicleSkins()

        -- BuildSkinMaps tetap jalan walau SkinData.dat gagal load: daftar statis
        -- 251 resID weapon sudah cukup untuk mengisi WeaponSkinList/menu.
        M.BuildSkinMaps()
        if skinLoaded then
            M.BuildOutfitLists()
            M.WriteLog("[SkinLoader] Sistem skin dinamis siap")
          else
            M.WriteLog("[SkinLoader] Pakai data skin statis fallback")
        end

        M.InitModMenuTab()
        M.InitItemUpgradeSystem()
        M.InitDepotInject()
    end

    if owner then
        local ownerObj = owner
        pcall(function() ownerObj = owner.Object or owner end)

        if localPlayer and ownerObj == localPlayer then
            if not _G.WelcomeShown then M.TryShowWelcome() end
            M.StartAdvancedSystems(owner)
            M._tickRunning = true
          else
            M.WriteLog("[SkinLoader] Skip sistem player: localPlayer invalid")
        end
    end

    -- KillMessage selalu dipasang: hook-nya sendiri no-op kalau tidak ada skin mod.
    -- Kalau digate toggle, hook tidak pernah terpasang saat toggle dinyalakan belakangan.
    if not M._killMsgHooked then
        M.HookKillMessage()
        M._killMsgHooked = true
    end
    if not M._hooksApplied then
        M._hooksApplied = true
        if _G.ZenkoConfig.EnableVehicleSkin then M.HookVehicleEffect() end
    end
end

_G.Zenko = M

-- ============================================================
-- AUTO-RUN + PROMISE WATCHER (Re-Entry Support)
-- ============================================================
local ok, err = pcall(Run, nil)
if not ok then M.WriteLog("[Zenko] Auto-run error: " .. tostring(err)) end

function M.WatchPlayerSpawn()
    local Promise = require("common.Promise")

    local function waitLoop()
        Promise.Helper.IngameAwait(0.1, function()
            return M.GetLocalChar() ~= nil
        end):Then(function()
            local char = M.GetLocalChar()
            if not char then
                waitLoop()
                return
            end

            if M._lastOwner ~= char then
                M._lastOwner = char
                M._tickRunning = false
                pcall(Run, char)
                M.WriteLog("[Zenko] Player spawn terdeteksi, sistem dijalankan")
              elseif not M._tickRunning then
                pcall(Run, char)
            end

            waitLoop()
        end)
    end

    waitLoop()
end

pcall(M.WatchPlayerSpawn)
