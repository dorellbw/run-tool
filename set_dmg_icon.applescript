use framework "AppKit"
on run argv
    set iconPath to item 1 of argv
    set dmgPath to item 2 of argv
    set img to current application's NSImage's alloc()'s initWithContentsOfFile:iconPath
    current application's NSWorkspace's sharedWorkspace()'s setIcon:img forFile:dmgPath options:0
end run
