' On-TV store UI.  Fields arrive from Main after the scene is shown (values
' set before show are reset to the XML defaults when the scene initializes),
' so everything is observed here.  No networking runs on this thread.

sub init()
    m.list = m.top.findNode("list")
    m.title = m.top.findNode("title")
    m.hint = m.top.findNode("hint")
    m.icon = m.top.findNode("icon")
    m.pin = m.top.findNode("pin")
    m.msg = m.top.findNode("msg")
    m.empty = m.top.findNode("empty")
    m.entries = []
    m.index = 0
    m.confirm = ""
    m.confirmTitle = ""
    m.confirmMode = ""

    m.top.observeField("pin", "onPin")
    m.top.observeField("entriesJson", "onEntries")
    m.top.observeField("result", "onResult")
    m.list.observeField("itemFocused", "onFocused")
    m.list.observeField("itemSelected", "onSelected")

    m.top.setFocus(true)
    m.list.setFocus(true)
end sub

sub onPin()
    m.pin.text = "PIN " + m.top.pin
end sub

function kb(n as Dynamic) as String
    if n = invalid then n = 0
    return stri(int(n / 1024)).Trim() + " KB"
end function

function mb(n as Dynamic) as String
    if n = invalid then n = 0
    return stri(int(n / 1048576)).Trim() + " MB"
end function

sub onEntries()
    d = ParseJson(m.top.entriesJson)
    m.entries = []
    m.slots = []
    m.free = 0
    m.minFree = 0
    m.ip = ""
    if d <> invalid and d.DoesExist("entries") then m.entries = d.entries
    if d <> invalid and d.DoesExist("slots") then m.slots = d.slots
    if d <> invalid and d.DoesExist("free") then m.free = d.free
    if d <> invalid and d.DoesExist("min_free") then m.minFree = d.min_free
    if d <> invalid and d.DoesExist("ip") then m.ip = d.ip
    m.title.text = "Gizzy Store    " + mb(m.free) + " free"
    if m.ip <> "" then
        m.hint.text = "Up/Down select   OK open   Info delete/data      Add apps: http://" + m.ip + ":18080"
    end if

    content = CreateObject("roSGNode", "ContentNode")
    for each e in m.entries
        item = content.CreateChild("ContentNode")
        item.title = e.title
        if e.kind = "channel" then
            item.description = "Installed Roku channel"
        else
            if e.slot <> "" then
                item.description = kb(e.size) + "  -  " + e.name + "  -  slot " + e.slot
            else
                item.description = kb(e.size) + "  -  " + e.name
            end if
        end if
    end for
    m.list.content = content

    if m.entries.count() = 0
        m.list.visible = false
        m.icon.visible = false
        m.empty.visible = true
        m.empty.text = "No apps yet." + chr(10) + "Add one at http://" + m.ip + ":18080/ then reopen this channel."
    else
        m.list.visible = true
        m.icon.visible = true
        m.empty.visible = false
        showIcon(0)
    end if
end sub

sub showIcon(i as Integer)
    if i < 0 or i >= m.entries.count() then return
    e = m.entries[i]
    if e.kind = "app" and e.iconPath <> invalid and e.iconPath <> "" then
        m.icon.uri = e.iconPath
    else
        m.icon.uri = "pkg:/images/channel-poster_hd.png"
    end if
end sub

sub onFocused()
    m.index = m.list.itemFocused
    if m.confirm <> "" then
        m.confirm = ""
        m.confirmTitle = ""
        m.confirmMode = ""
        m.msg.text = ""
    end if
    showIcon(m.index)
end sub

sub onSelected()
    i = m.list.itemSelected
    if i < 0 or i >= m.entries.count() then return
    e = m.entries[i]

    ' Select/OK on the focused LabelList arrives here (itemSelected), not in
    ' onKeyEvent: while a delete is pending, OK confirms it.
    if m.confirm <> "" then
        if m.confirmMode = "data" then
            m.top.req = { op: "delete_data", name: m.confirm, title: m.confirmTitle }
            m.msg.text = "Deleting saved data for " + m.confirmTitle + "..."
        else
            m.top.req = { op: "delete_app", name: m.confirm, title: m.confirmTitle }
            m.msg.text = "Deleting " + m.confirmTitle + " from the store..."
        end if
        m.confirm = ""
        return
    end if

    if e.kind = "channel" then
        m.msg.text = "Opening " + e.title + "..."
        m.top.req = { op: "launch_channel", id: e.id }
        return
    end if

    if m.free < m.minFree then
        m.msg.text = "Only " + mb(m.free) + " free. Delete an app before opening another (need " + mb(m.minFree) + ")."
        return
    end if

    ' The separate devlib slot: the store stays installed in the dev slot
    ' while the selected app runs there.
    if e.lib = true then
        m.msg.text = "Opening " + e.title + "..."
        m.top.req = { op: "launch_lib" }
        return
    end if
    m.msg.text = "Opening " + e.title + " on the TV..."
    m.top.req = { op: "switch_app", name: e.name }
end sub

sub onResult()
    m.msg.text = m.top.result
    m.top.result = ""
end sub

function onKeyEvent(key as String, press as Boolean) as Boolean
    if not press then return false
    if m.confirm <> "" then
        if key = "back" then
            m.confirm = ""
            m.confirmTitle = ""
            m.confirmMode = ""
            m.msg.text = ""
            return true
        else if key = "left" or key = "right" then
            if m.confirmMode = "data" then
                m.confirmMode = "app"
                m.msg.text = "OK: delete " + m.confirmTitle + " from the store (uninstalls it).  Right: delete saved data only.  Back: cancel."
            else
                m.confirmMode = "data"
                m.msg.text = "OK: delete saved data for " + m.confirmTitle + ".  Left: delete app.  Back: cancel."
            end if
            return true
        else if key = "OK" then
            if m.confirmMode = "data" then
                m.top.req = { op: "delete_data", name: m.confirm, title: m.confirmTitle }
                m.msg.text = "Deleting saved data for " + m.confirmTitle + "..."
            else
                m.top.req = { op: "delete_app", name: m.confirm, title: m.confirmTitle }
                m.msg.text = "Deleting " + m.confirmTitle + " from the store..."
            end if
            m.confirm = ""
            return true
        end if
    end if
    if key = "info" or key = "options" then
        i = m.list.itemFocused
        if i >= 0 and i < m.entries.count() then
            e = m.entries[i]
            if e.kind = "app" then
                m.confirm = e.name
                m.confirmTitle = e.title
                m.confirmMode = "app"
                m.msg.text = "OK: delete " + e.title + " from the store (uninstalls it).  Right: delete saved data only.  Back: cancel."
                return true
            end if
        end if
    end if
    if key = "back" then
        m.top.req = { op: "exit" }
        return true
    end if
    return false
end function
