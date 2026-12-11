.DEFAULT_GOAL := app

BUILD := .build
CHECKS := $(BUILD)/checks
SWIFTC := xcrun swiftc -O -swift-version 5 -module-cache-path $(CHECKS)/modules
LIBRARY := Focal/Library.swift Focal/LibraryDatabase.swift Focal/LibraryScanner.swift
IMAGE := Focal/ImagePipeline.swift
GRID := Focal/Grid.swift Focal/GridLayout.swift Focal/GridTile.swift

.PHONY: app check benchmark volume-check

app:
	xcodebuild -quiet -project Focal.xcodeproj -scheme Focal -configuration Release -destination 'generic/platform=macOS' -derivedDataPath $(BUILD)/DerivedData build
	mkdir -p dist
	ditto $(BUILD)/DerivedData/Build/Products/Release/Focal.app dist/Focal.app
	codesign --verify --deep --strict dist/Focal.app

check: $(CHECKS)/images $(CHECKS)/library $(CHECKS)/workspace $(CHECKS)/grid $(CHECKS)/viewer
	$(CHECKS)/images
	$(CHECKS)/library --events
	$(CHECKS)/workspace
	$(CHECKS)/grid
	$(CHECKS)/viewer

benchmark: $(CHECKS)/library $(CHECKS)/grid
	$(CHECKS)/library --archive
	/usr/bin/time -l $(CHECKS)/grid

volume-check: $(CHECKS)/library
	$(CHECKS)/library --volume

$(CHECKS):
	mkdir -p $@

$(CHECKS)/images: $(IMAGE) Tests/ImageChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/library: $(LIBRARY) $(IMAGE) Tests/LibraryChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/workspace: $(LIBRARY) $(IMAGE) Focal/ImageViewer.swift Focal/Workspace.swift Tests/WorkspaceChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/viewer: $(IMAGE) Focal/ImageViewer.swift Tests/ViewerChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

$(CHECKS)/grid: $(LIBRARY) $(IMAGE) $(GRID) Tests/GridChecks.swift | $(CHECKS)
	$(SWIFTC) $^ -o $@

.PHONY: launch-check
launch-check: $(CHECKS)/launch
	$(CHECKS)/launch dist/Focal.app

$(CHECKS)/launch: Tests/LaunchCheck.swift | $(CHECKS)
	$(SWIFTC) -parse-as-library $< -o $@
