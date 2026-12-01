-- master_startup.lua
-- Save this as "startup.lua" on the MASTER computer.
-- Downloads the latest scripts from GitHub on every boot,
-- then resumes an in-progress build or launches setup.

local BASE_URL = "https://raw.githubusercontent.com/Kthan-Graham/Computer-craft/main/Auto%20builder/"
local STATE_FILE = "sphere_fleet_state"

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

print("MASTER STARTUP")
print("")

download("config.lua")
download("master.lua")

print("")

if fs.exists(STATE_FILE) then
    print("Existing build found. Resuming...")
    sleep(1)
    shell.run("master.lua")
else
    print("No existing build found. Launching setup...")
    sleep(1)
    shell.run("config.lua")
end
