' Gizzy Store on-TV UI.
'
' Networking happens here on the channel's main thread, never inside the
' SceneGraph component (a synchronous roUrlTransfer call from the render
' thread kills the channel).  The scene gets data through fields set after
' show() and asks for work by setting its "req" field; this loop performs it.

sub Main()
    m.port = CreateObject("roMessagePort")
    screen = CreateObject("roSGScreen")
    screen.setMessagePort(m.port)
    scene = screen.CreateScene("MainScene")

    ' Fresh PIN every launch; the web UI accepts it (or the store token).
    dt = CreateObject("roDateTime")
    pin = 100000 + (dt.AsSeconds() mod 900000)
    pstr = pinStr(pin)
    httpGet(baseUrl() + "/cgi-bin/api/pin?pin=" + pstr)

    entries = loadEntries()
    di = CreateObject("roDeviceInfo")
    addrs = di.GetIPAddrs()
    ip = ""
    if addrs <> invalid
        for each k in addrs.Keys()
            v = addrs[k]
            if v <> "127.0.0.1" and v.Left(4) <> "127." then
                ip = v
                exit for
            end if
        end for
    end if
    entries.ip = ip
    j = FormatJson(entries)

    screen.show()
    ' Fields set before show() are reset to their XML defaults during init,
    ' so observe/assign only after the scene is shown.
    scene.ObserveField("req", m.port)
    scene.pin = pstr
    scene.entriesJson = j

    while true
        msg = wait(300, m.port)
        if msg <> invalid then
            t = type(msg)
            if t = "roSGNodeEvent" then
                if msg.GetField() = "req" then
                    r = msg.GetData()
                    if r <> invalid and r.DoesExist("op") then
                        if r.op = "exit" then
                            screen.Close()
                            return
                        else if r.op = "launch_channel" then
                            httpPost("http://127.0.0.1:8060/launch/" + r.id)
                        else if r.op = "switch_app" then
                            httpPost(baseUrl() + "/cgi-bin/api/switch_app?name=" + r.name)
                            scene.result = "Switch failed"
                        else if r.op = "delete_data" then
                            httpPost(baseUrl() + "/cgi-bin/api/delete_data?name=" + r.name)
                            scene.result = "Delete failed"
                        else if r.op = "install_lib" then
                            httpPost(baseUrl() + "/cgi-bin/api/install_lib?name=" + r.name)
                            scene.result = "Install failed"
                        else if r.op = "launch_lib" then
                            httpPost(baseUrl() + "/cgi-bin/api/launch_lib")
                            scene.result = "Launch failed"
                        else if r.op = "install" then
                            httpPost(baseUrl() + "/cgi-bin/api/install?name=" + r.name)
                            scene.result = "Install failed"
                        else if r.op = "install_slot" then
                            httpPost(baseUrl() + "/cgi-bin/api/slot_install?name=" + r.name + "&slot=" + r.slot + "&launch=1")
                            scene.result = "Slot install failed"
                        else if r.op = "launch_slot" then
                            httpPost(baseUrl() + "/cgi-bin/api/slot_launch?slot=" + r.slot)
                            scene.result = "Launch failed"
                        end if
                    end if
                end if
            else if t = "roSGScreenEvent" then
                if msg.isScreenClosed() then return
            end if
        end if
    end while
end sub

' Custom library only (posters warmed into tmp:).  Installed channels are
' intentionally not listed; ECP is only used to launch/override by id.
function loadEntries() as Object
    entries = []
    slots = []
    data = loadApps()
    if data <> invalid and data.DoesExist("slots") then slots = data.slots
    if data <> invalid and data.DoesExist("apps")
        for each a in data.apps
            ' The store channel itself is the active package while it runs.
            if a.active <> true then
                entries.Push({
                    kind: "app"
                    title: a.title
                    name: a.name
                    size: a.size
                    slot: a.slot
                    iconPath: a.iconPath
                })
            end if
        end for
    end if
    free = 0
    minfree = 0
    if data <> invalid and data.DoesExist("free") then free = data.free
    if data <> invalid and data.DoesExist("min_free") then minfree = data.min_free
    return { entries: entries, slots: slots, free: free, min_free: minfree }
end function

' Fetch the library, warm every channel poster into the store's icon cache,
' then download the ones that exist into this channel's tmp: (the Poster node
' loads local files reliably).  Returns the parsed apps AA with iconPath set.
function loadApps() as Object
    body = httpGet(baseUrl() + "/cgi-bin/api/apps")
    data = ParseJson(body)
    if data = invalid then return { apps: [] }
    if not data.DoesExist("apps") then return { apps: [] }

    for each a in data.apps
        httpGet(baseUrl() + "/cgi-bin/api/icon?name=" + a.name)
    end for
    data = ParseJson(httpGet(baseUrl() + "/cgi-bin/api/apps"))
    if data = invalid then return { apps: [] }

    i = 0
    for each a in data.apps
        a.iconPath = ""
        if a.icon = true then
            p = "tmp:/icon_" + pinStr(i) + ".png"
            if download(baseUrl() + "/cgi-bin/api/icon?name=" + a.name, p) then
                a.iconPath = p
            end if
        end if
        i = i + 1
    end for
    return data
end function

' StrI() keeps the leading space of Str(); the PIN/indices must not have it.
function pinStr(n as Integer) as String
    return stri(n).Trim()
end function

function baseUrl() as String
    return "http://127.0.0.1:18080"
end function

function httpGet(url as String) as String
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    return r.GetToString()
end function

function httpPost(url as String) as String
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    return r.PostFromString("")
end function

function download(url as String, path as String) as Boolean
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    r.GetToFile(path)
    fs = CreateObject("roFileSystem")
    st = fs.Stat(path)
    if st <> invalid and st.size > 100 then return true
    return false
end function
