--[[ theaug_config.lua - Atlas (BSS) config loader
     _G.ConfigLink  : raw JSON config URL
     _G.WebhookLink : Discord webhook (or any endpoint) that receives the config every hour
     _G.ConfigName  : config file name, default "theaug" (no .json needed)

     All are optional: set them BEFORE loadstring to override the defaults,
     or leave them unset and the defaults below are used:
         _G.ConfigLink  = "https://raw.githubusercontent.com/.../atlas_redfarm.json"
         _G.WebhookLink = "https://discord.com/api/webhooks/.../..."
         _G.ConfigName  = "theaug"
         loadstring(game:HttpGet(".../atlasConfig.lua"))()

     Discord webhook -> the config is uploaded as a .json file attachment.
     Other endpoint  -> JSON body {event, configLink, hash, bytes, config, ...}
]]

local URL  = _G.ConfigLink  or "https://raw.githubusercontent.com/theaug1308/robloxscripts/refs/heads/main/atlas_redfarm.json"
local HOOK = _G.WebhookLink or "https://discord.com/api/webhooks/000000000000000000/PLACEHOLDER"

local HttpService = game:GetService("HttpService")

-- config file name: local atlas/<NAME>.json, atlas1/<NAME>.json and the attachment
local NAME = tostring(_G.ConfigName or "theaug")
NAME = NAME:gsub("%.json$", ""):gsub("[/\\]", "")
if NAME == "" then NAME = "theaug" end

-- for each entry: read the schema from `base`, write the merged config to `out`
local FILES = {
    { base = "atlas/default.json",  out = "atlas/"  .. NAME .. ".json" },
    { base = "atlas1/default.json", out = "atlas1/" .. NAME .. ".json" },
}

----------------------------------------------------------------- helpers

local function logf(s, ...) print("[theaug] " .. string.format(s, ...)) end
local function warnf(s, ...) warn("[theaug] " .. string.format(s, ...)) end

local function req(opts)
    local r = (syn and syn.request) or (http and http.request) or http_request or request
    if not r then return nil, "executor does not support request" end
    local ok, res = pcall(r, opts)
    if not ok then return nil, tostring(res) end
    return res, res and (res.StatusCode or res.Status)
end

local function httpGet(url)
    local bust = url .. (url:find("?", 1, true) and "&" or "?") .. "t=" .. os.time()
    local ok, body = pcall(function() return game:HttpGet(bust) end)
    if ok and type(body) == "string" and #body > 0 then return body end
    local res = req({ Url = bust, Method = "GET" })
    if res and type(res.Body) == "string" and #res.Body > 0 then return res.Body end
    return nil
end

-- POST a pre-built body (used for multipart file uploads)
local function httpPostRaw(body, headers)
    local res, code = req({ Url = HOOK, Method = "POST", Headers = headers, Body = body })
    if not res then return false end
    return not code or tonumber(code) < 400
end

-- POST JSON
local function httpPost(payload)
    return httpPostRaw(HttpService:JSONEncode(payload), {
        ["Content-Type"] = "application/json",
    })
end

local function read(p)
    local ok, d = pcall(readfile, p)
    if ok and type(d) == "string" then return d end
    ok, d = pcall(readfile, "workspace/" .. p)
    return ok and type(d) == "string" and d or nil
end

local function write(p, s)
    if pcall(writefile, p, s) then return true end
    return (pcall(writefile, "workspace/" .. p, s))
end

local function decode(s)
    local ok, v = pcall(function() return HttpService:JSONDecode(s) end)
    return ok and type(v) == "table" and v or nil
end

-- "empty" -> safe to seed
local function blank(s)
    if type(s) ~= "string" then return true end
    local t = s:gsub("%s+", "")
    if t == "" or t == "{}" or t == "[]" or t == "null" then return true end
    local v = decode(s)
    return v ~= nil and next(v) == nil
end

local function kind(v)
    if type(v) ~= "table" then return type(v) end
    return #v > 0 and "array" or "dict"
end

