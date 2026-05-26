APP_NAME = RunTool
BUILD_DIR = .build/release
APP_BUNDLE = $(APP_NAME).app

.PHONY: build run bundle install dmg clean

build:
	swift build -c release 2>&1

run:
	swift run

bundle: build
	rm -rf "$(APP_BUNDLE)"
	mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	mkdir -p "$(APP_BUNDLE)/Contents/Resources"
	cp "$(BUILD_DIR)/RunTool" "$(APP_BUNDLE)/Contents/MacOS/"
	cp -r "$(BUILD_DIR)/RunTool_RunTool.bundle" "$(APP_BUNDLE)/"
	cp Info.plist "$(APP_BUNDLE)/Contents/"
	cp Sources/RunTool/Resources/AppIcon.icns "$(APP_BUNDLE)/Contents/Resources/"
	@echo "Built $(APP_BUNDLE)"

install: bundle
	rm -rf "/Applications/$(APP_BUNDLE)"
	cp -r "$(APP_BUNDLE)" /Applications/
	@echo "Installed to /Applications/$(APP_BUNDLE)"

dmg: bundle
	$(eval STAGING := $(shell mktemp -d))
	cp -r "$(APP_BUNDLE)" "$(STAGING)/"
	ln -s /Applications "$(STAGING)/Applications"
	hdiutil create -volname "$(APP_NAME)" -srcfolder "$(STAGING)" -ov -format UDZO "$(APP_NAME).dmg"
	rm -rf "$(STAGING)"
	osascript set_dmg_icon.applescript "$(PWD)/Sources/RunTool/Resources/AppIcon.icns" "$(PWD)/$(APP_NAME).dmg"
	@echo "Created $(APP_NAME).dmg"

clean:
	rm -rf .build "$(APP_BUNDLE)"
