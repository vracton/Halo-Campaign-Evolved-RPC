local VERSION = 2
local UPDATE_INTERVAL_MS = 1000
local RETRY_COOLDOWN_SECONDS = 3
local APP_DIR = (os.getenv("LOCALAPPDATA") or ".") .. "\\HaloCAERPC"
local STATE_PATH = APP_DIR .. "\\state.json"
local TEMP_PATH = APP_DIR .. "\\state.tmp"
local SCRIPT_PATH = debug.getinfo(1, "S").source:gsub("^@", "")

local MISSIONS = {
    A15 = "The Pillar of Autumn",
    A30 = "Halo",
    A50 = "The Truth and Reconciliation",
    B30 = "The Silent Cartographer",
    B40 = "Assault on the Control Room",
    C10 = "343 Guilty Spark",
    C20 = "The Library",
    C45 = "Two Betrayals",
    D20 = "Keyes",
    D40 = "The Maw",
    E10 = "Boarding Action",
    E20 = "The Most Dangerous Game",
    E30 = "Heavy Burden",
}

local collection_running = false
local write_running = false
local pending_snapshot = nil
local snapshot_ready = false
local current_chapter = nil
local chapter_hook_registered = false
local chapter_hook_retry_at = 0

local cache = {
    player_controller = nil,
    player_controller_address = nil,
    campaign_world = nil,
    world_address = nil,
    world_name = nil,
    objective_block = nil,
    objective_block_address = nil,
    weapon_cradle = nil,
    weapon_cradle_address = nil,
    world_retry_at = 0,
    objective_retry_at = 0,
    weapon_retry_at = 0,
}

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

local function clear_world_and_hud_cache()
    cache.player_controller = nil
    cache.player_controller_address = nil
    cache.campaign_world = nil
    cache.world_address = nil
    cache.world_name = nil
    cache.objective_block = nil
    cache.objective_block_address = nil
    cache.weapon_cradle = nil
    cache.weapon_cradle_address = nil
    cache.world_retry_at = 0
    cache.objective_retry_at = 0
    cache.weapon_retry_at = 0
    current_chapter = nil
end

local function text_parameter_to_string(parameter)
    local ok, text = pcall(function()
        local value = parameter and parameter:get() or nil
        if type(value) == "string" then
            return value
        end
        return value and value:ToString() or nil
    end)
    return ok and text ~= "" and text or nil
end

-- Chapter cards are transient, so remember the latest title delivered to the HUD.
local function capture_chapter_title(_, title_text, title_text_2, title_text_3)
    local title = text_parameter_to_string(title_text)
        or text_parameter_to_string(title_text_2)
        or text_parameter_to_string(title_text_3)
    if title then
        current_chapter = title
    end
end

local function ensure_chapter_hook()
    if chapter_hook_registered or os.time() < chapter_hook_retry_at then
        return
    end

    local ok = pcall(function()
        RegisterHook(
            "/Game/Blueprints/BP_MeteoriteHUD.BP_MeteoriteHUD_C:OnCutsceneTitleChanged",
            capture_chapter_title
        )
    end)
    if ok then
        chapter_hook_registered = true
    else
        chapter_hook_retry_at = os.time() + RETRY_COOLDOWN_SECONDS
    end
end

local function discover_campaign_world()
    if os.time() < cache.world_retry_at then
        return nil
    end

    local controllers = FindAllOf("PlayerController") or {}
    for _, controller in ipairs(controllers) do
        if is_live(controller) then
            local ok, world = pcall(function()
                return controller:GetWorld()
            end)
            if ok and is_live(world) then
                local full_name = world:GetFullName()
                local world_address = world:GetAddress()
                if full_name:find("/Game/Levels/Halo1/Solo/", 1, true) then
                    if cache.world_address
                        and (world_address ~= cache.world_address or full_name ~= cache.world_name) then
                        clear_world_and_hud_cache()
                    end
                    cache.player_controller = controller
                    cache.player_controller_address = controller:GetAddress()
                    cache.campaign_world = world
                    cache.world_address = world_address
                    cache.world_name = full_name
                    return full_name
                end
            end
        end
    end

    cache.world_retry_at = os.time() + RETRY_COOLDOWN_SECONDS
    return nil
end

local function read_campaign_world_name()
    if cache.player_controller
        and (not is_live(cache.player_controller)
            or cache.player_controller:GetAddress() ~= cache.player_controller_address) then
        cache.player_controller = nil
        cache.player_controller_address = nil
    end
    if cache.campaign_world
        and (not is_live(cache.campaign_world)
            or cache.campaign_world:GetAddress() ~= cache.world_address) then
        clear_world_and_hud_cache()
    end

    if cache.player_controller and cache.campaign_world then
        local ok, current_world = pcall(function()
            return cache.player_controller:GetWorld()
        end)
        if ok and is_live(current_world) then
            local full_name = current_world:GetFullName()
            local current_world_address = current_world:GetAddress()
            if current_world_address ~= cache.world_address or full_name ~= cache.world_name then
                -- A world transition invalidates every cached HUD reference.
                local controller = cache.player_controller
                local controller_address = cache.player_controller_address
                clear_world_and_hud_cache()
                if full_name:find("/Game/Levels/Halo1/Solo/", 1, true) then
                    cache.player_controller = controller
                    cache.player_controller_address = controller_address
                    cache.campaign_world = current_world
                    cache.world_address = current_world_address
                    cache.world_name = full_name
                    return full_name
                end
                cache.world_retry_at = os.time() + RETRY_COOLDOWN_SECONDS
                return nil
            end
            return full_name
        end

        clear_world_and_hud_cache()
    end

    return discover_campaign_world()
