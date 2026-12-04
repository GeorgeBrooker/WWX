package.path = package.path .. ";.\\LuaSocket\\?.lua"
package.cpath = package.cpath .. ";.\\LuaSocket\\?.dll"

local socket = require("socket")

CAT = {}
local cat = {}
cat.spawned = {}
cat.nextGroupId = 8000
cat.tcpRequest = nil
cat.udpSocket = nil

local function clamp(value, minimum, maximum)
    value = tonumber(value)
    if not value then
        return minimum
    end
    return math.max(minimum, math.min(maximum, value))
end

local refreshRateMinutes = clamp(CIVILIAN_AIR_TRAFFIC.refresh_rate or 5, 0.0001, 1440)
local refreshRate = refreshRateMinutes * 60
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
    local now = timer.getTime()
    tracked.lastSeen = now
    tracked.lastUpdateTime = now
    tracked.data = aircraft

    local latitude = tonumber(aircraft.lat)
    local longitude = tonumber(aircraft.lon)
    local altitude = tonumber(aircraft.alt_baro_m)
    local speed = tonumber(aircraft.gs_ms)
    local track = tonumber(aircraft.track)

    if not latitude or not longitude then
        return
    end

    tracked.lastLatitude = latitude
    tracked.lastLongitude = longitude
    tracked.altitude = altitude or tracked.altitude or 10000
    tracked.speed = speed or tracked.speed or 230
    tracked.track = track or tracked.track or 0

    cat.setAircraftRoute(
        tracked,
        latitude,
        longitude,
        tracked.altitude,
        tracked.speed,
        tracked.track
    )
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
        lastUpdateTime = timer.getTime(),
        lastLatitude = latitude,
        lastLongitude = longitude,
        altitude = altitude,
        speed = speed,
        track = track,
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
    env.info("ADS-B TCP requesting /airspace", false)

    local request = cat.tcpRequest

    if request and request.socket then
        if request.stage == "send" or request.stage == "receive" or request.stage == "connect" then
            return
        end

        if request.stage == "idle" then
            request.stage = "send"
            request.sent = 0
            request.buffer = ""
            request.closed = nil
            timer.scheduleFunction(cat.advanceTcpRequest, nil, timer.getTime() + 0.05)
        end
        return
    end

    local tcp = socket.tcp()
    if not tcp then
        env.info("Failed to create ADS-B TCP socket", false)
        return
    end

    tcp:settimeout(0)

    cat.tcpRequest = {
        socket = tcp,
        stage = "connect",
        request = "GET /airspace HTTP/1.1\r\nHost: 127.0.0.1:35535\r\nConnection: keep-alive\r\n\r\n",
        sent = 0,
        buffer = "",
    }

    timer.scheduleFunction(cat.advanceTcpRequest, nil, timer.getTime() + 0.05)
end

local function extractHttpBody(text)
    local headerEnd = text:find("\r\n\r\n", 1, true)
    local separatorLength = 4
    if not headerEnd then
        headerEnd = text:find("\n\n", 1, true)
        separatorLength = 2
    end

    if not headerEnd then
        return nil
    end

    local headers = text:sub(1, headerEnd - 1)
    local body = text:sub(headerEnd + separatorLength)

    local status = headers:match("HTTP/%S+%s+(%d+)")
    if status and status ~= "200" then
        return nil, "HTTP status " .. status
    end

    local contentLength = headers:match("[Cc]ontent%-[Ll]ength:%s*(%d+)")
    if contentLength then
        local length = tonumber(contentLength)
        if length and #body >= length then
            return body:sub(1, length)
        end
        return nil
    end

    if body ~= "" then
        return body
    end

    return nil
end

