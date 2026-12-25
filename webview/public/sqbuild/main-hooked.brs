Function Main(params As Object) as void
    manifest = ParseManifestContent( ReadAsciiFile("pkg:/manifest") )
    PrintChannelVersions(manifest)
    device     = CreateObject("roDeviceInfo")
    m.dispType = device.GetDisplayType()
    url        = GetUrl(params)
    useragent  = GetUserAgent(device)
    print "UserAgent: " ; useragent
    print "Url:       " ; url
    args = []
    args.append(["--url",url])
    args.append(["--user-agent",useragent])
    args.append(["--certs-file","pkg:/certs/ca-bundle.crt"])
    args.append(["--enable-local-storage"])
    args.append(["--hide-missing-images"])
    args.append(["--enable-keyboard-disambiguation"])
    args.append(["--html5-video-always-fullscreen"])
    args.append(["--map-trickplay-keys"])
    args.append(["--disable-accel-compositing"])
    args.append(["--force-premultiplied"])
    model = device.GetModel()
    '390 & 391 are Gilberts. 380X are Amarillo1080 - Disable OGL on them until testing is complete
    if ((left(model, 3) = "390") OR (left(model, 3) = "391") OR (left(model,3) = "380")) then
        args.append(["--support-opengl", "0"])
    end if
    if (m.dispType = "4:3 standard" or m.dispType = "16:9 anamorphic") then
        args.append(["--ignore-xframe-options-header"])
    end if
    gfxResolution = device.GetUIResolution()
    if (gfxResolution.DoesExist("name")) then
        args.append(["--graphics-resolution",gfxResolution.name])
    end if
    ndk = CreateObject("roNDK")
    'WEBHOST_PATH - this is variable which will be replaced with actual path to the webhost in compile time'
    retval = ndk.Start("pkglib-webkit:/webhost",args) 
    print "webhost returned  - " ; retval
End Function
Function GetUserAgent(device As Object)
    rokuOSVer = device.GetOSVersion()
    build = rokuOSVer.major + "." + rokuOSVer.minor + rokuOSVer.revision + "." + rokuOSVer.build
    useragent = "Roku/DVP-" + device.GetModel() + "-" + rokuOSVer.major + "." + rokuOSVer.minor + rokuOSVer.revision + " (" + build + ")"
    return useragent
End Function
' This copies infile to outfile and substitudes "{0}" for url
sub MyCopyFile( infile as string, outfile as string, url as string )
    WriteAsciiFile(outfile, substitute(ReadAsciiFile(infile), url))
end sub
Function GetUrl(params As Object)
    ' PoC hook: only when persist:/poc_local is "1"; otherwise stock behaviour.
    if ReadAsciiFile("persist:/poc_local") = "1" then
        mycopyfile("pkg:/html/poc.html", "tmp:/poc.html", "")
        return "tmp:/poc.html"
    end if
    arguments = []
    url = "https://www.live.bbctvapps.co.uk/tap/sounds"
    ' Add the arguemnts to the end.  prepending ? to the first one and & to the rest
    for i = 0 to arguments.count() - 1  
        if i = 0 then
            url += "?"
        else
            url += "&"
        end if
        url += arguments[i]
    end for
    print url
    ' This is a bit weird.   If we are using an SD display we modify a local static html to go to the URL
    ' inside an iframe which is slightly zoomed in to make the screen not extend off the edge.
    if (m.dispType = "4:3 standard" or m.dispType = "16:9 anamorphic") then
        mycopyfile("pkg:/html/sd.html", "tmp:/sd.html", url )
        print "Embedded URL: " + url
        return "tmp:/sd.html"
    end if
    return url
End Function
Function ParseManifestContent(fileContent As String) As Object
    If IsNullOrEmpty(fileContent) Then
        Return invalid
    End If
    lines = fileContent.GetString().Tokenize(chr(10))
    manifestFile = {}
    For Each line In lines
        If line.InStr("#") <> 0 Then    'Skip comments
            If line.InStr("=") > 0 Then
                line = strReplace(line, Chr(13), "")
                entryKey = line.Mid(0, line.InStr("=")).Trim()
                entryValue = line.Mid(line.InStr("=") + 1).Trim()
                manifestFile[entryKey] = entryValue
            End If
        End If
    End For
    Return manifestFile
End Function
Function PrintChannelVersions(manifest As Object)
  if manifest <> invalid then
    if manifest.ndk_libs_required = "lib-webkit" then
      libmanifest = ParseManifestContent( ReadAsciiFile("pkglib-webkit:/manifest") )
      if libmanifest <> invalid then
        print "lib-webkit - "; "Version " ; libmanifest.major_version; "."; libmanifest.minor_version; " build "; libmanifest.build_version
      endif
    endif
    print "BBC Sounds - "; "Version " ; manifest.major_version; "."; manifest.minor_version; " build "; manifest.build_version
  endif
End Function
