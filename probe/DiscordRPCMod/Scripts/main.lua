local VERSION = 1
local UPDATE_INTERVAL_MS = 1000
local APP_DIR = (os.getenv("LOCALAPPDATA") or ".") .. "\\HaloCAERPC"
local STATE_PATH = APP_DIR .. "\\state.json"
local TEMP_PATH = APP_DIR .. "\\state.tmp"
local SCRIPT_PATH = debug.getinfo(1, "S").source:gsub("^@", "")

local MISSIONS = {
    A10 = "The Pillar of Autumn",
    A30 = "Halo",
    A50 = "Truth and Reconciliation",
    B30 = "The Silent Cartographer",
    B40 = "Assault on the Control Room",
    C10 = "343 Guilty Spark",
    C20 = "The Library",
    C40 = "Two Betrayals",
    D20 = "Keyes",
    D40 = "The Maw",
}

local scan_running = false

local function is_live(object)
    return object
        and object:IsValid()
        and not object:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
end

local function json_string(value)
    if value == nil then
        return "null"
    end

    local escaped = tostring(value)
        :gsub("\\", "\\\\")
        :gsub("\"", "\\\"")
        :gsub("\b", "\\b")
        :gsub("\f", "\\f")
        :gsub("\n", "\\n")
        :gsub("\r", "\\r")
        :gsub("\t", "\\t")

    return "\"" .. escaped .. "\""
end

local function find_campaign_world()
    local controllers = FindAllOf("PlayerController") or {}
    for _, controller in ipairs(controllers) do
        if is_live(controller) then
            local ok, world = pcall(function()
                return controller:GetWorld()
            end)
            if ok and is_live(world) then
                local full_name = world:GetFullName()
                if full_name:find("/Game/Levels/Halo1/Solo/", 1, true) then
                    return full_name
                end
            end
        end
    end
    return nil
end

local function read_mission()
    local world_name = find_campaign_world()
    if not world_name then
        return nil
    end

    local level_code = world_name:match("/Solo/([^/%.]+)")
    return level_code and MISSIONS[string.upper(level_code)] or nil
end

local function read_objective()
    local blocks = FindAllOf("RichTextBlock") or {}
    for _, block in ipairs(blocks) do
        if is_live(block) then
            local full_name = block:GetFullName()
            if full_name:find(".WBP_HUD_Main_C_", 1, true)
                and full_name:find(".ObjectivesPanel.", 1, true)
                and full_name:find(".ObjectiveTextBlock", 1, true) then
                local ok, text = pcall(function()
                    return block.Text:ToString()
                end)
                if ok and text ~= "" then
                    return text
                end
            end
        end
    end
    return nil
end

local function read_primary_weapon_id()
    local widgets = FindAllOf("UserWidget") or {}
    for _, widget in ipairs(widgets) do
        if is_live(widget) then
            local full_name = widget:GetFullName()
            if full_name:find("WBP_WeaponCradle_C ", 1, true) == 1
                and full_name:find(".WBP_HUD_Main_C_", 1, true) then
                local ok, component = pcall(function()
                    return widget.PrimaryWeaponComponent
                end)
                if ok and is_live(component) then
                    local outer_ok, actor = pcall(function()
                        return component:GetOuter()
                    end)
                    if outer_ok and is_live(actor) then
                        return actor:GetClass():GetFName():ToString()
                    end

                    return component:GetFullName():match("(BP_[%w_]-WeaponActor_C)")
                end
            end
        end
    end
    return nil
end

local function write_state()
    local json = string.format(
        "{\"version\":%d,\"updatedAt\":%d,\"mission\":%s,\"objective\":%s,\"primaryWeaponId\":%s,\"difficulty\":null,\"scriptPath\":%s}",
        VERSION,
        os.time() * 1000,
        json_string(read_mission()),
        json_string(read_objective()),
        json_string(read_primary_weapon_id()),
        json_string(SCRIPT_PATH)
    )

    local file = io.open(TEMP_PATH, "wb")
    if not file then
        return
    end

    file:write(json)
    file:close()
    os.remove(STATE_PATH)
    os.rename(TEMP_PATH, STATE_PATH)
end

os.execute('mkdir "' .. APP_DIR .. '" >nul 2>nul')
print("[HCERPCProbe] Writing telemetry to " .. STATE_PATH .. "\n")

LoopAsync(UPDATE_INTERVAL_MS, function()
    if scan_running then
        return false
    end

    scan_running = true
    ExecuteInGameThread(function()
        local ok, error_message = pcall(write_state)
        if not ok then
            print("[HCERPCProbe] " .. tostring(error_message) .. "\n")
        end
        scan_running = false
    end)

    return false
end)
