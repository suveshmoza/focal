import XCTest

final class JourneyTests: FocalCase {
    func testLibraryViewFocus() {
        launch()
        ready(window.buttons["Bay 2.png"])
        let tabs = window.toolbars.radioGroups["Library view"].radioButtons
        let sidebar = window.staticTexts["Favorites"]
        ready(sidebar)
        for name in ["Months", "Years", "All Photos", "Years", "Months"] {
            tabs[name].click()
        }
        app.typeKey(.space, modifierFlags: [])
        tabs["All Photos"].click()
        XCTAssertTrue(sidebar.isHittable, "Switching views moved keyboard focus to Toggle Sidebar")
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.space, modifierFlags: [])
        ready(window.toolbars.buttons["Back to Library"])
    }

    private func waitForSelectionCount(_ count: Int) {
        let suffix = " · \(count) selected"
        if #available(macOS 27, *) {
            let subtitle = window.staticTexts.matching(NSPredicate(format: "value ENDSWITH %@", suffix)).firstMatch
            wait("Missing native selection count") { subtitle.exists }
        } else {
            let subtitle = window.staticTexts["library-counts"]
            wait("Missing animated selection count") { (subtitle.value as? String)?.hasSuffix(suffix) == true }
        }
    }

    func testLibraryCounts() {
        launch("filmstrip")
        let tile = window.buttons["Bay 2.png"]
        ready(tile)
        let tabs = window.toolbars.radioGroups["Library view"]
        ready(tabs)
        let center = tabs.frame.midX
        XCTAssertEqual(center, window.frame.midX, accuracy: 8)
        tile.click()
        for _ in 1..<9 { app.typeKey(.rightArrow, modifierFlags: .shift) }
        waitForSelectionCount(9)
        app.typeKey(.rightArrow, modifierFlags: .shift)
        waitForSelectionCount(10)
        XCTAssertEqual(tabs.frame.midX, center, accuracy: 1)
        command("a")
        waitForSelectionCount(40)
        XCTAssertEqual(tabs.frame.midX, center, accuracy: 1)
    }

    func testLibrarySourceTransitions() {
        launch()
        let bay = window.buttons["Bay 2.png"]
        let reef = window.buttons["Reef.png"]
        let tabs = window.toolbars.radioGroups["Library view"].radioButtons
        ready(reef)
        bay.click()
        command("n")
        ready(app.textFields["Album name"])
        app.typeText("Weekends")
        app.buttons["Create"].click()
        wait("Album kept unrelated photos") { bay.exists && !reef.exists }

        tabs["Years"].click()
        ready(window.buttons["2024"])
        window.staticTexts["Coast"].click()
        ready(window.buttons["2023"])

        // Switch sources without waiting for the month covers to load.
        tabs["Months"].click()
        let album = window.staticTexts["Weekends"]
        ready(album)
        // Click through the album's drag destination as a mouse would.
        album.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        tabs["All Photos"].click()
        wait("Album did not replace the folder timeline") { bay.exists && bay.isHittable && !reef.exists }
        window.staticTexts["Favorites"].click()
        ready(window.staticTexts["No Favorites Yet"])
        window.staticTexts["All Photos"].click()
        ready(reef)
        tabs["Years"].click()
        window.buttons["2024"].click()
        window.buttons["January 2024"].click()
        open("Reef.png")
        ready(window.staticTexts["8 of 8"])
    }

    func testWelcome() {
        launch("welcome")
        ready(app.staticTexts["Welcome to Focal"])
        ready(app.buttons["Choose Folders…"])
        ready(app.buttons["Open Files…"])
    }

    func testLibraryNavigation() {
        launch()
        open()
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Bay 10.png"])
        app.typeKey(.leftArrow, modifierFlags: [])
        ready(window.staticTexts["Bay 2.png"])
        command("i")
        ready(window.buttons["Close Info"])
        command("i")
        command("s", modifiers: [.command, .option])
        ready(window.collectionViews["Filmstrip"])
        command("1")
        command("0")
        command("[")
        ready(window.buttons["Bay 2.png"])
    }

    func testOpeningZoom() {
        launch()
        open()
        let zoom = window.toolbars.sliders["Photo zoom"]
        ready(zoom)
        wait("A small photo should open at actual size") { zoom.value as? String == "100%" }
        command("0")
        wait("Zoom to Fit should still enlarge a small photo") { zoom.value as? String == "Fit" }
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Bay 10.png"])
        wait("Navigation should reset manual zoom") { zoom.value as? String == "100%" }
        command(",")
        let enlarge = app.switches["viewer.enlargeSmallPhotos"]
        ready(enlarge)
        enlarge.click()
        command("w")
        app.typeKey(.leftArrow, modifierFlags: [])
        ready(window.staticTexts["Bay 2.png"])
        wait("The next photo should use the new preference") { zoom.value as? String == "Fit" }
    }

    func testFilmstripClicks() {
        launch("filmstrip")
        ready(window.buttons["Shot 1.png"])
        open()
        command("s", modifiers: [.command, .option])
        let strip = window.collectionViews["Filmstrip"]
        ready(strip)
        let center = window.frame.midX
        // Cross the initial viewport and the 32-item page boundary in both directions.
        for name in ["Cape.png", "Reef.png", "Shot 8.png", "Shot 16.png", "Shot 24.png",
                     "Shot 32.png", "Shot 24.png", "Shot 16.png"] {
            let tile = strip.buttons[name]
            ready(tile)
            // Exercise mouse hit testing, independently of the accessibility press action.
            tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            ready(window.staticTexts[name])
            wait("Filmstrip did not center \(name)") { abs(tile.frame.midX - center) <= 1 }
        }
    }

    private func changeExposure() {
        command("e")
        let exposure = window.sliders["Exposure"]
        ready(exposure)
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).click()
        ready(window.buttons["Reset Exposure"])
    }

    func testEditCropAndResume() {
        launch()
        open()
        changeExposure()
        command("k")
        ready(window.buttons["Apply Crop"])
        window.buttons["Apply Crop"].click()
        window.toolbars.buttons["Done"].click()
        ready(edit)
        launch(resume: true)
        open()
        command("e")
        ready(window.buttons["Reset Exposure"])
        window.toolbars.buttons["Cancel"].click()
        ready(edit)
    }

    func testSearchSelection() {
        launch()
        ready(window.buttons["Cape.png"])
        command("f")
        app.typeText("Bay")
        wait("Unrelated file remained visible") { !self.window.buttons["Cape.png"].exists }
        app.typeKey(.return, modifierFlags: [])
        window.buttons["Bay 2.png"].click()
        command("a")
        app.typeKey(.return, modifierFlags: [])
        ready(window.staticTexts["1 of 2"])
        command("[")
        ready(window.buttons["Bay 2.png"])
    }

    func testRecoveryFromUnreadableFile() {
        launch("broken")
        open("Broken.jpg")
        ready(window.buttons["Try Again"])
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Cape.png"])
        wait("Viewer did not recover") { self.edit.isEnabled && !self.window.buttons["Try Again"].exists }
    }

    func testEmptyLibraryAndSettings() {
        launch("empty")
        ready(window.staticTexts["No Photos or Videos"])
        command(",")
        ready(app.buttons["Clear Cache"])
        command("w")
        ready(window.staticTexts["No Photos or Videos"])
    }

    func testFavoriteAndAlbum() {
        launch()
        ready(window.buttons["Bay 2.png"])
        window.buttons["Bay 2.png"].click()
        app.typeKey("f", modifierFlags: [])
        ready(window.buttons["Bay 2.png, Favorite"])
        command("n")
        ready(app.textFields["Album name"])
        app.typeText("Weekends")
        app.buttons["Create"].click()
        ready(window.staticTexts["Weekends"])
    }

    func testAlbumNameOnReturn() {
        launch()
        ready(window.buttons["Bay 2.png"])
        let field = app.textFields["Album name"]
        command("n")
        ready(field)
        app.typeText("Spring")
        app.typeKey(.return, modifierFlags: [])
        ready(window.staticTexts["Spring"])
        wait("The new album sheet stayed open") { !field.exists }

        command("n")
        ready(field)
        app.typeText("Spring")
        ready(app.staticTexts["An album with this name already exists."])
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        app.typeText(" Break")
        app.typeKey(.return, modifierFlags: [])
        ready(window.staticTexts["Spring Break"])
        wait("The corrected album name was not accepted") { !field.exists }
    }

    func testViewerFavoriteButton() {
        launch()
        open()
        let add = window.toolbars.buttons["Add to Favorites"]
        let remove = window.toolbars.buttons["Remove from Favorites"]
        ready(add)
        add.click()
        ready(remove)
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(add)
        app.typeKey(.leftArrow, modifierFlags: [])
        ready(remove)
        wait("Viewer favorite action did not become available") { remove.isEnabled }
        app.typeKey("f", modifierFlags: [])
        ready(add)
        window.toolbars.buttons["Back to Library"].click()
        ready(window.buttons["Bay 2.png"])
    }

    func testRenameAndUndoTrash() {
        launch()
        open()
        menu("File", "Rename…")
        let renameSheet = window.sheets.firstMatch
        ready(renameSheet.textFields["File name"])
        app.typeText("Reef sunset")
        renameSheet.buttons["Rename"].click()
        let title = window.staticTexts["Reef sunset.png"]
        ready(title)
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertFalse(window.sheets.firstMatch.exists)
        wait("Viewer did not advance after Move to Trash") { !title.exists && self.edit.isEnabled }
        XCTAssertFalse(window.staticTexts["trash-progress"].exists)
        command("[")
        ready(window.buttons["Reef.png"])
        let renamed = window.buttons["Reef sunset.png"]
        XCTAssertFalse(renamed.exists)
        command("z")
        ready(renamed)
    }

    func testBatchTrashProgressAndUndo() {
        launch("batchTrash")
        let first = window.buttons["Bay 2.png"]
        let second = window.buttons["Bay 10.png"]
        ready(second)
        first.click()
        app.typeKey(.rightArrow, modifierFlags: .shift)
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertFalse(window.sheets.firstMatch.exists)
        let pill = window.staticTexts["trash-progress"]
        wait("Missing intermediate Trash count") { pill.exists && pill.value as? String == "Deleted 1 / 2" }
        XCTAssertGreaterThan(pill.frame.minX, window.frame.midX)
        XCTAssertGreaterThan(pill.frame.minY, window.frame.midY)
        let capture = XCTAttachment(screenshot: window.screenshot())
        capture.name = "batch-trash-progress"
        capture.lifetime = .keepAlways
        add(capture)
        wait("Batch deletion did not finish") { !pill.exists && !first.exists && !second.exists }
        ready(window.buttons["Cape.png"])
        command("z")
        ready(first)
        ready(second)
    }

    private func startBatchExport() -> XCUIElement {
        launch("batchExport")
        ready(window.buttons["Shot 4.png"])
        window.buttons["Bay 2.png"].click()
        command("a")
        waitForSelectionCount(12)
        command("e", modifiers: [.command, .shift])
        let progress = window.staticTexts["export-progress"]
        wait("Missing export progress") { progress.exists && progress.value as? String == "Exported 7 / 12" }
        XCTAssertFalse(window.sheets.firstMatch.exists)
        XCTAssertGreaterThan(progress.frame.minX, window.frame.midX)
        XCTAssertGreaterThan(progress.frame.minY, window.frame.midY)
        XCTAssertTrue(window.buttons["Cancel Export"].isHittable)
        return progress
    }

    func testBrowseAndCopyDuringExport() {
        let progress = startBatchExport()
        app.typeKey(.escape, modifierFlags: [])
        open()
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Bay 10.png"])
        wait("Viewer still loading") { self.edit.isEnabled }
        command("s", modifiers: [.command, .option])
        let strip = window.collectionViews["Filmstrip"]
        ready(strip)
        XCTAssertLessThan(progress.frame.maxY, strip.frame.minY)
        XCTAssertTrue(window.buttons["Cancel Export"].isHittable)
        XCTAssertEqual(progress.value as? String, "Exported 7 / 12")
        command("c")
        let notice = window.staticTexts["action-notice"]
        wait("Missing copy confirmation") { notice.exists && notice.value as? String == "Image copied" }
        XCTAssertFalse(progress.frame.intersects(notice.frame))
        wait("Export lost its original selection") { progress.exists && progress.value as? String == "Exported 12 photos" }
        XCTAssertFalse(window.buttons["Cancel Export"].exists)
        XCTAssertTrue(window.staticTexts["Bay 10.png"].exists)
    }

    func testCancelExportDuringTrash() {
        let progress = startBatchExport()
        // The first two files have already been exported and must be unlocked.
        app.typeKey(.escape, modifierFlags: [])
        window.buttons["Bay 2.png"].click()
        app.typeKey(.rightArrow, modifierFlags: .shift)
        app.typeKey(.delete, modifierFlags: .command)
        let trash = window.staticTexts["trash-progress"]
        wait("Trash did not start alongside export") { trash.exists && trash.value as? String == "Deleted 1 / 2" }
        let cancel = window.buttons["Cancel Export"]
        XCTAssertFalse(trash.frame.intersects(progress.frame.union(cancel.frame)))
        XCTAssertTrue(cancel.isHittable)
        cancel.click()
        wait("Cancellation lost completed copies") { progress.exists && progress.value as? String == "Canceled · 7 saved" }
        wait("Cancellation interrupted Trash") { !trash.exists && !self.window.buttons["Bay 10.png"].exists }
    }

    func testReviewPartialExport() {
        launch("batchError")
        let first = window.buttons["Bay 2.png"]
        ready(first)
        first.click()
        command("a")
        command("e", modifiers: [.command, .shift])
        let details = window.buttons["Review Export Errors"]
        ready(details)
        XCTAssertFalse(window.sheets.firstMatch.exists)
        let progress = window.staticTexts["export-progress"]
        XCTAssertEqual(progress.value as? String, "Exported 7 / 8")
        first.click()
        details.click()
        ready(app.staticTexts["Exported 7 of 8 Photos"])
        app.buttons["OK"].click()
        wait("Reviewed errors remained visible") { !details.exists && !progress.exists }
    }

    func testCloseDuringExport() {
        let progress = startBatchExport()
        command("w")
        let keep = app.buttons["Keep Exporting"]
        ready(keep)
        keep.click()
        wait("Keeping the export closed the window") {
            !keep.exists && progress.exists && progress.value as? String == "Exported 7 / 12"
        }
        command("w")
        let stop = app.buttons["Stop and Close"]
        ready(stop)
        stop.click()
        wait("Stop and Close did not close the window") { !self.window.exists }
    }

    func testNewWindowWithDraft() {
        launch()
        open()
        changeExposure()
        menu("File", "New Window")
        ready(window.buttons["Bay 2.png"])
        XCTAssertGreaterThanOrEqual(app.windows.count, 2)
        command("w")
        ready(app.buttons["Reset Exposure"])
        ready(app.toolbars.buttons["Done"])
    }

    func testExternalFile() {
        launch("finder")
        ready(window.buttons["Browse This Folder…"])
        command("i")
        ready(window.buttons["Close Info"])
        command("i")
        command("[")
        ready(app.staticTexts["Welcome to Focal"])
    }

    func testPlayback() {
        launch("media")
        open("Beach.jpg, Live Photo")
        ready(window.buttons["Play Live Photo"])
        app.typeKey(.space, modifierFlags: [])
        ready(window.descendants(matching: .any)["Stop Live Photo"])
        ready(window.buttons["Play Live Photo"])
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Bird.gif"])
        ready(edit)
        let playback = window.buttons.matching(NSPredicate(format: "label ENDSWITH ' Animation'")).firstMatch
        ready(playback)
        let initial = playback.label
        XCTAssertEqual(playback.frame.width, playback.frame.height, accuracy: 1)
        XCTAssertEqual(playback.frame.width, 40, accuracy: 1)
        // The glass beside the glyph should respond to clicks.
        playback.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).click()
        ready(window.buttons[initial == "Play Animation" ? "Pause Animation" : "Play Animation"])
        app.typeKey(.space, modifierFlags: [])
        ready(window.buttons[initial])
        app.typeKey(.rightArrow, modifierFlags: [])
        ready(window.staticTexts["Boat.mp4"])
        XCTAssertFalse(edit.exists)
        app.typeKey(.space, modifierFlags: [])
        command("[")
        ready(window.buttons["Boat.mp4, Video"])
    }
}
