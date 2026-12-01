-- worker.lua
-- FLEET DRONE WORKER
-- Role-based: BUILD, MINE, REPRODUCE, or IDLE, assigned by the
-- master's monitor dashboard. Reports live telemetry so the
-- dashboard can show fuel, position, and current action.

local PROTOCOL = "fleet_v2"
local MASTER_ID
local FUEL_RESERVE = 1500
local TELEMETRY_INTERVAL = 4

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

if not modem then error("Wireless modem missing!") end
rednet.open(modem)

--------------------------------------------------
-- CONFIGURATION
--------------------------------------------------

local function ask(prompt, default)
    write(prompt .. " [" .. default .. "]: ")
    local s = read()
    return s == "" and default or tonumber(s)
end

term.clear()
term.setCursorPos(1, 1)

print("FLEET DRONE")
print("Computer ID: " .. os.getComputerID())
print("")

MASTER_ID = ask("Master computer ID", 0)

--------------------------------------------------
-- GPS
--------------------------------------------------

local x, y, z = gps.locate(5, false)

if not x then error("GPS unavailable!") end

x = math.floor(x + 0.5)
y = math.floor(y + 0.5)
z = math.floor(z + 0.5)

--------------------------------------------------
-- CALIBRATE FACING
--------------------------------------------------

local bx, by, bz = gps.locate(5, false)

if not turtle.forward() then
    error("Clear the block ahead for calibration.")
end

-- GPS trilateration can lag a moment behind the turtle's actual
-- move, so retry a few times before giving up.
local ax, ay, az
local moved = false

for attempt = 1, 6 do
    sleep(0.5)
    ax, ay, az = gps.locate(5, false)

    if ax then
        local checkDx = math.floor(ax + 0.5) - math.floor(bx + 0.5)
        local checkDz = math.floor(az + 0.5) - math.floor(bz + 0.5)

        if checkDx ~= 0 or checkDz ~= 0 then
            moved = true
            break
        end
    end
end

if not ax then error("GPS calibration failed!") end
if not moved then error("Cannot determine direction! GPS did not detect movement.") end

if not turtle.back() then error("Cannot return after calibration!") end

x, y, z = math.floor(bx + 0.5),
          math.floor(by + 0.5),
          math.floor(bz + 0.5)

local dx = math.floor(ax + 0.5) - x
local dz = math.floor(az + 0.5) - z

local direction

if dx == 1 then direction = 0
elseif dz == 1 then direction = 1
elseif dx == -1 then direction = 2
elseif dz == -1 then direction = 3
else error("Cannot determine direction!") end

--------------------------------------------------
-- ROLE / TELEMETRY
--------------------------------------------------

local currentRole = "BUILD"
local movementCount = 0

local function sendTelemetry(action, detail)
    rednet.send(MASTER_ID, {
        type = "TELEMETRY",
        fuel = turtle.getFuelLevel(),
        x = x, y = y, z = z,
        action = action,
        detail = detail,
        role = currentRole
    }, PROTOCOL)
end

local function telemetryTick(action, detail)
    movementCount = movementCount + 1

    if movementCount >= TELEMETRY_INTERVAL then
        sendTelemetry(action, detail)
        movementCount = 0
    end
end

-- Non-blocking check for a ROLE change from the monitor. Call this
-- between steps of a long task so it can be abandoned early.
local function checkInterrupt()
    local sender, msg = rednet.receive(PROTOCOL, 0)

    if sender == MASTER_ID and type(msg) == "table" and msg.type == "ROLE" then
        if msg.role ~= currentRole then
            currentRole = msg.role
            return true
        end
    end

    return false
end

--------------------------------------------------
-- INVENTORY SLOTS
--------------------------------------------------
-- Slot 1: coal (fuel) only.
-- Slots 2-8: building blocks.
-- Slots 9-16: reserved for mined blocks.

