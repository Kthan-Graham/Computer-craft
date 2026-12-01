-- config.lua
-- Interactive shape configuration wizard

local STATE_FILE = "sphere_fleet_state"

local function ask(prompt, default)
    while true do
        write(prompt .. " [" .. default .. "]: ")
        local s = read()
        local n = s == "" and default or tonumber(s)

        if n and n == math.floor(n) then
            return n
        end

        print("Enter a whole number.")
    end
end

local function askChoice(prompt, options)
    print("")
    print(prompt)
    for i, opt in ipairs(options) do
        print("  " .. i .. ". " .. opt)
    end

    while true do
        write("Choice [1]: ")
        local s = read()
        local n = s == "" and 1 or tonumber(s)

        if n and n >= 1 and n <= #options then
            return options[n]
        end

        print("Enter a number between 1 and " .. #options .. ".")
    end
end

term.clear()
term.setCursorPos(1, 1)

print("SPHERE FLEET SETUP")
print("")

local shapeType = askChoice("What shape?", {"Circle", "Sphere", "Oval", "Oval Sphere"})

local state = {
    shapeType = shapeType,
    cx = ask("Center X", 0),
    cy = ask("Center Y", 64),
    cz = ask("Center Z", 0),
    completed = {}
}

if shapeType == "Circle" then
    local radius = ask("Radius", 10)
    state.radiusX = radius
    state.radiusZ = radius

elseif shapeType == "Sphere" then
    local radius = ask("Radius", 10)
    state.radiusX = radius
    state.radiusY = radius
    state.radiusZ = radius

elseif shapeType == "Oval" then
    state.radiusX = ask("Width Radius X", 15)
    state.radiusZ = ask("Depth Radius Z", 10)

elseif shapeType == "Oval Sphere" then
    state.radiusX = ask("Width Radius X", 15)
    state.radiusZ = ask("Depth Radius Z", 10)
    local bottomY = ask("Bottom Y", 50)
    local topY = ask("Top Y", 78)
    state.cy = (bottomY + topY) / 2
    state.radiusY = (topY - bottomY) / 2
end

print("")
print("SUPPLY STATION")

state.dockX = ask("Dock X", 0)
state.dockY = ask("Dock Y", 64)
state.dockZ = ask("Dock Z", 0)
state.dockFacing = ask("Facing (0=E 1=S 2=W 3=N)", 0)

print("")
print("DEPOSIT STATION (for mined blocks)")

state.depoX = ask("Depo X", 0)
state.depoY = ask("Depo Y", 64)
state.depoZ = ask("Depo Z", 0)
state.depoFacing = ask("Facing (0=E 1=S 2=W 3=N)", 0)

print("")
print("REPRODUCTION STATION")
print("(stock its chest's first 9 slots, in order,")
print(" with one Turtle (Normal) recipe's ingredients)")

state.reproX = ask("Repro X", 0)
state.reproY = ask("Repro Y", 64)
state.reproZ = ask("Repro Z", 0)
state.reproFacing = ask("Facing (0=E 1=S 2=W 3=N)", 0)

print("")
print("MINING QUARRY (two opposite corners)")

state.quarryX1 = ask("Corner 1 X", 0)
state.quarryY1 = ask("Corner 1 Y", 60)
state.quarryZ1 = ask("Corner 1 Z", 0)
state.quarryX2 = ask("Corner 2 X", 20)
state.quarryY2 = ask("Corner 2 Y", 10)
state.quarryZ2 = ask("Corner 2 Z", 20)

local function save()
    local f = fs.open(STATE_FILE, "w")
    f.write(textutils.serialize(state))
    f.close()
end

save()

print("")
print("Configuration saved.")
print("")

shell.run("master.lua")
