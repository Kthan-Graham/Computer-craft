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

print("")
print("SUPPLY STATION")

local depotX = ask("Dock X", 0)
local depotZ = ask("Dock Z", 0)
local dockY = ask("Dock Y", 64)
local depotFacing = ask("Facing (0=E 1=S 2=W 3=N)", 0)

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

local ax, ay, az = gps.locate(5, false)

if not ax then error("GPS calibration failed!") end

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
        if not turtle.up() then error("Blocked above!") end
        y = y + 1
        movementHeartbeat()
    end

    while y > target do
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
    for slot = 1, 15 do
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

local function dockAndRefill(task)

    local safeY = task.cy + (task.radiusY or task.radiusZ) + 4

    print("Returning for supplies...")

    moveY(safeY)
    goTo(depotX, depotZ)
    moveY(dockY)
    turnTo(depotFacing)

    -- Blocks are in the chest in front.
    for slot = 1, 15 do
        turtle.select(slot)

        while turtle.getItemCount(slot) < 64 do
            if not turtle.suck() then break end
        end
    end

    -- Fuel is in the chest above.
    turtle.select(16)
    turtle.suckUp(64)

    if turtle.getFuelLevel() ~= "unlimited" then

        while turtle.getFuelLevel() < 10000
            and turtle.getItemCount(16) > 0 do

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

    local safeY = task.cy + (task.radiusY or task.radiusZ) + 4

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
