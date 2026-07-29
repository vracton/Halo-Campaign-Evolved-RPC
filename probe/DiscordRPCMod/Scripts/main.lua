local VERSION = 1
local UPDATE_INTERVAL_MS = 1000
local RETRY_COOLDOWN_SECONDS = 3
local PROFILE_BATCH_SIZE = 5
local APP_DIR = (os.getenv("LOCALAPPDATA") or ".") .. "\\HaloCAERPC"
local STATE_PATH = APP_DIR .. "\\state.json"
local TEMP_PATH = APP_DIR .. "\\state.tmp"
-- local PROFILE_PATH = APP_DIR .. "\\telemetry-profile.jsonl"
local SCRIPT_PATH = debug.getinfo(1, "S").source:gsub("^@", "")
local SESSION_STARTED_AT = os.time() * 1000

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

local collection_running = false
local write_running = false
local pending_snapshot = nil
local snapshot_ready = false
local find_all_used = false
local scan_free_write_count = 0
local profile_sequence = 0
local active_profile = nil
local profile_buffer = {}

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

local function now_ms()
    return os.clock() * 1000
end

local function mark_invalidation(reason)
    if active_profile then
        if active_profile.invalidations == "" then
            active_profile.invalidations = reason
        else
            active_profile.invalidations = active_profile.invalidations .. "," .. reason
        end
    end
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

local function clear_world_and_hud_cache(reason)
    if reason then
        mark_invalidation(reason)
    end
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
end

local function discover_campaign_world()
    if os.time() < cache.world_retry_at then
        return nil
    end

    find_all_used = true
    local scan_start = now_ms()
    local controllers = FindAllOf("PlayerController") or {}
    active_profile.playerControllerScanMs = now_ms() - scan_start
    active_profile.playerControllerCandidates = #controllers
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
                        clear_world_and_hud_cache("world_changed_during_discovery")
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
        mark_invalidation("player_controller_invalid")
        cache.player_controller = nil
        cache.player_controller_address = nil
    end
    if cache.campaign_world
        and (not is_live(cache.campaign_world)
            or cache.campaign_world:GetAddress() ~= cache.world_address) then
        clear_world_and_hud_cache("campaign_world_invalid")
    end

    if cache.player_controller and cache.campaign_world then
        active_profile.worldCacheHit = true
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
                clear_world_and_hud_cache("world_changed")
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

        clear_world_and_hud_cache("world_read_failed")
    end

    active_profile.worldCacheHit = false
    return discover_campaign_world()
end

local function read_mission()
    local world_name = read_campaign_world_name()
    if not world_name then
        return nil
    end

    local level_code = world_name:match("/Solo/([^/%.]+)")
    return level_code and MISSIONS[string.upper(level_code)] or nil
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
        mark_invalidation("objective_block_invalid")
        cache.objective_block = nil
        cache.objective_block_address = nil
    end
    if cache.objective_block then
        active_profile.objectiveCacheHit = true
        return read_objective_text(cache.objective_block)
    end
    active_profile.objectiveCacheHit = false
    if os.time() < cache.objective_retry_at then
        return nil
    end

    find_all_used = true
    local scan_start = now_ms()
    local blocks = FindAllOf("RichTextBlock") or {}
    active_profile.richTextBlockScanMs = now_ms() - scan_start
    active_profile.richTextBlockCandidates = #blocks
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
        mark_invalidation("weapon_cradle_invalid")
        cache.weapon_cradle = nil
        cache.weapon_cradle_address = nil
    end
    active_profile.weaponCacheHit = cache.weapon_cradle ~= nil
    if not cache.weapon_cradle and os.time() >= cache.weapon_retry_at then
        find_all_used = true
        local scan_start = now_ms()
        local widgets = FindAllOf("UserWidget") or {}
        active_profile.userWidgetScanMs = now_ms() - scan_start
        active_profile.userWidgetCandidates = #widgets
        for _, widget in ipairs(widgets) do
            if is_live(widget) then
                local full_name = widget:GetFullName()
                if full_name:find("WBP_WeaponCradle_C ", 1, true) == 1
                    and full_name:find(".WBP_HUD_Main_C_", 1, true) then
                    cache.weapon_cradle = widget
                    cache.weapon_cradle_address = widget:GetAddress()
                    active_profile.weaponCacheHit = false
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
    find_all_used = false
    active_profile = {
        invalidations = "",
        worldCacheHit = false,
        objectiveCacheHit = false,
        weaponCacheHit = false,
        playerControllerScanMs = 0,
        playerControllerCandidates = 0,
        richTextBlockScanMs = 0,
        richTextBlockCandidates = 0,
        userWidgetScanMs = 0,
        userWidgetCandidates = 0,
    }

    local collection_start = now_ms()
    local stage_start = now_ms()
    local mission = read_mission()
    active_profile.missionMs = now_ms() - stage_start

    local objective = nil
    local primary_weapon_id = nil
    active_profile.objectiveMs = 0
    active_profile.weaponMs = 0
    if mission then
        stage_start = now_ms()
        objective = read_objective()
        active_profile.objectiveMs = now_ms() - stage_start

        stage_start = now_ms()
        primary_weapon_id = read_primary_weapon_id()
        active_profile.weaponMs = now_ms() - stage_start
    end
    active_profile.gameThreadMs = now_ms() - collection_start

    local used_find_all_of = find_all_used
    local profile = active_profile
    active_profile = nil

    return {
        version = VERSION,
        mission = mission,
        objective = objective,
        primaryWeaponId = primary_weapon_id,
        difficulty = nil,
        scriptPath = SCRIPT_PATH,
        usedFindAllOf = used_find_all_of,
        invalidations = profile.invalidations,
        worldCacheHit = profile.worldCacheHit,
        objectiveCacheHit = profile.objectiveCacheHit,
        weaponCacheHit = profile.weaponCacheHit,
        gameThreadMs = profile.gameThreadMs,
        missionMs = profile.missionMs,
        objectiveMs = profile.objectiveMs,
        weaponMs = profile.weaponMs,
        playerControllerScanMs = profile.playerControllerScanMs,
        playerControllerCandidates = profile.playerControllerCandidates,
        richTextBlockScanMs = profile.richTextBlockScanMs,
        richTextBlockCandidates = profile.richTextBlockCandidates,
        userWidgetScanMs = profile.userWidgetScanMs,
        userWidgetCandidates = profile.userWidgetCandidates,
    }
