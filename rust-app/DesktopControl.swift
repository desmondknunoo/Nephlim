import AppKit
import Carbon

private var previous: NSRunningApplication?
private var activationObserver: NSObjectProtocol?
private var hotKey: EventHotKeyRef?
private var pressed = false
private var registered = false

// Option-Space is registered as a single shortcut, without monitoring other keys.
@_cdecl("nephlim_hotkey")
public func hotkey() -> Int32 {
    guard Thread.isMainThread else { return -1 }
    if activationObserver == nil {
        let ws = NSWorkspace.shared
        previous = ws.frontmostApplication?.processIdentifier == getpid() ? nil : ws.frontmostApplication
        activationObserver = ws.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { event in
            if let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.activationPolicy == .regular, app.processIdentifier != getpid() { previous = app }
        }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _,_,_ in pressed = true; return noErr },1,&kind,nil,nil)
        if installed == noErr {
            registered = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey),EventHotKeyID(signature:0x4e455048,id:1),GetApplicationEventTarget(),0,&hotKey) == noErr
        }
    }
    if pressed { pressed = false; return 1 }
    return registered ? 0 : -1
}

private func application(_ name: String) -> URL? {
    let names = ["settings":"System Settings", "files":"Finder", "google chrome":"Google Chrome", "chrome":"Google Chrome","text edit":"TextEdit","vs code":"Visual Studio Code","visual studio code":"Visual Studio Code"]
    let wanted = names[name.lowercased()] ?? name
    if wanted.lowercased() == "finder" { return NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.finder") }
    for folder in ["/Applications","/System/Applications","/System/Applications/Utilities","/Applications/Utilities",NSHomeDirectory()+"/Applications"] {
        guard let files = try? FileManager.default.contentsOfDirectory(at:URL(fileURLWithPath:folder),includingPropertiesForKeys:nil) else { continue }
        for file in files where file.pathExtension == "app" {
            if file.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(wanted) == .orderedSame { return file }
        }
    }
    return nil
}

private func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(parent,key as CFString,&value) == .success,let value,
          CFGetTypeID(value) == AXUIElementGetTypeID() else {return nil}
    return (value as! AXUIElement)
}
private func attribute(_ item: AXUIElement,_ key:String) -> String {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(item,key as CFString,&value)
    return value as? String ?? ""
}
// Only accept one exact, visible, enabled control in the selected window.
private func button(_ window: AXUIElement,_ label:String) -> AXUIElement? {
    let until=Date().addingTimeInterval(0.65)
    var work = [window]
    var match: AXUIElement?
    var index=0
    while index<work.count {
        guard index<600, Date()<until else{return nil}
        let item=work[index]
        index+=1
        let role=attribute(item,kAXRoleAttribute)
        if ["AXButton","AXLink","AXRadioButton","AXCheckBox","AXPopUpButton","AXTab"].contains(role) {
            let title=attribute(item,kAXTitleAttribute)
            let name=title.isEmpty ? attribute(item,kAXDescriptionAttribute) : title
            if name.caseInsensitiveCompare(label) == .orderedSame {
                var enabled:CFTypeRef?
                guard AXUIElementCopyAttributeValue(item,kAXEnabledAttribute as CFString,&enabled) == .success,
                      enabled as? Bool == true, match == nil else{return nil}
                match=item
            }
        }
        var children:CFTypeRef?
        if AXUIElementCopyAttributeValue(item,kAXVisibleChildrenAttribute as CFString,&children) != .success {
            AXUIElementCopyAttributeValue(item,kAXChildrenAttribute as CFString,&children)
        }
        if let list=children as? [AXUIElement] {
            guard work.count+list.count<=600 else{return nil}
            work.append(contentsOf:list)
        }
    }
    return match
}
private struct Target {
    let app:NSRunningApplication
    let window:AXUIElement
    let field:AXUIElement?
    let operation:String
    let text:String
}
private var target:Target?
private let keys:[String:(CGKeyCode,CGEventFlags)] = [
    "new tab":(17,.maskCommand),"next tab":(48,.maskControl),"previous tab":(48,[.maskControl,.maskShift]),
    "find":(3,.maskCommand),"zoom in":(24,.maskCommand),"zoom out":(27,.maskCommand),
    "go back":(33,.maskCommand),"go forward":(30,.maskCommand),"address bar":(37,.maskCommand),
    "new window":(45,.maskCommand),"select all":(0,.maskCommand),"copy":(8,.maskCommand),
    "page down":(121,[]),"page up":(116,[]),"next field":(48,[])]
