-- master.lua
-- FLEET MANAGER MASTER
-- Centralized config, build/mine work queues, drone registry,
-- and an interactive touchscreen monitor dashboard. All setup is
-- done on the monitor - no keyboard input required.

local PROTOCOL = "fleet_v2"
local STATE_FILE = "sphere_fleet_state"
local LEASE_TIMEOUT = 90

--------------------------------------------------
-- MODEM
--------------------------------------------------

local modem

for _, side in ipairs(peripheral.getNames()) do
    if peripheral.getType(side) == "modem" then
        modem = side
        break
    end
end

if not modem then error("Wireless modem not found!") end
rednet.open(modem)

--------------------------------------------------
-- MONITOR
--------------------------------------------------

local monitor

for _, side in ipairs(peripheral.getNames()) do
    if peripheral.getType(side) == "monitor" then
        monitor = peripheral.wrap(side)
        break
    end
end

if monitor then
    monitor.setTextScale(0.5)
end

--------------------------------------------------
-- MONITOR INPUT HELPERS (used for setup and config)
--------------------------------------------------

local function monitorAsk(label, default)
    if not monitor then error("Advanced Monitor required for setup!") end

    local value = tostring(default)

    local keys = {
        { "7", "8", "9" },
        { "4", "5", "6" },
        { "1", "2", "3" },
        { "-", "0", "<" }
    }

    while true do
        monitor.clear()
        monitor.setCursorPos(1, 1)
        monitor.write(label)
        monitor.setCursorPos(1, 2)
        monitor.write("Value: " .. value)

        local localButtons = {}
        local startY = 4

        for r, row in ipairs(keys) do
            for c, key in ipairs(row) do
                local bx = (c - 1) * 4 + 1
                local by = startY + r - 1

                monitor.setCursorPos(bx, by)
                monitor.write("[" .. key .. "]")

                table.insert(localButtons, { x1 = bx, x2 = bx + 2, y = by, key = key })
            end
        end

        local okY = startY + #keys + 1
        monitor.setCursorPos(1, okY)
        monitor.write("[OK]")
        table.insert(localButtons, { x1 = 1, x2 = 4, y = okY, key = "OK" })

        local _, _, mx, my = os.pullEvent("monitor_touch")
        local pressed = nil

        for _, b in ipairs(localButtons) do
            if my == b.y and mx >= b.x1 and mx <= b.x2 then
                pressed = b.key
                break
            end
        end

        if pressed == "OK" then
            local n = tonumber(value)
            if n then return math.floor(n) end
        elseif pressed == "<" then
            value = value:sub(1, -2)
            if value == "" or value == "-" then value = "0" end
        elseif pressed == "-" then
            if value:sub(1, 1) == "-" then
                value = value:sub(2)
            else
                value = "-" .. value
            end
        elseif pressed then
            if value == "0" then value = pressed
            else value = value .. pressed end
        end
    end
end

