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
    m.scene = scene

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
    m.ip = ip
    entries.ip = ip
    j = FormatJson(entries)

    screen.show()
    ' Fields set before show() are reset to their XML defaults during init,
    ' so observe/assign only after the scene is shown.
    scene.ObserveField("req", m.port)
    scene.pin = pstr
    scene.entriesJson = j

    ' Pick up apps uploaded/removed from the web UI without a relaunch.
    ts = CreateObject("roTimespan")
    while true
        msg = wait(300, m.port)
        if msg <> invalid then
            t = type(msg)
            if t = "roSGNodeEvent" then
                if msg.GetField() = "req" then
                    r = msg.GetData()
                    if r <> invalid and r.DoesExist("op") then
                        dlog("op_" + r.op)
                        if r.op = "exit" then
                            screen.Close()
                            return
                        else if r.op = "launch_channel" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/launch_channel?id=" + r.id)
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Launch failed"
                        else if r.op = "switch_app" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/switch_app?name=" + r.name)
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Switch failed"
                        else if r.op = "delete_data" then
                            dlog("dd_start_" + r.name)
                            resp = httpGet(baseUrl() + "/cgi-bin/api/delete_data?name=" + r.name)
                            if resp = invalid then resp = ""
                            dlog("dd_resp_" + stri(Len(resp)))
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then
                                scene.result = "Delete data failed"
                            else
                                ' switchapp.sh runs detached: poll switch_status.
                                okdata = false
                                for i = 0 to 40
                                    sleep(500)
                                    st = httpGet(baseUrl() + "/cgi-bin/api/switch_status")
                                    if st <> invalid and st.InStr("deleted") > 0 then
                                        okdata = true
                                        exit for
                                    end if
                                end for
                                if okdata then
                                    scene.result = "Deleted saved data for " + r.title
                                else
                                    scene.result = "Delete data timed out"
                                end if
                                if okdata then dlog("dd_done_1") else dlog("dd_done_0")
                                entries = loadEntries()
                                entries.ip = ip
                                scene.entriesJson = FormatJson(entries)
                            end if
                        else if r.op = "delete_app" then
                            dlog("del_start_" + r.name)
                            resp = httpGet(baseUrl() + "/cgi-bin/api/delete?name=" + r.name)
                            if resp = invalid then resp = ""
                            dlog("del_resp_" + stri(Len(resp)))
                            j = ParseJson(resp)
                            if j <> invalid and j.ok = true then
                                scene.result = "Deleted " + r.title
                            else if j <> invalid and j.DoesExist("error") then
                                scene.result = "Delete failed: " + j.error
                            else
                                scene.result = "Delete failed"
                            end if
                            dlog("del_result_set")
                            entries = loadEntries()
                            dlog("del_entries_" + stri(entries.entries.count()))
                            entries.ip = ip
                            scene.entriesJson = FormatJson(entries)
                            dlog("del_done")
                        else if r.op = "install_lib" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/install_lib?name=" + r.name)
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Install failed"
                        else if r.op = "launch_lib" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/launch_lib")
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Launch failed"
                        else if r.op = "install" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/install?name=" + r.name)
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Install failed"
                        else if r.op = "install_slot" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/slot_install?name=" + r.name + "&slot=" + r.slot + "&launch=1")
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Slot install failed"
                        else if r.op = "launch_slot" then
                            resp = httpGet(baseUrl() + "/cgi-bin/api/slot_launch?slot=" + r.slot)
                            j = ParseJson(resp)
                            if j = invalid or j.ok <> true then scene.result = "Launch failed"
                        end if
                    end if
                end if
            else if t = "roSGScreenEvent" then
                if msg.isScreenClosed() then return
            end if
        end if
        if ts.TotalMilliseconds() > 3000 then
            ts.Mark()
            pollApps()
        end if
    end while
end sub

' Check the library for changes made elsewhere (web UI upload/delete/install).
' Only a changed listing triggers a full reload (icons included), so polling
' does not rebuild the list or move focus while the user is browsing.
sub pollApps()
    data = ParseJson(httpGet(baseUrl() + "/cgi-bin/api/apps"))
    if data = invalid or not data.DoesExist("apps") then return
    if appsSig(data) = m.appsSig then return
    entries = loadEntries()
    entries.ip = m.ip
    dlog("list_refresh_" + stri(entries.entries.count()))
    m.scene.entriesJson = FormatJson(entries)
end sub

' Stable signature of the app listing (ignores free space and other fields
' that change without the list changing).
function appsSig(data as Object) as String
    s = ""
    for each a in data.apps
        s = s + a.name + ":" + stri(a.size) + ":" + bstr(a.icon) + ":" + bstr(a.active) + ":" + a.slot + ":" + a.title + "|"
    end for
    return s
end function

function bstr(b as Dynamic) as String
    if b = true then return "1"
    return "0"
end function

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
    m.appsSig = appsSig(data)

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

' TV channel debug log (store /cgi-bin/api/log, loopback only -> ui.log).
sub dlog(s as String)
    httpGet(baseUrl() + "/cgi-bin/api/log?msg=" + s)
end sub

function download(url as String, path as String) as Boolean
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    r.GetToFile(path)
    fs = CreateObject("roFileSystem")
    st = fs.Stat(path)
    if st <> invalid and st.size > 100 then return true
    return false
end function