local function selectMinedSlot()
    for slot = 9, 16 do
        if turtle.getItemCount(slot) == 0 then
            turtle.select(slot)
            return true
        end
    end

    return false
end

--------------------------------------------------
-- DIGGABLE BLOCK RULES
--------------------------------------------------
-- Movement (BUILD role) only digs through this conservative
-- whitelist, to avoid destroying turtles, chests, or player builds
-- while flying around the structure.

local MOVEMENT_MINEABLE_EXACT = {
    ["minecraft:stone"] = true,
    ["minecraft:cobblestone"] = true,
    ["minecraft:dirt"] = true,
    ["minecraft:grass_block"] = true,
    ["minecraft:deepslate"] = true,
    ["minecraft:ancient_debris"] = true
}

local function isMovementMineable(name)
    if not name then return false end
    if MOVEMENT_MINEABLE_EXACT[name] then return true end
    if name:find("_ore") then return true end
    return false
end

-- Mining (MINE role) digs almost everything, but still protects
-- turtles, computers, modems, monitors, and storage blocks.
local MINE_PROTECTED = {
    ["minecraft:bedrock"] = true,
    ["computercraft:turtle_normal"] = true,
    ["computercraft:turtle_advanced"] = true,
    ["computercraft:computer_normal"] = true,
    ["computercraft:computer_advanced"] = true,
    ["computercraft:computer_command"] = true,
    ["computercraft:wireless_modem_normal"] = true,
    ["computercraft:wireless_modem_advanced"] = true,
    ["computercraft:wired_modem_full"] = true,
    ["computercraft:monitor_normal"] = true,
    ["computercraft:monitor_advanced"] = true,
    ["minecraft:chest"] = true,
    ["minecraft:trapped_chest"] = true,
    ["minecraft:barrel"] = true
}

local function isMineProtected(name)
    if not name then return true end
    return MINE_PROTECTED[name] == true
end

--------------------------------------------------
-- NAVIGATION
--------------------------------------------------

local function turnTo(target)
    target = target % 4

    while direction ~= target do

        local diff = (target - direction) % 4

        if diff == 1 then
            turtle.turnRight()
            direction = (direction + 1) % 4

        elseif diff == 2 then
            turtle.turnRight()
            direction = (direction + 1) % 4
            turtle.turnRight()
            direction = (direction + 1) % 4

        elseif diff == 3 then
            turtle.turnLeft()
            direction = (direction + 3) % 4
        end
    end
end

local function forward()
    while turtle.detect() do
        local ok, data = turtle.inspect()

        if not (ok and isMovementMineable(data.name)) then
            break
        end

        selectMinedSlot()

        if not turtle.dig() then break end
    end

    if not turtle.forward() then
        error("Blocked moving forward!")
    end

    if direction == 0 then x = x + 1
    elseif direction == 1 then z = z + 1
    elseif direction == 2 then x = x - 1
    else z = z - 1 end

    telemetryTick("Building", "en route")
end

local function backward()
    if not turtle.back() then
        error("Blocked moving backward!")
    end

    if direction == 0 then x = x - 1
    elseif direction == 1 then z = z - 1
    elseif direction == 2 then x = x + 1
    else z = z + 1 end

    telemetryTick("Returning", "en route")
end

local function moveY(target)
    while y < target do
        while turtle.detectUp() do
            local ok, data = turtle.inspectUp()

            if not (ok and isMovementMineable(data.name)) then
                break
            end

            selectMinedSlot()

            if not turtle.digUp() then break end
        end

        if not turtle.up() then error("Blocked above!") end
        y = y + 1
        telemetryTick("Building", "en route")
    end

    while y > target do
        while turtle.detectDown() do
            local ok, data = turtle.inspectDown()

            if not (ok and isMovementMineable(data.name)) then
                break
            end

            selectMinedSlot()

            if not turtle.digDown() then break end
        end

        if not turtle.down() then error("Blocked below!") end
        y = y - 1
        telemetryTick("Building", "en route")
    end
end