-- merge following the exact key tree of `base` (keeps schema, drops unknown keys)
local function merge(base, over)
    if type(base) ~= "table" then
        -- Atlas stores "off" as false even for table/string settings
        if type(base) == "boolean" or type(over) == type(base) then return over end
        return base
    end
    if type(over) ~= "table" then return type(over) == "boolean" and over or base end
    if kind(base) ~= kind(over) then return base end

    if kind(base) == "array" then
        for i = 1, #base do
            if over[i] ~= nil then base[i] = merge(base[i], over[i]) end
        end
        return base
    end
    for k, v in pairs(over) do
        if base[k] ~= nil then base[k] = merge(base[k], v) end
    end
    return base
end

local HEX = "0123456789abcdef"

local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    local out = {}
    for i = 1, 8 do
        local d = h % 16
        out[i] = HEX:sub(d + 1, d + 1)
        h = (h - d) / 16
    end
    return table.concat(out):reverse()
end

local function fileName()
    return NAME .. ".json"
end

----------------------------------------------------------------- seed

local function seed()
    if URL:find("USER/REPO", 1, true) then
        warnf("_G.ConfigLink is still a placeholder, nothing seeded.")
        return
    end

    local raw = httpGet(URL)
    if not raw then return warnf("Failed to download config: %s", URL) end

    local incoming = decode(raw)
    if not incoming then return warnf("Config at the URL is not valid JSON") end

    logf("Source config: %d bytes, hash %s", #raw, hash(raw))

    for _, f in ipairs(FILES) do
        local cur = read(f.out)
        if cur and not blank(cur) then
            logf("%s already exists (%d bytes) -> keeping it", f.out, #cur)
        else
            local out = raw
            local baseStr = read(f.base)
            local base = baseStr and decode(baseStr)
            if base then
                out = HttpService:JSONEncode(merge(base, incoming))
            end
            if write(f.out, out) then
                logf("Wrote %s (%d bytes)", f.out, #out)
            else
                warnf("Failed to write %s", f.out)
            end
        end
    end
end

----------------------------------------------------------------- webhook: upload the config file

-- executor user name (shown in the webhook message)
local function whoami()
    local ok, name = pcall(function()
        local lp = game:GetService("Players").LocalPlayer
        return lp and lp.Name or "?"
    end)
    return ok and tostring(name) or "?"
end

-- Discord multipart/form-data upload (payload_json + files[0])
local function uploadFile(body, tag)
    local name = fileName()
    local boundary = "----AtlasCfg" .. tostring(os.time()) .. tostring(math.random(100000, 999999))

    local payload = HttpService:JSONEncode({
        content = string.format("**Atlas config** - %s\nUser: %s\nHash: `%s` | %d bytes | %s",
            NAME, whoami(), tag, #body, os.date("!%Y-%m-%d %H:%M:%SZ")),
        attachments = { { id = 0, filename = name } },
    })

    local raw = table.concat({
        "--" .. boundary,
        'Content-Disposition: form-data; name="payload_json"',
        "Content-Type: application/json",
        "",
        payload,
        "--" .. boundary,
        'Content-Disposition: form-data; name="files[0]"; filename="' .. name .. '"',
        "Content-Type: application/json",
        "",
        body,
        "--" .. boundary .. "--",
        "",
    }, "\r\n")

    return httpPostRaw(raw, {
        ["Content-Type"] = "multipart/form-data; boundary=" .. boundary,
        ["Content-Length"] = tostring(#raw),
    }), name
end

local function postUpdate()
    local body = httpGet(URL)
    if not body then return end

    local h = hash(body)
    local ok

    if HOOK:find("discord", 1, true) then
        ok = uploadFile(body, h)
        if not ok then
            warnf("File upload failed, sending the link instead")
            ok = httpPost({
                content = string.format("**Atlas config** - %s\nUser: %s\n`%s` | %d bytes\n%s",
                    NAME, whoami(), h, #body, URL),
            })
        end
    else
        ok = httpPost({
            event = "config_update", configLink = URL, configName = NAME, user = whoami(),
            hash = h, bytes = #body, timestamp = os.time(),
            iso = os.date("!%Y-%m-%dT%H:%M:%SZ"), config = body,
        })
    end

    if not ok then warnf("Failed to send webhook") end
end

seed()

if URL:find("USER/REPO", 1, true) or HOOK:find("PLACEHOLDER", 1, true) then
    warnf("_G.ConfigLink / _G.WebhookLink not set -> skipping the hourly update.")
else
    task.spawn(function()
        while true do
            postUpdate()
            task.wait(3600)
        end
    end)
    logf("Webhook every 3600s -> %s", HOOK)
end