local function monitorChoice(label, options)
    if not monitor then error("Advanced Monitor required for setup!") end

    monitor.clear()
    monitor.setCursorPos(1, 1)
    monitor.write(label)

    local localButtons = {}

    for i, opt in ipairs(options) do
        local by = 2 + i
        monitor.setCursorPos(1, by)
        monitor.write("[" .. opt .. "]")
        table.insert(localButtons, { x1 = 1, x2 = #opt + 2, y = by, value = opt })
    end

    while true do
        local _, _, mx, my = os.pullEvent("monitor_touch")

        for _, b in ipairs(localButtons) do
            if my == b.y and mx >= b.x1 and mx <= b.x2 then
                return b.value
            end
        end
    end
end

local function monitorFacing(label)
    local names = { "East (0)", "South (1)", "West (2)", "North (3)" }
    local choice = monitorChoice(label, names)

    for i, name in ipairs(names) do
        if name == choice then return i - 1 end
    end

    return 0
end

--------------------------------------------------
-- LOAD STATE (boots straight to the dashboard; every
-- section can be configured later from the monitor)
--------------------------------------------------

local state

if fs.exists(STATE_FILE) then
    local f = fs.open(STATE_FILE, "r")
    state = textutils.unserialize(f.readAll())
    f.close()
else
    state = {
        shapeType = "Sphere",
        cx = 0, cy = 64, cz = 0,
        radiusX = 10, radiusY = 10, radiusZ = 10,
        dockX = 0, dockY = 64, dockZ = 0, dockFacing = 0,
        depoX = 0, depoY = 64, depoZ = 0, depoFacing = 0,
        reproX = 0, reproY = 64, reproZ = 0, reproFacing = 0,
        quarryX1 = 0, quarryY1 = 60, quarryZ1 = 0,
        quarryX2 = 20, quarryY2 = 10, quarryZ2 = 20
    }
end

state.completed = state.completed or {}
state.mineCompleted = state.mineCompleted or {}

-- Fill in defaults for fields added after this state file was created,
-- so older saves don't crash.
state.quarryX1 = state.quarryX1 or state.cx
state.quarryY1 = state.quarryY1 or state.cy
state.quarryZ1 = state.quarryZ1 or state.cz
state.quarryX2 = state.quarryX2 or (state.cx + 10)
state.quarryY2 = state.quarryY2 or (state.cy - 10)
state.quarryZ2 = state.quarryZ2 or (state.cz + 10)
state.reproX = state.reproX or state.dockX
state.reproY = state.reproY or state.dockY
state.reproZ = state.reproZ or state.dockZ
state.reproFacing = state.reproFacing or state.dockFacing

local function save()
    local f = fs.open(STATE_FILE, "w")
    f.write(textutils.serialize(state))
    f.close()
end

--------------------------------------------------
-- BUILD QUEUE (rows within layers)
--------------------------------------------------

local buildMinLayer, buildMaxLayer
local buildMinRow, buildMaxRow
local buildCurrentLayer

local function recomputeBuildExtents()
    if state.shapeType == "Circle" or state.shapeType == "Oval" then
        buildMinLayer = 0
        buildMaxLayer = 0
        buildMinRow = -state.radiusZ
        buildMaxRow = state.radiusZ
    else
        buildMinLayer = 0
        buildMaxLayer = math.ceil(state.radiusY * 2)
        buildMinRow = -state.radiusZ
        buildMaxRow = state.radiusZ
    end

    buildCurrentLayer = buildMinLayer
end

recomputeBuildExtents()

local function buildTaskKey(layer, row)
    return layer .. ":" .. row
end

local function buildIsDone(layer, row)
    return state.completed[buildTaskKey(layer, row)] == true
end

local function advanceBuildLayer()
    while buildCurrentLayer <= buildMaxLayer do
        local complete = true

        for row = buildMinRow, buildMaxRow do
            if not buildIsDone(buildCurrentLayer, row) then
                complete = false
                break
            end
        end

        if not complete then break end
        buildCurrentLayer = buildCurrentLayer + 1
    end
end

local buildPending = {}
local buildLeased = {}

local function rebuildBuildQueue()
    buildPending = {}

    if buildCurrentLayer > buildMaxLayer then return end

    for row = buildMinRow, buildMaxRow do
        if not buildIsDone(buildCurrentLayer, row) then
            table.insert(buildPending, { layer = buildCurrentLayer, row = row })
        end
    end
end

local function buildTaskIsLeased(layer, row)
    for _, lease in pairs(buildLeased) do
        if lease.layer == layer and lease.row == row then return true end
    end
    return false
end

local function getBuildTask()
    for i, task in ipairs(buildPending) do
        if not buildTaskIsLeased(task.layer, task.row) then
            table.remove(buildPending, i)
            return task
        end
    end
    return nil
end

advanceBuildLayer()
rebuildBuildQueue()

--------------------------------------------------
-- MINE QUEUE (one column per X,Z in the quarry)
--------------------------------------------------

local mineMinX, mineMaxX, mineMinZ, mineMaxZ, mineTopY, mineBottomY

local function recomputeMineExtents()
    mineMinX, mineMaxX = math.min(state.quarryX1, state.quarryX2), math.max(state.quarryX1, state.quarryX2)
    mineMinZ, mineMaxZ = math.min(state.quarryZ1, state.quarryZ2), math.max(state.quarryZ1, state.quarryZ2)
    mineTopY, mineBottomY = math.max(state.quarryY1, state.quarryY2), math.min(state.quarryY1, state.quarryY2)
end

recomputeMineExtents()

local function mineKey(x, z)
    return x .. ":" .. z
end

local function mineIsDone(x, z)
    return state.mineCompleted[mineKey(x, z)] == true
end

local minePending = {}
local mineLeased = {}

local function rebuildMineQueue()
    minePending = {}

    for x = mineMinX, mineMaxX do
        for z = mineMinZ, mineMaxZ do
            if not mineIsDone(x, z) then
                table.insert(minePending, { x = x, z = z })
            end
        end
    end
end

local function mineTaskIsLeased(x, z)
    for _, lease in pairs(mineLeased) do
        if lease.x == x and lease.z == z then return true end
    end
    return false
end

local function getMineTask()
    for i, task in ipairs(minePending) do
        if not mineTaskIsLeased(task.x, task.z) then
            table.remove(minePending, i)
            return task
        end
    end
    return nil
end

rebuildMineQueue()
save()

--------------------------------------------------
-- ON-DEMAND CONFIGURATION (tap buttons on the dashboard)
--------------------------------------------------

local function configureBuildWizard()
    state.shapeType = monitorChoice("What shape?", { "Circle", "Sphere", "Oval", "Oval Sphere" })

    state.cx = monitorAsk("Center X", state.cx)
    state.cy = monitorAsk("Center Y", state.cy)
    state.cz = monitorAsk("Center Z", state.cz)

    if state.shapeType == "Circle" then
        local r = monitorAsk("Radius", state.radiusX or 10)
        state.radiusX, state.radiusZ = r, r
        state.radiusY = nil

    elseif state.shapeType == "Sphere" then
        local r = monitorAsk("Radius", state.radiusX or 10)
        state.radiusX, state.radiusY, state.radiusZ = r, r, r

    elseif state.shapeType == "Oval" then
        state.radiusX = monitorAsk("Width Radius X", state.radiusX or 15)
        state.radiusZ = monitorAsk("Depth Radius Z", state.radiusZ or 10)
        state.radiusY = nil

    elseif state.shapeType == "Oval Sphere" then
        state.radiusX = monitorAsk("Width Radius X", state.radiusX or 15)
        state.radiusZ = monitorAsk("Depth Radius Z", state.radiusZ or 10)
        local bottomY = monitorAsk("Bottom Y", 50)
        local topY = monitorAsk("Top Y", 78)
        state.cy = (bottomY + topY) / 2
        state.radiusY = (topY - bottomY) / 2
    end

    -- A new shape/size invalidates old build progress.
    state.completed = {}
    recomputeBuildExtents()
    rebuildBuildQueue()
    save()
end

local function configureMineWizard()
    state.quarryX1 = monitorAsk("Quarry Corner 1 X", state.quarryX1)
    state.quarryY1 = monitorAsk("Quarry Corner 1 Y", state.quarryY1)
    state.quarryZ1 = monitorAsk("Quarry Corner 1 Z", state.quarryZ1)
    state.quarryX2 = monitorAsk("Quarry Corner 2 X", state.quarryX2)
    state.quarryY2 = monitorAsk("Quarry Corner 2 Y", state.quarryY2)
    state.quarryZ2 = monitorAsk("Quarry Corner 2 Z", state.quarryZ2)

    -- A new quarry area invalidates old mine progress.
    state.mineCompleted = {}
    recomputeMineExtents()
    rebuildMineQueue()
    save()
end

local function configureStationsWizard()
    state.dockX = monitorAsk("Dock X", state.dockX)
    state.dockY = monitorAsk("Dock Y", state.dockY)
    state.dockZ = monitorAsk("Dock Z", state.dockZ)
    state.dockFacing = monitorFacing("Dock Facing")

    state.depoX = monitorAsk("Depo X", state.depoX)
    state.depoY = monitorAsk("Depo Y", state.depoY)
    state.depoZ = monitorAsk("Depo Z", state.depoZ)
    state.depoFacing = monitorFacing("Depo Facing")

    state.reproX = monitorAsk("Repro X", state.reproX)
    state.reproY = monitorAsk("Repro Y", state.reproY)
    state.reproZ = monitorAsk("Repro Z", state.reproZ)
    state.reproFacing = monitorFacing("Repro Facing")

    save()
end

--------------------------------------------------
-- DRONE REGISTRY
--------------------------------------------------

local drones = {}

local function ensureDrone(id)
    if not drones[id] then
        drones[id] = {
            role = "BUILD",
            fuel = "?",
            x = "?", y = "?", z = "?",
            action = "Unknown",
            detail = "",
            lastSeen = os.clock()
        }
    end
    return drones[id]
end

--------------------------------------------------
-- LOG (computer's own terminal)
--------------------------------------------------

local recentLogs = {}

local function log(text)
    table.insert(recentLogs, "[" .. os.date("%H:%M:%S") .. "] " .. text)
    if #recentLogs > 10 then table.remove(recentLogs, 1) end
end

--------------------------------------------------
-- MONITOR DASHBOARD
--------------------------------------------------

local buttons = {}
local monitorPage = 1

local function drawButton(x, y, label, action)
    monitor.setCursorPos(x, y)
    monitor.write(label)
    table.insert(buttons, { x1 = x, x2 = x + #label - 1, y = y, action = action })
end

local function redrawMonitor()
    if not monitor then return end

    buttons = {}
    monitor.clear()

    local w, h = monitor.getSize()

    monitor.setCursorPos(1, 1)
    monitor.write("FLEET MANAGER - Master " .. os.getComputerID())
    monitor.setCursorPos(1, 2)
    monitor.write("Build pending:" .. #buildPending .. " Mine pending:" .. #minePending)

    drawButton(1, 3, "[Config Build]", { type = "CONFIG_BUILD" })
    drawButton(16, 3, "[Config Mine]", { type = "CONFIG_MINE" })
    drawButton(30, 3, "[Config Stations]", { type = "CONFIG_STATIONS" })

    local ids = {}
    for id in pairs(drones) do table.insert(ids, id) end
    table.sort(ids)

    local rowsPerDrone = 4
    local usableRows = h - 5
    local perPage = math.max(1, math.floor(usableRows / rowsPerDrone))
    local totalPages = math.max(1, math.ceil(#ids / perPage))

    if monitorPage > totalPages then monitorPage = totalPages end
    if monitorPage < 1 then monitorPage = 1 end

    local startIdx = (monitorPage - 1) * perPage + 1
    local endIdx = math.min(startIdx + perPage - 1, #ids)

    local row = 5

    for i = startIdx, endIdx do
        local id = ids[i]
        local d = drones[id]

        monitor.setCursorPos(1, row)
        monitor.write("Drone " .. id .. "  Fuel:" .. tostring(d.fuel))

        monitor.setCursorPos(1, row + 1)
        monitor.write((d.role or "IDLE") .. " " .. (d.detail or "") ..
            " (" .. tostring(d.x) .. "," .. tostring(d.y) .. "," .. tostring(d.z) .. ")")

        drawButton(1, row + 2, "[Build]", { type = "ROLE", droneId = id, role = "BUILD" })
        drawButton(9, row + 2, "[Mine]", { type = "ROLE", droneId = id, role = "MINE" })
        drawButton(16, row + 2, "[Reproduce]", { type = "ROLE", droneId = id, role = "REPRODUCE" })
        drawButton(28, row + 2, "[Idle]", { type = "ROLE", droneId = id, role = "IDLE" })

        row = row + rowsPerDrone
    end

    monitor.setCursorPos(1, h)
    monitor.write("Page " .. monitorPage .. "/" .. totalPages)

    drawButton(w - 9, h, "<Prev", { type = "PAGE", delta = -1 })
    drawButton(w - 4, h, "Next>", { type = "PAGE", delta = 1 })
end

local function handleTouch(mx, my)
    for _, btn in ipairs(buttons) do
        if my == btn.y and mx >= btn.x1 and mx <= btn.x2 then
            if btn.action.type == "ROLE" then
                local id = btn.action.droneId
                ensureDrone(id).role = btn.action.role

                rednet.send(id, { type = "ROLE", role = btn.action.role }, PROTOCOL)
                log("Set Drone " .. id .. " role to " .. btn.action.role)

            elseif btn.action.type == "PAGE" then
                monitorPage = monitorPage + btn.action.delta

            elseif btn.action.type == "CONFIG_BUILD" then
                configureBuildWizard()
                log("Build configuration updated")

            elseif btn.action.type == "CONFIG_MINE" then
                configureMineWizard()
                log("Mine quarry configuration updated")

            elseif btn.action.type == "CONFIG_STATIONS" then
                configureStationsWizard()
                log("Dock/Depo/Repro stations updated")
            end

            redrawMonitor()
            return
        end
    end
end

--------------------------------------------------
-- TERMINAL STATUS
--------------------------------------------------

local function redrawTerminal()
    term.clear()
    term.setCursorPos(1, 1)

    print("================================")
    print("     FLEET MANAGER MASTER")
    print("================================")
    print("Master ID: " .. os.getComputerID())
    print("Shape: " .. state.shapeType)
    print("Center: " .. state.cx .. ", " .. state.cy .. ", " .. state.cz)
    print("Build pending: " .. #buildPending .. "  Mine pending: " .. #minePending)
    print("")
    print("-- Drones --")

    local ids = {}
    for id in pairs(drones) do table.insert(ids, id) end
    table.sort(ids)

    for _, id in ipairs(ids) do
        local d = drones[id]
        print("#" .. id .. " " .. (d.role or "IDLE") ..
            " fuel:" .. tostring(d.fuel) ..
            " (" .. tostring(d.x) .. "," .. tostring(d.y) .. "," .. tostring(d.z) .. ") " ..
            tostring(d.detail))
    end

    print("")
    print("-- Recent Log --")
    for _, line in ipairs(recentLogs) do
        print(line)
    end
end

--------------------------------------------------
-- MESSAGE HANDLING
--------------------------------------------------

local function handleMessage(senderID, msg)
    local d = ensureDrone(senderID)
    d.lastSeen = os.clock()

    if msg.type == "TELEMETRY" then
        d.fuel = msg.fuel
        d.x, d.y, d.z = msg.x, msg.y, msg.z
        d.action = msg.action
        d.detail = msg.detail

        if msg.role then d.role = msg.role end

    elseif msg.type == "REQUEST" then
        local role = d.role or "BUILD"

        if role == "BUILD" then
            local task = getBuildTask()

            if task then
                buildLeased[senderID] = { layer = task.layer, row = task.row }

                log("Drone " .. senderID .. " assigned Build Layer " ..
                    task.layer .. " Row " .. task.row)

                rednet.send(senderID, {
                    type = "TASK",
                    taskType = "BUILD",
                    layer = task.layer,
                    row = task.row,
                    shapeType = state.shapeType,
                    cx = state.cx,
                    cy = state.cy,
                    cz = state.cz,
                    radiusX = state.radiusX,
                    radiusY = state.radiusY,
                    radiusZ = state.radiusZ,
                    dockX = state.dockX,
                    dockY = state.dockY,
                    dockZ = state.dockZ,
                    dockFacing = state.dockFacing,
                    depoX = state.depoX,
                    depoY = state.depoY,
                    depoZ = state.depoZ,
                    depoFacing = state.depoFacing
                }, PROTOCOL)
            else
                advanceBuildLayer()
                rebuildBuildQueue()
                rednet.send(senderID, { type = "WAIT" }, PROTOCOL)
            end

        elseif role == "MINE" then
            local task = getMineTask()

            if task then
                mineLeased[senderID] = { x = task.x, z = task.z }

                log("Drone " .. senderID .. " assigned Mine column " ..
                    task.x .. "," .. task.z)

                rednet.send(senderID, {
                    type = "TASK",
                    taskType = "MINE",
                    x = task.x,
                    z = task.z,
                    topY = mineTopY,
                    bottomY = mineBottomY,
                    cy = state.cy,
                    radiusY = state.radiusY,
                    radiusZ = state.radiusZ,
                    dockX = state.dockX,
                    dockY = state.dockY,
                    dockZ = state.dockZ,
                    dockFacing = state.dockFacing,
                    depoX = state.depoX,
                    depoY = state.depoY,
                    depoZ = state.depoZ,
                    depoFacing = state.depoFacing
                }, PROTOCOL)
            else
                rednet.send(senderID, { type = "WAIT" }, PROTOCOL)
            end

        elseif role == "REPRODUCE" then
            log("Drone " .. senderID .. " attempting to reproduce")

            rednet.send(senderID, {
                type = "TASK",
                taskType = "REPRODUCE",
                reproX = state.reproX,
                reproY = state.reproY,
                reproZ = state.reproZ,
                reproFacing = state.reproFacing,
                cy = state.cy,
                radiusY = state.radiusY,
                radiusZ = state.radiusZ,
                dockX = state.dockX,
                dockY = state.dockY,
                dockZ = state.dockZ
            }, PROTOCOL)

            -- One-shot action; fall back to idle until reassigned.
            d.role = "IDLE"

        else
            rednet.send(senderID, { type = "WAIT" }, PROTOCOL)
        end

    elseif msg.type == "DONE" then
        if msg.taskType == "BUILD" then
            local lease = buildLeased[senderID]

            if lease and lease.layer == msg.layer and lease.row == msg.row then
                state.completed[buildTaskKey(msg.layer, msg.row)] = true
                buildLeased[senderID] = nil

                log("Drone " .. senderID .. " completed Build Layer " ..
                    msg.layer .. " Row " .. msg.row)

                save()
                advanceBuildLayer()
                rebuildBuildQueue()
            end

        elseif msg.taskType == "MINE" then
            local lease = mineLeased[senderID]

            if lease and lease.x == msg.x and lease.z == msg.z then
                state.mineCompleted[mineKey(msg.x, msg.z)] = true
                mineLeased[senderID] = nil

                log("Drone " .. senderID .. " finished mining column " ..
                    msg.x .. "," .. msg.z)

                save()
            end
        end

    elseif msg.type == "REPRODUCE_RESULT" then
        if msg.success then
            log("Drone " .. senderID .. " crafted a new turtle near " ..
                tostring(msg.x) .. "," .. tostring(msg.y) .. "," .. tostring(msg.z) ..
                " - run worker.lua on it to join the fleet.")
        else
            log("Drone " .. senderID .. " reproduction failed: " .. tostring(msg.reason))
        end
    end
end

--------------------------------------------------
-- TIMEOUT / RECOVERY
--------------------------------------------------

local function checkTimeouts()
    for id, lease in pairs(buildLeased) do
        local d = drones[id]

        if not d or os.clock() - d.lastSeen > LEASE_TIMEOUT then
            log("Drone " .. id .. " timed out, requeuing Build Layer " ..
                lease.layer .. " Row " .. lease.row)

            table.insert(buildPending, { layer = lease.layer, row = lease.row })
            buildLeased[id] = nil
        end
    end

    for id, lease in pairs(mineLeased) do
        local d = drones[id]

        if not d or os.clock() - d.lastSeen > LEASE_TIMEOUT then
            log("Drone " .. id .. " timed out, requeuing Mine column " ..
                lease.x .. "," .. lease.z)

            table.insert(minePending, { x = lease.x, z = lease.z })
            mineLeased[id] = nil
        end
    end
end

--------------------------------------------------
-- MASTER LOOP
--------------------------------------------------

log("Fleet manager online.")

redrawTerminal()
redrawMonitor()

local timerID = os.startTimer(1)

while true do
    local event, p1, p2, p3 = os.pullEvent()

    if event == "rednet_message" then
        local senderID, message, protocol = p1, p2, p3

        if protocol == PROTOCOL and type(message) == "table" then
            handleMessage(senderID, message)
        end

    elseif event == "monitor_touch" then
        local _, mx, my = p1, p2, p3
        handleTouch(mx, my)

    elseif event == "timer" and p1 == timerID then
        checkTimeouts()
        redrawTerminal()
        redrawMonitor()
        timerID = os.startTimer(1)
    end
end