local function goTo(tx, tz)
    if x < tx then
        turnTo(0)
        while x < tx do forward() end
    elseif x > tx then
        turnTo(2)
        while x > tx do forward() end
    end

    if z < tz then
        turnTo(1)
        while z < tz do forward() end
    elseif z > tz then
        turnTo(3)
        while z > tz do forward() end
    end
end

--------------------------------------------------
-- SAFE ALTITUDE
--------------------------------------------------
-- Clears the structure, dock, depo, repro station, and quarry top,
-- whichever is tallest, so transit never dips below any of them.

local function safeAltitude(task)
    local top = task.cy + (task.radiusY or task.radiusZ or 0)

    if task.dockY then top = math.max(top, task.dockY) end
    if task.depoY then top = math.max(top, task.depoY) end
    if task.reproY then top = math.max(top, task.reproY) end
    if task.topY then top = math.max(top, task.topY) end

    return top + 4
end

local function flyTo(task, tx, tz, ty)
    moveY(safeAltitude(task))
    goTo(tx, tz)
    moveY(ty)
end

--------------------------------------------------
-- INVENTORY HELPERS
--------------------------------------------------

local function findBlock()
    for slot = 2, 8 do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            return true
        end
    end

    return false
end

local function fuelOK()
    local fuel = turtle.getFuelLevel()

    return fuel == "unlimited" or fuel >= FUEL_RESERVE
end

local function hasMinedGoods()
    for slot = 9, 16 do
        if turtle.getItemCount(slot) > 0 then return true end
    end

    return false
end

local function mineInventoryFull()
    for slot = 9, 16 do
        if turtle.getItemCount(slot) == 0 then return false end
    end

    return true
end

--------------------------------------------------
-- DOCK / DEPO
--------------------------------------------------

local function visitDepo(task)
    if not hasMinedGoods() then return end

    sendTelemetry("Depositing", "heading to depo")

    local safeY = safeAltitude(task)

    flyTo(task, task.depoX, task.depoZ, task.depoY)
    turnTo(task.depoFacing)

    for slot = 9, 16 do
        turtle.select(slot)
        turtle.drop()
    end

    backward()
    moveY(safeY)
end

local function restockAtDock(task)
    sendTelemetry("Docking", "heading to dock")

    local safeY = safeAltitude(task)

    flyTo(task, task.dockX, task.dockZ, task.dockY)
    turnTo(task.dockFacing)

    -- Coal is in the chest above.
    turtle.select(1)
    turtle.suckUp(64)

    -- Blocks may be in a chest on any side; scan around for them.
    for i = 1, 4 do
        for slot = 2, 8 do
            turtle.select(slot)

            while turtle.getItemCount(slot) < 64 do
                if not turtle.suck() then break end
            end
        end

        turtle.turnRight()
        direction = (direction + 1) % 4
    end

    -- Return to the configured facing before leaving.
    turnTo(task.dockFacing)

    if turtle.getFuelLevel() ~= "unlimited" then
        turtle.select(1)

        while turtle.getFuelLevel() < 10000
            and turtle.getItemCount(1) > 0 do

            if not turtle.refuel(1) then break end
        end
    end

    -- Leave the docking position before ascending.
    backward()
    moveY(safeY)

    sendTelemetry("Docking", "supplies replenished")
end

local function dockAndRefill(task)
    visitDepo(task)
    restockAtDock(task)
end

--------------------------------------------------
-- BUILD: SHAPE GEOMETRY
--------------------------------------------------

local function insideShape(px, py, pz, task)
    local value

    if task.shapeType == "Circle" or task.shapeType == "Oval" then
        value = px * px / (task.radiusX * task.radiusX) +
                pz * pz / (task.radiusZ * task.radiusZ)
    else
        value = px * px / (task.radiusX * task.radiusX) +
                (py - task.cy) * (py - task.cy) / (task.radiusY * task.radiusY) +
                pz * pz / (task.radiusZ * task.radiusZ)
    end

    return value <= 1