function cat.advanceTcpRequest()
    local request = cat.tcpRequest
    if not request or not request.socket then
        return nil
    end

    local tcp = request.socket

    if request.stage == "connect" then
        local connected, connectError = tcp:connect("127.0.0.1", 35535)
        if connected or connectError == "already connected" then
            request.stage = "send"
        elseif connectError and connectError ~= "timeout" and
                connectError ~= "Operation now in progress" and
                connectError ~= "Operation already in progress" then
            env.info("ADS-B TCP connect failed: " .. tostring(connectError), false)
            tcp:close()
            cat.tcpRequest = nil
            return nil
        end
    end

    if request.stage == "send" then
        local remaining = request.request:sub(request.sent + 1)
        if remaining ~= "" then
            local sent, sendError, partialSent = tcp:send(remaining)
            sent = sent or partialSent or 0
            request.sent = request.sent + sent
            if request.sent < #request.request then
                if sendError and sendError ~= "timeout" then
                    env.info("ADS-B TCP send failed: " .. tostring(sendError), false)
                    tcp:close()
                    cat.tcpRequest = nil
                    return nil
                end
            end
        end

        if request.sent >= #request.request then
            request.stage = "receive"
        end
    end

    if request.stage == "receive" then
        while true do
            local text, receiveError, partialText = tcp:receive(4096)
            local chunk = text or partialText
            if chunk and chunk ~= "" then
                request.buffer = request.buffer .. chunk
            end

            if receiveError == "closed" then
                request.closed = true
                break
            end

            if not text then
                if receiveError and receiveError ~= "timeout" then
                    env.info("ADS-B TCP receive failed: " .. tostring(receiveError), false)
                    tcp:close()
                    cat.tcpRequest = nil
                    return nil
                end
                break
            end
        end

        local body, httpError = extractHttpBody(request.buffer)
        if httpError then
            env.info("ADS-B HTTP response failed: " .. httpError, false)
            tcp:close()
            cat.tcpRequest = nil
            return nil
        end

        if body or request.closed then
            if body then
                env.info("ADS-B TCP response length: " .. tostring(#body), false)
                local response, decodeError = decodeLuaTable(body)
                if not response then
                    env.info("ADS-B Lua-table decode failed: " .. tostring(decodeError), false)
                    request.stage = "idle"
                    request.buffer = ""
                    return nil
                end
                cat.processAirspace(response)
            end

            if request.closed then
                tcp:close()
                cat.tcpRequest = nil
            else
                request.stage = "idle"
                request.buffer = ""
            end
            return nil
        end
    end

    return timer.getTime() + 0.05
end

local function predictPosition(latitude, longitude, trackDegrees, speedMs, elapsedSeconds)
    if not latitude or not longitude or elapsedSeconds <= 0 or speedMs <= 0 then
        return latitude, longitude
    end

    local earthRadius = 6371000
    local angularDistance = (speedMs * elapsedSeconds) / earthRadius
    local bearing = math.rad(trackDegrees or 0)
    local lat1 = math.rad(latitude)
    local lon1 = math.rad(longitude)

    local lat2 = math.asin(
        math.sin(lat1) * math.cos(angularDistance)
        + math.cos(lat1) * math.sin(angularDistance) * math.cos(bearing)
    )
    local lon2 = lon1 + math.atan2(
        math.sin(bearing) * math.sin(angularDistance) * math.cos(lat1),
        math.cos(angularDistance) - math.sin(lat1) * math.sin(lat2)
    )

    lon2 = ((lon2 + math.pi) % (2 * math.pi)) - math.pi
    return math.deg(lat2), math.deg(lon2)
end

function cat.setAircraftRoute(tracked, latitude, longitude, altitude, speed, track)
    local point = coord.LLtoLO(latitude, longitude, altitude)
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
                            },
                        },
                    },
                },
            })
        end
    end
end

function cat.interpolateAircraft()
    local now = timer.getTime()
    local forecastSeconds = 30

    for _, tracked in pairs(cat.spawned) do
        local elapsed = math.max(0, now - tracked.lastUpdateTime)
        if elapsed <= staleTimeoutSeconds then
            local latitude, longitude = predictPosition(
                tracked.lastLatitude,
                tracked.lastLongitude,
                tracked.track,
                tracked.speed,
                elapsed + forecastSeconds
            )

            if latitude and longitude then
                cat.setAircraftRoute(
                    tracked,
                    latitude,
                    longitude,
                    tracked.altitude,
                    tracked.speed,
                    tracked.track
                )
            end
        end
    end
end

local interpolationRate = 1

local function interpolationLoop()
    cat.interpolateAircraft()
    return timer.getTime() + interpolationRate