private func desktop(_ op:String,_ text:String) -> String {
    if op == "clear" {target=nil;return ""}
    if op == "open" {
        guard let url = application(text) else {return "I couldn’t find that app."}
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at:url,configuration:config) { _,_ in }
        return "Opening " + url.deletingPathExtension().lastPathComponent
    }
    if op == "approve" {
        guard let t=target else {return "Request expired."}
        target=nil
        guard previous?.processIdentifier == t.app.processIdentifier,!t.app.isTerminated else {return "App changed. Try again."}
        let pid=t.app.processIdentifier
        let root=AXUIElementCreateApplication(pid)
        guard let win=element(root,kAXFocusedWindowAttribute),CFEqual(win,t.window) else{return "Window changed. Try again."}
        if t.operation == "press" {
            guard let expected=t.field, let live=button(win,t.text),CFEqual(live,expected),
                  AXUIElementPerformAction(live,kAXPressAction as CFString) == .success else{return "Control changed or unavailable."}
            return "Pressed " + t.text
        }
        if t.operation == "type" {
            guard let field=t.field,let focused=element(root,kAXFocusedUIElementAttribute),CFEqual(focused,field),
                  attribute(field,kAXSubroleAttribute) != "AXSecureTextField",
                  AXUIElementSetAttributeValue(field,kAXSelectedTextAttribute as CFString,t.text as CFString) == .success else {return "Choose an editable text field and try again."}
            return "Text inserted"
        }
        guard let key=keys[t.operation],
              let down=CGEvent(keyboardEventSource:nil,virtualKey:key.0,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:key.0,keyDown:false) else {return "Shortcut unavailable."}
        down.flags=key.1;up.flags=key.1
        down.postToPid(pid);up.postToPid(pid)
        return "Shortcut sent to " + (t.app.localizedName ?? "app")
    }
    target=nil
    guard keys[op] != nil || op == "type" || op == "press" else {return "Unknown command."}
    guard let app=previous,!app.isTerminated,let name=app.localizedName else {return "Focus the target app, then use Option–Space."}
    guard !["terminal","iterm2","1password","passwords","keychain access","system settings","warp"].contains(name.lowercased()) else {return "This app requires manual control."}
    guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary) else {return "Enable Nephlim in Privacy & Security → Accessibility."}
    let root=AXUIElementCreateApplication(app.processIdentifier)
    guard let win=element(root,kAXFocusedWindowAttribute) else{return "Choose a window in " + name}
    AXUIElementSetMessagingTimeout(root,0.2)
    let field=element(root,kAXFocusedUIElementAttribute)
    if let field,attribute(field,kAXSubroleAttribute) == "AXSecureTextField" {return "Password fields require manual entry."}
    if op=="press" {
        guard let item=button(win,text) else{return "unmatched"}
        target=Target(app:app,window:win,field:item,operation:op,text:text)
        return "review\n"+name
    }
    if op=="type" {
        guard let field,["AXTextArea","AXTextField","AXComboBox"].contains(attribute(field,kAXRoleAttribute)),!text.isEmpty else{return "Focus a text field in " + name}
    }
    target=Target(app:app,window:win,field:field,operation:op,text:text)
    return "review\n"+name
}
@_cdecl("nephlim_desktop")
public func control(_ op: UnsafePointer<CChar>,_ text: UnsafePointer<CChar>,_ output:UnsafeMutablePointer<CChar>,_ size:Int32){
    guard Thread.isMainThread,size>0 else{return}
    let result=desktop(String(cString:op),String(cString:text))
    _=result.withCString{strlcpy(output,$0,Int(size))}
}
