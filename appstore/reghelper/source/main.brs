' Registry helper channel.
'
' Runs in the devlib slot, so it shares that plugin's registry namespace with
' whatever app was installed there.  It reads a job from the store daemon,
' then either dumps the registry (save) or writes a saved one back (restore)
' through the official roRegistry API - no filesystem surgery.

sub main()
    base = "http://127.0.0.1:18080/cgi-bin/api"
    mode = "save"
    app = "regdump"
    job = ParseJson(httpGet(base + "/helper_job"))
    if job <> invalid
        if job.DoesExist("mode") then mode = job.mode
        if job.DoesExist("app") then app = job.app
    end if
    if mode = "restore" then
        restore(base, app)
    else if mode = "clear" then
        clear(base, app)
    else
        save(base, app)
    end if
    wait(2000, CreateObject("roMessagePort"))
end sub

function httpGet(url as String) as String
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    return r.GetToString()
end function

function httpPost(url as String, body as String) as Dynamic
    r = CreateObject("roUrlTransfer")
    r.SetUrl(url)
    return r.PostFromString(body)
end function

sub save(base as String, app as String)
    reg = CreateObject("roRegistry")
    out = {}
    for each sec in reg.GetSectionList()
        rs = CreateObject("roRegistrySection", sec)
        vals = {}
        for each k in rs.GetKeyList()
            vals[k] = rs.Read(k)
        end for
        out[sec] = vals
    end for
    httpPost(base + "/helper_report?name=" + app, FormatJson({ sections: out }))
end sub

sub clear(base as String, app as String)
    snap = ParseJson(httpGet(base + "/helper_snapshot?app=" + app))
    if snap = invalid then return
    if not snap.DoesExist("sections") then return
    sections = snap.sections
    for each sec in sections.Keys()
        rs = CreateObject("roRegistrySection", sec)
        for each k in sections[sec].Keys()
            rs.Delete(k)
        end for
        rs.Flush()
    end for
    httpPost(base + "/helper_report?name=" + app + "_cleared", "{}")
end sub

sub restore(base as String, app as String)
    snap = ParseJson(httpGet(base + "/helper_snapshot?app=" + app))
    if snap = invalid then return
    if not snap.DoesExist("sections") then return
    sections = snap.sections
    for each sec in sections.Keys()
        rs = CreateObject("roRegistrySection", sec)
        wanted = sections[sec]
        ' drop keys this app added after the snapshot
        for each k in rs.GetKeyList()
            if not wanted.DoesExist(k) then rs.Delete(k)
        end for
        for each k in wanted.Keys()
            rs.Write(k, wanted[k])
        end for
        rs.Flush()
    end for
    httpPost(base + "/helper_report?name=" + app + "_restored", "{}")
end sub
