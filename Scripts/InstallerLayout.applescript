on run args
    set folderPath to POSIX file (item 1 of args) as alias
    tell application "Finder"
        set rootFolder to folderPath as alias
        open rootFolder
        set win to container window of rootFolder
        set current view of win to icon view
        set toolbar visible of win to false
        set statusbar visible of win to false
        set bounds of win to {220, 160, 820, 552}
        set opts to icon view options of win
        set arrangement of opts to not arranged
        set icon size of opts to 104
        set text size of opts to 13
        set background picture of opts to file ".background:install.png" of rootFolder
        set position of item "Focal.app" of rootFolder to {148, 200}
        set position of item "Applications" of rootFolder to {452, 200}
        update rootFolder without registering applications
        close win
    end tell
end run