end

local function pollLoop()
    cat.requestAirspace()
    return timer.getTime() + refreshRate
end

local function cleanupLoop()
    cat.cleanStaleAircraft()
    return timer.getTime() + 10
end

local heartbeatRate = 1

local function heartbeatLoop()
    cat.requestHeartbeat()
    return timer.getTime() + heartbeatRate
end

local function normalizeTrafficConfig()
    local zone = trigger.misc.getZone("civ-traffic")
    local fallbackLatitude = tonumber(CIVILIAN_AIR_TRAFFIC.lat)
    local fallbackLongitude = tonumber(CIVILIAN_AIR_TRAFFIC.lon)
    local fallbackRange = clamp(CIVILIAN_AIR_TRAFFIC.range, 1, 250)

    if not zone or not zone.point then
        env.info("Civilian air traffic zone civ-traffic not found; using configured lat/lon/range", false)
        return clamp(fallbackLatitude, -90, 90), clamp(fallbackLongitude, -180, 180), math.floor(fallbackRange + 0.5)
    end

    local latitudeRaw, longitudeRaw = coord.LOtoLL(zone.point)
    local radiusMeters = tonumber(zone.radius)

    local latitude = tonumber(latitudeRaw)
    local longitude = tonumber(longitudeRaw)

    if not latitude or not longitude or latitude < -90 or latitude > 90 or
            longitude < -180 or longitude > 180 or not radiusMeters or radiusMeters <= 0 then
        env.info("Civilian air traffic zone civ-traffic is invalid; using configured lat/lon/range", false)
        return clamp(fallbackLatitude, -90, 90), clamp(fallbackLongitude, -180, 180), math.floor(fallbackRange + 0.5)
    end

    local radiusNm = clamp(radiusMeters / 1852, 1, 250)
    radiusNm = math.floor(radiusNm + 0.5)

    env.info(string.format(
        "Civilian air traffic zone civ-traffic normalized: lat=%.6f lon=%.6f range=%d NM",
        latitude,
        longitude,
        radiusNm
    ), false)

    return latitude, longitude, radiusNm
end

function CAT.init()
    local latitude, longitude, trafficRange = normalizeTrafficConfig()

    -- The Rust Clap parser expects decimal degrees, integer nautical miles,
    -- and refresh_rate in minutes. The Lua timer value is refreshRateMinutes * 60.
    latitude = string.format("%.6f", tonumber(latitude) or 0)
    longitude = string.format("%.6f", tonumber(longitude) or 0)
    trafficRange = math.floor(clamp(trafficRange, 1, 250) + 0.5)

    local args = string.format(
        '--adsb-lat %s --adsb-lon %s --adsb-range %d --refresh-rate %.6f',
        latitude,
        longitude,
        trafficRange,
        refreshRateMinutes
    )

    env.info("Starting ADS-B poller with arguments: " .. args, false)
    os.execute(string.format('start "" "%s" %s', pollerPath, args))

    timer.scheduleFunction(cleanupLoop, nil, timer.getTime() + 10)
    timer.scheduleFunction(interpolationLoop, nil, timer.getTime() + interpolationRate)
    cat.requestHeartbeat()
    cat.requestAirspace()
    timer.scheduleFunction(pollLoop, nil, timer.getTime() + refreshRate)
    env.info("Civilian air traffic socket started", false)
end

function cat.requestHeartbeat()
    if not cat.udpSocket then
        cat.udpSocket = socket.udp()
        if not cat.udpSocket then
            env.info("Failed to create ADS-B heartbeat socket", false)
            return
        end
        cat.udpSocket:settimeout(0)
        local _, peerError = cat.udpSocket:setpeername("127.0.0.1", 35535)
        if peerError then
            env.info("ADS-B heartbeat peer failed: " .. tostring(peerError), false)
            cat.udpSocket:close()
            cat.udpSocket = nil
            return
        end
    end

    local sent, sendError = cat.udpSocket:send("HEARTBEAT")
    if not sent then
        if sendError ~= "timeout" then
            env.info("ADS-B heartbeat send failed: " .. tostring(sendError), false)
        end
    end

    cat.udpSocket:receive(4096)
end