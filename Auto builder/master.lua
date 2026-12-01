-- master.lua
-- SPHERE FLEET MASTER (Generalized for shapes)

local PROTOCOL = "sphere_fleet_v1"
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
-- LOAD STATE
--------------------------------------------------

if not fs.exists(STATE_FILE) then
    error("No configuration found! Run config.lua first.")
end

local f = fs.open(STATE_FILE, "r")
local state = textutils.unserialize(f.readAll())
f.close()

state.completed = state.completed or {}

local function save()
    local f = fs.open(STATE_FILE, "w")
    f.write(textutils.serialize(state))
    f.close()
end

--------------------------------------------------
-- DETERMINE EXTENT
--------------------------------------------------

local minLayer, maxLayer
local minRow, maxRow

if state.shapeType == "Circle" or state.shapeType == "Oval" then
    minLayer = 0
    maxLayer = 0
    minRow = -state.radiusZ
    maxRow = state.radiusZ
else
    minLayer = 0
    maxLayer = math.ceil(state.radiusY * 2)
    minRow = -state.radiusZ
    maxRow = state.radiusZ
end

--------------------------------------------------
-- TASK IDENTIFICATION
--------------------------------------------------

local function taskKey(layer, row)
    return layer .. ":" .. row
end

local function isDone(layer, row)
    return state.completed[taskKey(layer, row)] == true
end

local currentLayer = minLayer

local function advanceLayer()
    while currentLayer <= maxLayer do

        local complete = true

        for row = minRow, maxRow do
            if not isDone(currentLayer, row) then
                complete = false
                break
            end
        end

        if not complete then
            break
        end

        currentLayer = currentLayer + 1
    end
end

--------------------------------------------------
-- QUEUE
--------------------------------------------------

local pending = {}
local leased = {}
local workers = {}

local function rebuildQueue()
    pending = {}

    if currentLayer > maxLayer then return end

    for row = minRow, maxRow do
        if not isDone(currentLayer, row) then
            table.insert(pending, {
                layer = currentLayer,
                row = row
            })
        end
    end
end

local function taskIsLeased(layer, row)
    for _, lease in pairs(leased) do
        if lease.layer == layer and lease.row == row then
            return true
        end
    end

    return false
end

local function getTask()
    for i, task in ipairs(pending) do
        if not taskIsLeased(task.layer, task.row) then
            table.remove(pending, i)
            return task
        end
    end

    return nil
end

advanceLayer()
rebuildQueue()
save()

--------------------------------------------------
-- MONITOR LOGGING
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
    monitor.clear()
    monitor.setCursorPos(1, 1)
end

local function log(text)
    if not monitor then return end

    local _, h = monitor.getSize()
    local _, y = monitor.getCursorPos()

    if y > h then
        monitor.scroll(1)
        monitor.setCursorPos(1, h)
        y = h
    end

    monitor.write("[" .. os.date("%H:%M:%S") .. "] " .. text)
    monitor.setCursorPos(1, y + 1)
end

--------------------------------------------------
-- STATUS
--------------------------------------------------

local function status()
    local complete = 0
    local total = (maxLayer - minLayer + 1) * (maxRow - minRow + 1)

    for layer = minLayer, maxLayer do
        for row = minRow, maxRow do
            if isDone(layer, row) then
                complete = complete + 1
            end
        end
    end

    term.clear()
    term.setCursorPos(1, 1)

    print("================================")
    print("       SPHERE FLEET MASTER")
    print("================================")

    print("Master ID: " .. os.getComputerID())
    print("Shape: " .. state.shapeType)
    print("Center: " .. state.cx .. ", " .. state.cy .. ", " .. state.cz)
    print("Dock: " .. state.dockX .. ", " .. state.dockY .. ", " .. state.dockZ)
    print("Depo: " .. state.depoX .. ", " .. state.depoY .. ", " .. state.depoZ)
    print("Current layer: " .. currentLayer)
    print("")
    print("Completed rows: " .. complete .. "/" .. total)

    local active = 0

    for id, lease in pairs(leased) do
        active = active + 1
        print("Worker " .. id ..
            " | Layer " .. lease.layer ..
            " | Row " .. lease.row)
    end

    print("")
    print("Active workers: " .. active)
    print("Pending rows: " .. #pending)
end

--------------------------------------------------
-- MASTER LOOP
--------------------------------------------------

print("Master ID: " .. os.getComputerID())
print("Fleet online.")

while currentLayer <= maxLayer do

    local sender, msg = rednet.receive(PROTOCOL, 1)

    if sender and type(msg) == "table" then

        workers[sender] = workers[sender] or {}

        if msg.type == "REQUEST" then

            local task = getTask()

            if task then

                leased[sender] = {
                    layer = task.layer,
                    row = task.row,
                    lastSeen = os.clock()
                }

                workers[sender].status = "Working"

                log("Worker " .. sender .. " assigned Layer " ..
                    task.layer .. " Row " .. task.row)

                rednet.send(sender, {
                    type = "TASK",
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
                    dockZ = state.dockZ,
                    dockY = state.dockY,
                    dockFacing = state.dockFacing,
                    depoX = state.depoX,
                    depoZ = state.depoZ,
                    depoY = state.depoY,
                    depoFacing = state.depoFacing
                }, PROTOCOL)

            else

                local active = next(leased) ~= nil

                if active then
                    rednet.send(sender, {
                        type = "WAIT"
                    }, PROTOCOL)
                else
                    advanceLayer()
                    rebuildQueue()

                    if currentLayer > maxLayer then
                        break
                    end

                    rednet.send(sender, {
                        type = "WAIT"
                    }, PROTOCOL)
                end
            end

        elseif msg.type == "HEARTBEAT" then

            local lease = leased[sender]

            if lease
                and lease.layer == msg.layer
                and lease.row == msg.row then

                lease.lastSeen = os.clock()
            end

        elseif msg.type == "DONE" then

            local lease = leased[sender]

            if lease
                and lease.layer == msg.layer
                and lease.row == msg.row then

                state.completed[
                    taskKey(msg.layer, msg.row)
                ] = true

                leased[sender] = nil
                workers[sender].status = "Idle"

                log("Worker " .. sender .. " completed Layer " ..
                    msg.layer .. " Row " .. msg.row)

                save()

                advanceLayer()

                if currentLayer <= maxLayer then
                    rebuildQueue()
                end
            end
        end
    end

    --------------------------------------------------
    -- WORKER TIMEOUT / RECOVERY
    --------------------------------------------------

    for id, lease in pairs(leased) do

        if os.clock() - lease.lastSeen > LEASE_TIMEOUT then

            print("Worker " .. id .. " timed out.")
            log("Worker " .. id .. " timed out, requeuing Layer " ..
                lease.layer .. " Row " .. lease.row)

            table.insert(pending, {
                layer = lease.layer,
                row = lease.row
            })

            leased[id] = nil
            workers[id].status = "Disconnected"
        end
    end

    status()
end

rednet.broadcast({
    type = "FINISHED"
}, PROTOCOL)

log("Fleet complete! All rows finished.")

--------------------------------------------------
-- COMPLETE
--------------------------------------------------

save()

print("")
print("================================")
print("       BUILD COMPLETE!")
print("================================")
print("Every row has been completed.")