end

local function append_profile(
    snapshot,
    updated_at,
    serialization_ms,
    temp_write_ms,
    replace_ms,
    write_total_ms,
    state_write_ok
)
    profile_sequence = profile_sequence + 1
    local line = string.format(
        "{\"sessionStartedAt\":%d,\"sequence\":%d,\"updatedAt\":%d,\"mission\":%s,\"usedFindAllOf\":%s,\"scanFreeWriteCount\":%d,\"invalidations\":%s,\"worldCacheHit\":%s,\"objectiveCacheHit\":%s,\"weaponCacheHit\":%s,\"gameThreadMs\":%.3f,\"missionMs\":%.3f,\"objectiveMs\":%.3f,\"weaponMs\":%.3f,\"playerControllerScanMs\":%.3f,\"playerControllerCandidates\":%d,\"richTextBlockScanMs\":%.3f,\"richTextBlockCandidates\":%d,\"userWidgetScanMs\":%.3f,\"userWidgetCandidates\":%d,\"serializationMs\":%.3f,\"tempWriteMs\":%.3f,\"replaceMs\":%.3f,\"writeTotalMs\":%.3f,\"stateWriteOk\":%s}",
        SESSION_STARTED_AT,
        profile_sequence,
        updated_at,
        json_string(snapshot.mission),
        tostring(snapshot.usedFindAllOf),
        scan_free_write_count,
        json_string(snapshot.invalidations),
        tostring(snapshot.worldCacheHit),
        tostring(snapshot.objectiveCacheHit),
        tostring(snapshot.weaponCacheHit),
        snapshot.gameThreadMs,
        snapshot.missionMs,
        snapshot.objectiveMs,
        snapshot.weaponMs,
        snapshot.playerControllerScanMs,
        snapshot.playerControllerCandidates,
        snapshot.richTextBlockScanMs,
        snapshot.richTextBlockCandidates,
        snapshot.userWidgetScanMs,
        snapshot.userWidgetCandidates,
        serialization_ms,
        temp_write_ms,
        replace_ms,
        write_total_ms,
        tostring(state_write_ok)
    )

    table.insert(profile_buffer, line)
    if #profile_buffer < PROFILE_BATCH_SIZE then
        return
    end

    local batch = table.concat(profile_buffer, "\n")
    local file = io.open(PROFILE_PATH, "ab")
    if not file then
        return
    end

    file:write(batch, "\n")
    file:close()
    profile_buffer = {}
    print("[HCERPCProbe] Profile batch:\n" .. batch .. "\n")
end

local function write_snapshot(snapshot)
    local write_start = now_ms()
    if not snapshot.usedFindAllOf then
        scan_free_write_count = scan_free_write_count + 1
    end

    local mission = snapshot.mission
    if mission then
        mission = mission .. " " .. tostring(scan_free_write_count)
    end

    local updated_at = os.time() * 1000
    local serialization_start = now_ms()
    local json = string.format(
        "{\"version\":%d,\"updatedAt\":%d,\"mission\":%s,\"objective\":%s,\"primaryWeaponId\":%s,\"difficulty\":%s,\"scriptPath\":%s}",
        snapshot.version,
        updated_at,
        json_string(mission),
        json_string(snapshot.objective),
        json_string(snapshot.primaryWeaponId),
        json_string(snapshot.difficulty),
        json_string(snapshot.scriptPath)
    )
    local serialization_ms = now_ms() - serialization_start

    local temp_write_start = now_ms()
    local file = io.open(TEMP_PATH, "wb")
    if not file then
        append_profile(
            snapshot,
            updated_at,
            serialization_ms,
            now_ms() - temp_write_start,
            0,
            now_ms() - write_start,
            false
        )
        return
    end

    file:write(json)
    file:close()
    local temp_write_ms = now_ms() - temp_write_start

    local replace_start = now_ms()
    os.remove(STATE_PATH)
    local state_write_ok = os.rename(TEMP_PATH, STATE_PATH) ~= nil
    local replace_ms = now_ms() - replace_start
    append_profile(
        snapshot,
        updated_at,
        serialization_ms,
        temp_write_ms,
        replace_ms,
        now_ms() - write_start,
        state_write_ok
    )
end

os.execute('mkdir "' .. APP_DIR .. '" >nul 2>nul')
print("[HCERPCProbe] Writing telemetry to " .. STATE_PATH .. "\n")
print("[HCERPCProbe] Writing profile data to " .. PROFILE_PATH .. "\n")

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
