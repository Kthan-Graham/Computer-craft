-- worker.lua
-- SPHERE FLEET WORKER (Generalized for shapes)

local PROTOCOL = "sphere_fleet_v1"
local MASTER_ID
local FUEL_RESERVE = 1500
local HEARTBEAT_INTERVAL = 8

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

print("SPHERE FLEET WORKER")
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
-- COMMUNICATION
--------------------------------------------------

local currentLayer = nil
local currentRow = nil
local movementCount = 0

local function heartbeat()
    if currentLayer ~= nil then
        rednet.send(MASTER_ID, {
            type = "HEARTBEAT",
            layer = currentLayer,
            row = currentRow
        }, PROTOCOL)
    end
end

local function movementHeartbeat()
    movementCount = movementCount + 1

    if movementCount >= HEARTBEAT_INTERVAL then
        heartbeat()
        movementCount = 0
    end
end

--------------------------------------------------
-- INVENTORY SLOTS
--------------------------------------------------
-- Slot 1: coal (fuel) only.
-- Slots 2-8: building blocks.
-- Slots 9-16: reserved empty for mined blocks.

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
-- DIGGABLE BLOCK WHITELIST
--------------------------------------------------
-- Only these blocks may be dug through. Anything else (including
-- other turtles, chests, and player builds) safely blocks movement
-- instead of being destroyed.

local MINEABLE_EXACT = {
    ["minecraft:stone"] = true,
    ["minecraft:cobblestone"] = true,
    ["minecraft:dirt"] = true,
    ["minecraft:grass_block"] = true,
    ["minecraft:deepslate"] = true,
    ["minecraft:ancient_debris"] = true
}

local function isMineable(name)
    if not name then return false end
    if MINEABLE_EXACT[name] then return true end
    if name:find("_ore") then return true end
    return false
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

        if not (ok and isMineable(data.name)) then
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

    movementHeartbeat()
end

local function backward()
    if not turtle.back() then
        error("Blocked moving backward!")
    end

    if direction == 0 then x = x - 1
    elseif direction == 1 then z = z - 1
    elseif direction == 2 then x = x + 1
    else z = z + 1 end

    movementHeartbeat()
end

local function moveY(target)
    while y < target do
        while turtle.detectUp() do
            local ok, data = turtle.inspectUp()

            if not (ok and isMineable(data.name)) then
                break
            end

            selectMinedSlot()

            if not turtle.digUp() then break end
        end

        if not turtle.up() then error("Blocked above!") end
        y = y + 1
        movementHeartbeat()
    end

    while y > target do
        while turtle.detectDown() do
            local ok, data = turtle.inspectDown()

            if not (ok and isMineable(data.name)) then
                break
            end

            selectMinedSlot()

            if not turtle.digDown() then break end
        end

        if not turtle.down() then error("Blocked below!") end
        y = y - 1
        movementHeartbeat()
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
-- INVENTORY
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

--------------------------------------------------
-- CENTRAL SUPPLY STATION
--------------------------------------------------

-- The safe transit altitude must clear the structure, the dock,
-- and the depo, whichever is tallest, so travel never dips below
-- any of them.
local function safeAltitude(task)
    local structureTop = task.cy + (task.radiusY or task.radiusZ)
    local dockTop = task.dockY or structureTop
    local depoTop = task.depoY or structureTop

    return math.max(structureTop, dockTop, depoTop) + 4
end

local function visitDepo(task)

    local hasMined = false

    for slot = 9, 16 do
        if turtle.getItemCount(slot) > 0 then
            hasMined = true
            break
        end
    end

    if not hasMined then return end

    local safeY = safeAltitude(task)

    print("Depositing mined blocks...")

    moveY(safeY)
    goTo(task.depoX, task.depoZ)
    moveY(task.depoY)
    turnTo(task.depoFacing)

    for slot = 9, 16 do
        turtle.select(slot)
        turtle.drop()
    end

    backward()
    moveY(safeY)
end

local function restockAtDock(task)

    local safeY = safeAltitude(task)

    print("Returning for supplies...")

    moveY(safeY)
    goTo(task.dockX, task.dockZ)
    moveY(task.dockY)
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

    if not findBlock() then
        error("No building blocks in supply chest!")
    end

    if not fuelOK() then
        error("Not enough fuel in supply chest!")
    end

    -- Leave the docking position before ascending.
    backward()
    moveY(safeY)

    print("Supplies replenished.")
end

local function dockAndRefill(task)
    visitDepo(task)
    restockAtDock(task)
end

--------------------------------------------------
-- SHAPE GEOMETRY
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
        {px+1,py,pz},
        {px-1,py,pz},
        {px,py+1,pz},
        {px,py-1,pz},
        {px,py,pz+1},
        {px,py,pz-1}
    }

    for _, n in ipairs(neighbors) do
        if not insideShape(n[1], n[2], n[3], task) then
            return true
        end
    end

    return false
end

--------------------------------------------------
-- BUILD ONE ROW
--------------------------------------------------

local function buildRow(task)

    currentLayer = task.layer
    currentRow = task.row

    local cx = task.cx
    local cz = task.cz
    local rx = task.radiusX

    local startX = cx - rx - 1
    local rowZ = cz + task.row

    local targetY = task.cy
    if task.shapeType == "Circle" or task.shapeType == "Oval" then
        targetY = task.cy
    else
        targetY = task.cy + task.layer - (task.radiusY or 0)
    end

    local safeY = safeAltitude(task)

    print("")
    print("Layer: " .. task.layer)
    print("Row: " .. task.row)

    moveY(safeY)
    goTo(startX, rowZ)
    moveY(targetY)

    turnTo(0)
    forward()

    for col = -rx, rx do

        if not fuelOK() then
            return false
        end

        if isSurface(col, task.layer, task.row, task) then

            if not findBlock() then
                return false
            end

            if not turtle.detectDown() then

                if not turtle.placeDown() then
                    error("Block placement failed!")
                end
            end
        end

        if col < rx then
            forward()
        end
    end

    goTo(startX, rowZ)
    turnTo(0)

    moveY(safeY)

    currentLayer = nil
    currentRow = nil

    return true
end

--------------------------------------------------
-- EXECUTE TASK
--------------------------------------------------

local function executeTask(task)

    currentLayer = task.layer
    currentRow = task.row

    while true do

        if not findBlock() or not fuelOK() then
            dockAndRefill(task)
        end

        local success = buildRow(task)

        if success then

            rednet.send(MASTER_ID, {
                type = "DONE",
                layer = task.layer,
                row = task.row
            }, PROTOCOL)

            currentLayer = nil
            currentRow = nil

            print("Row completed!")
            return
        end

        print("Low supplies.")
        print("Returning to station and retrying row.")

        dockAndRefill(task)
    end
end

--------------------------------------------------
-- REQUEST TASKS
--------------------------------------------------

print("")
print("Worker ready.")
print("Master ID: " .. MASTER_ID)

while true do

    rednet.send(MASTER_ID, {
        type = "REQUEST"
    }, PROTOCOL)

    local sender, msg = rednet.receive(PROTOCOL, 10)

    if sender == MASTER_ID and type(msg) == "table" then

        if msg.type == "TASK" then

            local ok, err = pcall(executeTask, msg)

            if not ok then
                print("WORKER ERROR:")
                print(err)
                error(err)
            end

        elseif msg.type == "WAIT" then

            sleep(3)

        elseif msg.type == "FINISHED" then

            print("")
            print("================================")
            print("       FLEET COMPLETE!")
            print("================================")

            break
        end
    end
end
