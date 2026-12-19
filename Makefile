.DEFAULT_GOAL := app

BUILD := .build
CHECKS := $(BUILD)/checks
SWIFTC := xcrun swiftc -O -swift-version 5 -target $(shell uname -m)-apple-macosx14.0 -module-cache-path $(CHECKS)/modules
LIBRARY := Focal/Library.swift Focal/LibraryDatabase.swift Focal/LibraryScanner.swift Focal/LibraryQuery.swift Focal/LibraryMetadata.swift Focal/PhotoSelection.swift
LIBRARY += Focal/LibraryAlbums.swift Focal/LivePhoto.swift
IMAGE := Focal/ImagePipeline.swift Focal/WebPEncoder.swift Focal/BitmapSource.swift Focal/ImagePlayback.swift Focal/VideoFile.swift
VIEWER := Focal/CropSelection.swift Focal/ImageViewer.swift Focal/PlaybackStyle.swift Focal/AnimationControls.swift
WORKSPACE := $(LIBRARY) $(IMAGE) $(VIEWER) Focal/Editing.swift Focal/Workspace.swift Focal/LibraryControls.swift Focal/MetadataSearch.swift Focal/RecentPhotos.swift Focal/PhotoFileOperations.swift Focal/ScrollEdges.swift Focal/ThumbnailSizeItem.swift Focal/ViewerToolbar.swift Focal/ZoomFeedback.swift Focal/PhotoHistogram.swift Focal/PhotoEditor.swift Focal/PhotoActions.swift Focal/PhotoShare.swift
GRID := Focal/Grid.swift Focal/GridLayout.swift Focal/GridTile.swift
WORKSPACE += Focal/GridTile.swift Focal/Filmstrip.swift
WORKSPACE += Focal/Settings.swift Focal/PhotoPrinting.swift Focal/PhotoOpenWith.swift
WORKSPACE += Focal/Slideshow.swift Focal/BatchExport.swift Focal/PhotoDrag.swift
WORKSPACE += Focal/AlbumActions.swift Focal/WindowSync.swift Focal/VideoPlayback.swift

.PHONY: app check benchmark volume-check

app:
	xcodebuild -quiet -project Focal.xcodeproj -scheme Focal -configuration Release -destination 'generic/platform=macOS' -derivedDataPath $(BUILD)/DerivedData build
	mkdir -p dist
	ditto $(BUILD)/DerivedData/Build/Products/Release/Focal.app dist/Focal.app
	codesign --verify --deep --strict dist/Focal.app

check: $(CHECKS)/images $(CHECKS)/info $(CHECKS)/library $(CHECKS)/workspace $(CHECKS)/actions $(CHECKS)/grid $(CHECKS)/viewer $(CHECKS)/playback $(CHECKS)/video $(CHECKS)/windows
	$(CHECKS)/images
	$(CHECKS)/info
	$(CHECKS)/library --events
	$(CHECKS)/workspace
	$(CHECKS)/actions
	$(CHECKS)/grid
	$(CHECKS)/viewer
	$(CHECKS)/playback
	$(CHECKS)/video
	$(CHECKS)/windows

benchmark: $(CHECKS)/library $(CHECKS)/grid
	$(CHECKS)/library --archive
	/usr/bin/time -l $(CHECKS)/grid

volume-check: $(CHECKS)/library
	$(CHECKS)/library --volume

$(CHECKS):
	mkdir -p $@