end

local function isSurface(px, py, pz, task)
    if not insideShape(px, py, pz, task) then
        return false
    end

    local neighbors = {
        {px+1,py,pz}, {px-1,py,pz},
        {px,py+1,pz}, {px,py-1,pz},
        {px,py,pz+1}, {px,py,pz-1}
    }

    for _, n in ipairs(neighbors) do
        if not insideShape(n[1], n[2], n[3], task) then
            return true
        end
    end

    return false
end

--------------------------------------------------
-- BUILD: ONE ROW
--------------------------------------------------

local function buildRow(task)
    local cx = task.cx
    local cz = task.cz
    local rx = task.radiusX

    local startX = cx - rx - 1
    local rowZ = cz + task.row

    local targetY
    if task.shapeType == "Circle" or task.shapeType == "Oval" then
        targetY = task.cy
    else
        targetY = task.cy + task.layer - (task.radiusY or 0)
    end

    local safeY = safeAltitude(task)

    sendTelemetry("Building", "Layer " .. task.layer .. " Row " .. task.row)

    flyTo(task, startX, rowZ, targetY)

    turnTo(0)
    forward()

    for col = -rx, rx do
        if not fuelOK() then return false end

        if isSurface(col, task.layer, task.row, task) then
            if not findBlock() then return false end

            if not turtle.detectDown() then
                if not turtle.placeDown() then
                    error("Block placement failed!")
                end
            end
        end

        if col < rx then forward() end

        if checkInterrupt() then
            moveY(safeAltitude(task))
            return nil
        end
    end

    goTo(startX, rowZ)
    turnTo(0)
    moveY(safeY)

    return true
end

local function executeBuildTask(task)
    while true do
        if not findBlock() or not fuelOK() then
            dockAndRefill(task)
        end

        local result = buildRow(task)

        if result == true then
            rednet.send(MASTER_ID, {
                type = "DONE",
                taskType = "BUILD",
                layer = task.layer,
                row = task.row
            }, PROTOCOL)

            sendTelemetry("Idle", "row completed")
            return
        elseif result == nil then
            -- Interrupted by a role change; abandon this task.
            return
        end

        sendTelemetry("Docking", "low supplies")
        dockAndRefill(task)
    end
end

--------------------------------------------------
-- MINE: ONE COLUMN
--------------------------------------------------

local function executeMineTask(task)
    sendTelemetry("Mining", "heading to column " .. task.x .. "," .. task.z)

    flyTo(task, task.x, task.z, task.topY)

    while y > task.bottomY do
        if not fuelOK() or mineInventoryFull() then
            sendTelemetry("Docking", "low resources mid-mine")
            dockAndRefill(task)
            flyTo(task, task.x, task.z, y)
        end

        local ok, data = turtle.inspectDown()

        if not (ok and not isMineProtected(data.name)) then
            break
        end

        selectMinedSlot()
        turtle.digDown()

        if not turtle.down() then break end
        y = y - 1

        telemetryTick("Mining", "column " .. task.x .. "," .. task.z .. " y=" .. y)

        if checkInterrupt() then
            moveY(safeAltitude(task))
            return
        end
    end

    moveY(safeAltitude(task))

    rednet.send(MASTER_ID, {
        type = "DONE",
        taskType = "MINE",
        x = task.x,
        z = task.z
    }, PROTOCOL)

    sendTelemetry("Idle", "column completed")
end

--------------------------------------------------
-- REPRODUCE
--------------------------------------------------
-- Uses the 3x3 crafting grid at slots 2,3,4 / 6,7,8 / 10,11,12
-- (slot 1 is kept clear since it always holds fuel). Stock the
-- Repro Station chest's first 9 slots, in order, with one Turtle
-- (Normal) recipe's ingredients.

local REPRO_SLOTS = {2, 3, 4, 6, 7, 8, 10, 11, 12}

