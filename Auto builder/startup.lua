-- startup.lua
-- Universal fleet bootstrapper. Redownloads the latest scripts from
-- GitHub on every boot, then runs the correct program depending on
-- whether this computer is a turtle (drone) or a plain computer
-- (master). Save this file as "startup.lua" on every fleet computer.

local BASE_URL = "https://raw.githubusercontent.com/Kthan-Graham/Computer-craft/main/Auto%20builder/"

local function download(filename)
    write("Downloading " .. filename .. "... ")

    local response = http.get(BASE_URL .. filename)

    if response then
        local contents = response.readAll()
        response.close()

        local f = fs.open(filename, "w")
        f.write(contents)
        f.close()

        print("OK")
        return true
    end

    print("FAILED")
    return false
end

term.clear()
term.setCursorPos(1, 1)

print("FLEET BOOTSTRAP")
print("")

if turtle then
    print("Detected: Drone (turtle)")
    download("worker.lua")

    print("")
    sleep(1)

    shell.run("worker.lua")
else
    print("Detected: Master (computer)")
    download("master.lua")

    print("")
    print("Launching master.lua...")
    sleep(1)

    shell.run("master.lua")
end
