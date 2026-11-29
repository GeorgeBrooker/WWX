package.path = package.path .. ";.\\LuaSocket\\?.lua"
package.cpath = package.cpath .. ";.\\LuaSocket\\?.dll"

local socket = require("socket")

CAT = {}
local cat = {}
cat.spawned = {}
cat.nextGroupId = 8000
cat.socket = nil

local refreshRate = tonumber(CIVILIAN_AIR_TRAFFIC.refresh_rate) or 6
local staleTimeoutSeconds = math.max(refreshRate * 3, 30)

local pollerPath = "C:\\WWX\\Plugins\\civilian_air_traffic\\wwx-adsb-poller.exe"
if DEBUG then
    pollerPath = "F:\\Games\\WWX\\Plugins\\civilian_air_traffic\\wwx-adsb-poller.exe"
end

local function decodeLuaTable(text)
    if type(text) ~= "string" or text == "" then
        return nil, "empty response"
    end

    local prefix = text:match("^%s*return") and "" or "return "
    local chunk, compileError = loadstring(prefix .. text)
    if not chunk then
        return nil, compileError
    end

    local ok, response = pcall(chunk)
    if not ok then
        return nil, response
    end

    if type(response) ~= "table" then
        return nil, "response is not a Lua table"
    end

    return response
end

function cat.removeAircraft(hex)
    local tracked = cat.spawned[hex]
    if not tracked then
        return
    end

    local group = Group.getByName(tracked.groupName)
    if group then
        group:destroy()
    end

    cat.spawned[hex] = nil
    env.info("Despawning civilian aircraft " .. tostring(tracked.callsign or hex), false)
end

function cat.cleanStaleAircraft()
    local now = timer.getTime()

    for hex, tracked in pairs(cat.spawned) do
        if now - tracked.lastSeen > staleTimeoutSeconds then
            cat.removeAircraft(hex)
        end
    end
end

function cat.updateAircraft(tracked, aircraft)
    tracked.callsign = aircraft.callsign or tracked.callsign
    tracked.lastSeen = timer.getTime()
    tracked.data = aircraft

    local latitude = tonumber(aircraft.lat)
    local longitude = tonumber(aircraft.lon)
    local altitude = tonumber(aircraft.alt_baro_m)
    local speed = tonumber(aircraft.gs_ms)
    local track = tonumber(aircraft.track)

    if not latitude or not longitude then
        return
    end

    local point = coord.LLtoLO(latitude, longitude, altitude or tracked.data.alt_baro_m or 10000)
    local heading = math.rad(track or 0)
    local unit = Unit.getByName(tracked.unitName)

    if unit and unit:isExist() then
        local controller = unit:getController()
        if controller then
            controller:setTask({
                id = "Mission",
                params = {
                    route = {
                        points = {
                            {
                                ["alt"] = altitude or 10000,
                                ["alt_type"] = "BARO",
                                ["type"] = "Turning Point",
                                ["action"] = "Turning Point",
                                ["x"] = point.x,
                                ["y"] = point.z,
                                ["speed"] = speed or 230,
                                ["speed_locked"] = true,
                                ["ETA"] = 0,
                                ["ETA_locked"] = true,
                                ["formation_template"] = "",
                                ["task"] = {
                                    ["id"] = "ComboTask",
                                    ["params"] = { ["tasks"] = {} },
                                },
                            },
                        },
                    },
                },
            })
        end
    end
end