local function executeReproduceTask(task)
    sendTelemetry("Reproducing", "heading to repro station")

    flyTo(task, task.reproX, task.reproZ, task.reproY)
    turnTo(task.reproFacing)

    -- Clear the crafting slots of any leftover items first.
    for _, slot in ipairs(REPRO_SLOTS) do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            turtle.drop()
        end
    end

    for _, slot in ipairs(REPRO_SLOTS) do
        turtle.select(slot)
        turtle.suck(1)
    end

    local craftedOk, craftErr = turtle.craft()

    if not craftedOk then
        -- Return whatever was pulled back to the chest.
        for _, slot in ipairs(REPRO_SLOTS) do
            if turtle.getItemCount(slot) > 0 then
                turtle.select(slot)
                turtle.drop()
            end
        end

        rednet.send(MASTER_ID, {
            type = "REPRODUCE_RESULT",
            success = false,
            reason = craftErr or "Crafting grid did not match a turtle recipe."
        }, PROTOCOL)

        sendTelemetry("Idle", "reproduction failed")
        return
    end

    -- Find the newly crafted turtle item.
    local newTurtleSlot = nil

    for slot = 1, 16 do
        local info = turtle.getItemDetail(slot)

        if info and info.name:find("turtle") then
            newTurtleSlot = slot
            break
        end
    end

    if not newTurtleSlot then
        rednet.send(MASTER_ID, {
            type = "REPRODUCE_RESULT",
            success = false,
            reason = "Craft succeeded but no turtle item was found."
        }, PROTOCOL)

        sendTelemetry("Idle", "reproduction failed")
        return
    end

    turtle.select(newTurtleSlot)

    -- Find an open space to place the new turtle: forward, up, or down.
    local placedX, placedY, placedZ

    if not turtle.detect() and turtle.place() then
        if direction == 0 then placedX, placedY, placedZ = x + 1, y, z
        elseif direction == 1 then placedX, placedY, placedZ = x, y, z + 1
        elseif direction == 2 then placedX, placedY, placedZ = x - 1, y, z
        else placedX, placedY, placedZ = x, y, z - 1 end

    elseif not turtle.detectUp() and turtle.placeUp() then
        placedX, placedY, placedZ = x, y + 1, z

    elseif not turtle.detectDown() and turtle.placeDown() then
        placedX, placedY, placedZ = x, y - 1, z
    end

    if not placedX then
        rednet.send(MASTER_ID, {
            type = "REPRODUCE_RESULT",
            success = false,
            reason = "No open space to place the new turtle."
        }, PROTOCOL)

        sendTelemetry("Idle", "reproduction failed")
        return
    end

    rednet.send(MASTER_ID, {
        type = "REPRODUCE_RESULT",
        success = true,
        x = placedX,
        y = placedY,
        z = placedZ
    }, PROTOCOL)

    sendTelemetry("Idle", "reproduction succeeded")
end

--------------------------------------------------
-- MAIN LOOP
--------------------------------------------------

print("")
print("Drone ready.")
print("Master ID: " .. MASTER_ID)

while true do
    sendTelemetry(currentRole == "IDLE" and "Idle" or "Waiting", "")

    rednet.send(MASTER_ID, { type = "REQUEST" }, PROTOCOL)

    local sender, msg = rednet.receive(PROTOCOL, 5)

    if sender == MASTER_ID and type(msg) == "table" then

        if msg.type == "TASK" then
            local ok, err = pcall(function()
                if msg.taskType == "BUILD" then
                    executeBuildTask(msg)
                elseif msg.taskType == "MINE" then
                    executeMineTask(msg)
                elseif msg.taskType == "REPRODUCE" then
                    executeReproduceTask(msg)
                end
            end)

            if not ok then
                print("WORKER ERROR:")
                print(err)
                sendTelemetry("Error", tostring(err))
            end

        elseif msg.type == "ROLE" then
            currentRole = msg.role

        elseif msg.type == "WAIT" then
            sleep(2)
        end
    end
end