end

local function read_mission()
    local world_name = read_campaign_world_name()
    if not world_name then
        return nil
    end

    local normalized_name = string.upper(world_name)
    for component in normalized_name:gmatch("[^/%s%.:]+") do
        if MISSIONS[component] then
            return MISSIONS[component]
        end
    end

    for component in normalized_name:gmatch("[^/%s%.:]+") do
        local level_code = component:match("^([A-Z]%d%d)[_%-]")
        if level_code and MISSIONS[level_code] then
            return MISSIONS[level_code]
        end
    end

    return nil
end

local function read_objective_text(block)
    local ok, text = pcall(function()
        return block.Text:ToString()
    end)
    return ok and text ~= "" and text or nil
end

local function read_objective()
    if cache.objective_block
        and (not is_live(cache.objective_block)
            or cache.objective_block:GetAddress() ~= cache.objective_block_address) then
        cache.objective_block = nil
        cache.objective_block_address = nil
    end
    if cache.objective_block then
        return read_objective_text(cache.objective_block)
    end
    if os.time() < cache.objective_retry_at then
        return nil
    end

    local blocks = FindAllOf("RichTextBlock") or {}
    for _, block in ipairs(blocks) do
        if is_live(block) then
            local full_name = block:GetFullName()
            if full_name:find(".WBP_HUD_Main_C_", 1, true)
                and full_name:find(".ObjectivesPanel.", 1, true)
                and full_name:find(".ObjectiveTextBlock", 1, true) then
                -- Keep the block cached even while its current text is empty.
                cache.objective_block = block
                cache.objective_block_address = block:GetAddress()
                return read_objective_text(block)
            end
        end
    end

    cache.objective_retry_at = os.time() + RETRY_COOLDOWN_SECONDS
    return nil
end

local function read_weapon_from_cradle(widget)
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
    return nil
end

local function read_primary_weapon_id()
    if cache.weapon_cradle
        and (not is_live(cache.weapon_cradle)
            or cache.weapon_cradle:GetAddress() ~= cache.weapon_cradle_address) then
        cache.weapon_cradle = nil
        cache.weapon_cradle_address = nil
    end
    if not cache.weapon_cradle and os.time() >= cache.weapon_retry_at then
        local widgets = FindAllOf("UserWidget") or {}
        for _, widget in ipairs(widgets) do
            if is_live(widget) then
                local full_name = widget:GetFullName()
                if full_name:find("WBP_WeaponCradle_C ", 1, true) == 1
                    and full_name:find(".WBP_HUD_Main_C_", 1, true) then
                    cache.weapon_cradle = widget
                    cache.weapon_cradle_address = widget:GetAddress()
                    break
                end
            end
        end

        if not cache.weapon_cradle then
            cache.weapon_retry_at = os.time() + RETRY_COOLDOWN_SECONDS
        end
    end

    -- Resolve the current component and actor every time so weapon swaps stay live.
    return cache.weapon_cradle and read_weapon_from_cradle(cache.weapon_cradle) or nil
end

local function collect_unreal_state()
    ensure_chapter_hook()
    local mission = read_mission()
    local objective = nil
    local primary_weapon_id = nil
    if mission then
        objective = read_objective()
        primary_weapon_id = read_primary_weapon_id()
    end

    return {
        version = VERSION,
        mission = mission,
        chapter = mission and current_chapter or nil,
        objective = objective,
        primaryWeaponId = primary_weapon_id,
        difficulty = nil,
        scriptPath = SCRIPT_PATH,
    }
end

local function write_snapshot(snapshot)
    local json = string.format(
        "{\"version\":%d,\"updatedAt\":%d,\"mission\":%s,\"chapter\":%s,\"objective\":%s,\"primaryWeaponId\":%s,\"difficulty\":%s,\"scriptPath\":%s}",
        snapshot.version,
        os.time() * 1000,
        json_string(snapshot.mission),
        json_string(snapshot.chapter),
        json_string(snapshot.objective),
        json_string(snapshot.primaryWeaponId),
        json_string(snapshot.difficulty),
        json_string(snapshot.scriptPath)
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
    -- Transfer a completed game-thread snapshot before clearing the shared handoff.
    if snapshot_ready and not write_running then
        local snapshot = pending_snapshot
        pending_snapshot = nil
        snapshot_ready = false

        write_running = true
        local ok, error_message = pcall(write_snapshot, snapshot)
        write_running = false
        if not ok then
            print("[HCERPCProbe] " .. tostring(error_message) .. "\n")
        end
    end

    if not collection_running and not snapshot_ready and pending_snapshot == nil then
        collection_running = true
        ExecuteInGameThread(function()
            local ok, snapshot_or_error = pcall(collect_unreal_state)
            if ok then
                -- Only this plain-data snapshot crosses back to the background loop.
                pending_snapshot = snapshot_or_error
                snapshot_ready = true
            else
                print("[HCERPCProbe] " .. tostring(snapshot_or_error) .. "\n")
            end
            collection_running = false
        end)
    end

    return false
end)
