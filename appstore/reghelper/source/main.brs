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
    wait(300, CreateObject("roMessagePort"))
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
    ' Wipe the whole devlib registry.  The store manages devlib as a
    ' single-app slot, so the live registry holds the data of the app that
    ' was installed there; a per-app snapshot may not exist (first run,
    ' deleted data, reghelper missing earlier).
    reg = CreateObject("roRegistry")
    for each sec in reg.GetSectionList()
        reg.Delete(sec)
    end for
    reg.Flush()
    httpGet(base + "/helper_report?name=" + app + "_cleared")
end sub

sub restore(base as String, app as String)
    ' Always start from an empty registry: the target app must never see the
    ' previous app's data, even when it has no snapshot yet.
    reg = CreateObject("roRegistry")
    for each sec in reg.GetSectionList()
        reg.Delete(sec)
    end for
    reg.Flush()
    snap = ParseJson(httpGet(base + "/helper_snapshot?app=" + app))
    if snap <> invalid and snap.DoesExist("sections")
        sections = snap.sections
        for each sec in sections.Keys()
            rs = CreateObject("roRegistrySection", sec)
            wanted = sections[sec]
            for each k in wanted.Keys()
                rs.Write(k, wanted[k])
            end for
            rs.Flush()
        end for
    end if
    httpGet(base + "/helper_report?name=" + app + "_restored")
end sub