function cat.spawnYak40(aircraft)
    local hex = tostring(aircraft.hex)
    local callsign = aircraft.callsign or hex
    local latitude = tonumber(aircraft.lat)
    local longitude = tonumber(aircraft.lon)
    local altitude = tonumber(aircraft.alt_baro_m) or 10000
    local speed = tonumber(aircraft.gs_ms) or 230
    local track = tonumber(aircraft.track) or 0

    if not latitude or not longitude then
        env.info("ADS-B aircraft has invalid coordinates: " .. hex, false)
        return nil
    end

    local point = coord.LLtoLO(latitude, longitude, altitude)
    local heading = math.rad(track)

    cat.nextGroupId = cat.nextGroupId + 1
    local groupId = cat.nextGroupId
    local groupName = "Civilian-ADS-B-" .. hex
    local unitName = groupName .. "-1"

    local waypoint = {
        ["alt"] = altitude,
        ["alt_type"] = "BARO",
        ["type"] = "Turning Point",
        ["action"] = "Turning Point",
        ["x"] = point.x,
        ["y"] = point.z,
        ["speed"] = speed,
        ["speed_locked"] = true,
        ["ETA"] = 0,
        ["ETA_locked"] = true,
        ["formation_template"] = "",
        ["task"] = {
            ["id"] = "ComboTask",
            ["params"] = { ["tasks"] = {} },
        },
    }

    local groupTable = {
        ["visible"] = false,
        ["hidden"] = false,
        ["uncontrollable"] = false,
        ["task"] = "Fly",
        ["taskSelected"] = true,
        ["start_time"] = 0,
        ["groupId"] = groupId,
        ["name"] = groupName,
        ["y"] = point.z,
        ["x"] = point.x,
        ["route"] = {
            ["routeRelativeTOT"] = false,
            ["points"] = { waypoint },
        },
        ["units"] = {
            [1] = {
                ["type"] = "Yak-40",
                ["name"] = unitName,
                ["unitId"] = groupId,
                ["skill"] = "Average",
                ["x"] = point.x,
                ["y"] = point.z,
                ["alt"] = altitude,
                ["alt_type"] = "BARO",
                ["heading"] = heading,
                ["speed"] = speed,
                ["callsign"] = callsign,
                ["playerCanDrive"] = false,
                ["onboard_num"] = tostring(groupId),
                ["livery_id"] = "",
            },
        },
    }

    local coalitionGroup = coalition.addGroup(country.id.CJTF_BLUE, Group.Category.AIRPLANE, groupTable)
    if not coalitionGroup then
        env.info("Failed to spawn civilian aircraft " .. hex, false)
        return nil
    end

    cat.spawned[hex] = {
        hex = hex,
        callsign = callsign,
        groupName = coalitionGroup:getName(),
        unitName = unitName,
        spawnedAt = timer.getTime(),
        lastSeen = timer.getTime(),
        data = aircraft,
    }

    env.info("Spawned civilian Yak-40 " .. callsign .. " (" .. hex .. ")", false)
    return cat.spawned[hex]
end

function cat.processAirspace(response)
    if not response or response.status ~= "ok" then
        env.info("ADS-B AIRSPACE response was not successful", false)
        return
    end

    local seen = {}
    if type(response.data) == "table" then
        for _, aircraft in ipairs(response.data) do
            if aircraft and aircraft.hex then
                local hex = tostring(aircraft.hex)
                seen[hex] = true

                local tracked = cat.spawned[hex]
                if tracked then
                    cat.updateAircraft(tracked, aircraft)
                else
                    cat.spawnYak40(aircraft)
                end
            end
        end
    elseif response.data ~= nil then
        env.info("ADS-B AIRSPACE response had invalid data", false)
    end

    cat.cleanStaleAircraft()
end

function cat.requestAirspace()
    if not cat.socket then
        cat.socket = socket.udp()
        cat.socket:settimeout(0.1)
        cat.socket:setpeername("127.0.0.1", 35535)
    end

    local sent, sendError = cat.socket:send("AIRSPACE")
    if not sent then
        env.info("ADS-B UDP send failed: " .. tostring(sendError), false)
        return
    end

    local text, receiveError = cat.socket:receive(65536)
    if not text then
        if receiveError ~= "timeout" then
            env.info("ADS-B UDP receive failed: " .. tostring(receiveError), false)
        end
        return
    end

    env.info("ADS-B UDP response length: " .. tostring(#text), false)

    local response, decodeError = decodeLuaTable(text)
    if not response then
        env.info("ADS-B Lua-table decode failed: " .. tostring(decodeError), false)
        return
    end

    cat.processAirspace(response)
end

local function pollLoop()
    cat.requestAirspace()
    return timer.getTime() + refreshRate
end

local function cleanupLoop()
    cat.cleanStaleAircraft()
    return timer.getTime() + 10
end

function CAT.init()
    local args = string.format(
        '--adsb-lat %s --adsb-lon %s --adsb-range %s --refresh-rate %s',
        tostring(CIVILIAN_AIR_TRAFFIC.lat),
        tostring(CIVILIAN_AIR_TRAFFIC.lon),
        tostring(CIVILIAN_AIR_TRAFFIC.range),
        tostring(refreshRate)
    )

    os.execute(string.format('start "" "%s" %s', pollerPath, args))

    timer.scheduleFunction(pollLoop, nil, timer.getTime() + refreshRate)
    timer.scheduleFunction(cleanupLoop, nil, timer.getTime() + 10)
    env.info("Civilian air traffic socket started", false)
end

CAT.init()