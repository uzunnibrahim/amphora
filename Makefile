# Amphora developer tasks. Plain `swift build` / `swift test` work too.

VERSION := $(shell sed -n 's/.*static let current = "\(.*\)"/\1/p' Sources/AmphoraKit/Doctor/DoctorReport.swift)

.PHONY: build test schema dist app icon clean

build:
	swift build

test:
	swift test

# Re-embed the recipe schema after changing it in ../amphora-recipes.
schema:
	scripts/embed-schema.sh

# Release binary plus a zip for handing to someone else.
dist:
	swift build -c release
	mkdir -p dist
	cp "$$(swift build -c release --show-bin-path)/amphora" dist/amphora
	cp "scripts/Amphora Doctor.command" dist/
	rm -f dist/amphora-$(VERSION)-macos-arm64.zip
	cd dist && zip -q amphora-$(VERSION)-macos-arm64.zip amphora "Amphora Doctor.command"
	@echo "dist/amphora ($(VERSION)) and dist/amphora-$(VERSION)-macos-arm64.zip"

# Double-clickable dashboard in dist/Amphora.app.
app:
	scripts/build-app.sh

# Redraw the app icon from scripts/make-icon.swift.
icon:
	swift scripts/make-icon.swift

clean:
	rm -rf .build dist
