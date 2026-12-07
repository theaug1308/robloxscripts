local URL       = _G.ConfigLink
local HOOK      = _G.WebhookLink
local HttpService = game:GetService("HttpService")
-- for each entry: read the schema from `base`, write the merged config to `out`
local FILES = {
    { base = "atlas/default.json",  out = "atlas/theaug.json"  },
    { base = "atlas1/default.json", out = "atlas1/theaug.json" },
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
local function httpPost(payload)
    local res, code = req({
        Url = HOOK,
        Method = "POST",
        Headers = { ["Content-Type"] = "application/json" },
        Body = HttpService:JSONEncode(payload),
    })
    return res ~= nil and (not code or tonumber(code) < 400)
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
local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return string.format("%08x", h)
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
----------------------------------------------------------------- hourly webhook
local function postUpdate()
    local body = httpGet(URL)
    if not body then return end
    local h, stamp = hash(body), os.date("!%Y-%m-%d %H:%M:%SZ")
    local ok
    if HOOK:find("discord", 1, true) then
        ok = httpPost({
            content = string.format("**Atlas config** - `%s`\n%s\n%d bytes | %s", h, URL, #body, stamp),
        })
    else
        ok = httpPost({
            event = "config_update", configLink = URL, hash = h,
            bytes = #body, timestamp = os.time(), iso = stamp, config = body,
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
