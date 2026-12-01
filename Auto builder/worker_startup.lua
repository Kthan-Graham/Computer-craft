-- worker_startup.lua
-- Save this as "startup.lua" on each WORKER turtle.
-- Downloads the latest worker.lua from GitHub on every boot,
-- then runs it.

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

print("WORKER STARTUP")
print("")

download("worker.lua")

print("")
sleep(1)

shell.run("worker.lua")