$(CHECKS)/images: $(IMAGE) Tests/ImageChecks.swift Tests/RawChecks.swift Tests/RawFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/playback: $(IMAGE) Tests/PlaybackChecks.swift Tests/AnimationFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/video: $(IMAGE) $(VIEWER) Focal/VideoPlayback.swift Tests/VideoFixture.swift Tests/VideoChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/info: $(IMAGE) Focal/PhotoInfo.swift Tests/PhotoInfoChecks.swift Tests/VideoFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/library: $(LIBRARY) $(IMAGE) Tests/LibraryChecks.swift Tests/CatalogMaintenanceChecks.swift Tests/StorageBenchmark.swift Tests/AlbumChecks.swift Tests/LivePhotoChecks.swift Tests/VideoFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/workspace: $(WORKSPACE) Tests/WorkspaceChecks.swift Tests/WindowSyncChecks.swift Tests/FilmstripChecks.swift Tests/SettingsChecks.swift Tests/SlideshowChecks.swift Tests/FilterChecks.swift Tests/StraightenChecks.swift Tests/FormatChecks.swift Tests/AnimationFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/actions: $(WORKSPACE) Tests/PhotoActionChecks.swift Tests/SharingChecks.swift Tests/FileOperationChecks.swift Tests/PrintingChecks.swift Tests/OpenWithChecks.swift Tests/BatchExportChecks.swift Tests/DragChecks.swift Tests/AlbumActionChecks.swift Tests/RawFixture.swift Tests/AnimationFixture.swift Tests/FrameActionChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/viewer: $(IMAGE) $(VIEWER) Tests/ViewerChecks.swift Tests/AnimationFixture.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

WINDOWS := $(WORKSPACE) Focal/Application.swift Focal/Menus.swift Focal/FocalMenuBar.swift Focal/LibraryViews.swift Focal/PhotoTimeline.swift Focal/PhotoTransition.swift Focal/PhotoInfo.swift Focal/WelcomeView.swift Focal/Grid.swift Focal/GridLayout.swift Tests/VideoFixture.swift
$(CHECKS)/windows: $(WINDOWS) Tests/WindowChecks.swift Tests/MenuBarChecks.swift Tests/MediaWindowChecks.swift | $(CHECKS)
	$(SWIFTC) -g -assert-config Debug -D FOCAL_WINDOW_CHECKS $^ -o $@

$(CHECKS)/grid: $(LIBRARY) $(IMAGE) $(GRID) Tests/GridChecks.swift | $(CHECKS)
	$(SWIFTC) -g -assert-config Debug $^ -o $@

.PHONY: launch-check
launch-check: $(CHECKS)/launch
	$(CHECKS)/launch dist/Focal.app

$(CHECKS)/launch: Tests/LaunchCheck.swift | $(CHECKS)
	$(SWIFTC) -parse-as-library $< -o $@

.PHONY: sandbox-check
sandbox-check: $(CHECKS)/sandbox
	bash Scripts/sandbox-check.sh $<

$(CHECKS)/sandbox: $(LIBRARY) $(IMAGE) $(VIEWER) Focal/VideoPlayback.swift Focal/PhotoInfo.swift Tests/VideoFixture.swift Tests/SandboxChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

.PHONY: performance-check performance-gate
performance-check performance-gate: $(CHECKS)/library $(CHECKS)/grid $(CHECKS)/images
	python3 Scripts/performance.py $(if $(filter performance-gate,$@),--enforce)

.PHONY: dmg
dmg: app
	bash Scripts/dmg.sh

.PHONY: ui-check visual-check visual-record accessibility-check
ui-check visual-check visual-record accessibility-check:
	bash Scripts/ui-tests.sh $@

.PHONY: address thread analyze
address thread analyze:
	bash Scripts/diagnostics.sh $@

.PHONY: stress-check endurance-check
stress-check endurance-check: $(CHECKS)/stress
	mkdir -p .build/quality
	/bin/bash -o pipefail -c '$< $(if $(filter endurance-check,$@),--endurance) 2>&1 | tee .build/quality/$@.log'

$(CHECKS)/stress: $(WINDOWS) Tests/AnimationFixture.swift Tests/RawFixture.swift Tests/StressChecks.swift | $(CHECKS)
	$(SWIFTC) -D FOCAL_WINDOW_CHECKS $^ -o $@

.PHONY: release-check
release-check:
	python3 Scripts/release-check.py

.PHONY: launch-smoke
launch-smoke: $(CHECKS)/launch-smoke
	$< --run

$(CHECKS)/launch-smoke: Tests/LaunchSmoke.swift | $(CHECKS)
	$(SWIFTC) -parse-as-library $< -o $@
