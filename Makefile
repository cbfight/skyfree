APP        := skyfree
VERSION    := 1.0.0
BUILD      := build
SRC        := Sources/main.swift
BUNDLE     := $(BUILD)/skyfree.app
PREFIX     ?= /Applications

SWIFTC     := swiftc
FLAGS      := -O -whole-module-optimization -swift-version 5
MIN_MACOS  := 13.0

.PHONY: all native universal bundle install smoke clean uninstall

all: universal bundle

native:
	@mkdir -p $(BUILD)
	$(SWIFTC) $(FLAGS) -o $(BUILD)/$(APP) $(SRC)

universal:
	@mkdir -p $(BUILD)
	$(SWIFTC) $(FLAGS) -target arm64-apple-macos$(MIN_MACOS)  -o $(BUILD)/$(APP)-arm64  $(SRC)
	$(SWIFTC) $(FLAGS) -target x86_64-apple-macos$(MIN_MACOS) -o $(BUILD)/$(APP)-x86_64 $(SRC)
	lipo -create -output $(BUILD)/$(APP) $(BUILD)/$(APP)-arm64 $(BUILD)/$(APP)-x86_64
	@lipo -archs $(BUILD)/$(APP)

bundle: universal
	@rm -rf $(BUNDLE)
	@mkdir -p $(BUNDLE)/Contents/MacOS
	@cp $(BUILD)/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	@sed 's/__VERSION__/$(VERSION)/' packaging/Info.plist > $(BUNDLE)/Contents/Info.plist
	@codesign --force --sign - --identifier com.skyfree.app $(BUNDLE) 2>/dev/null || \
	 echo "warning: ad-hoc signing failed, Accessibility may not stick"
	@echo "built $(BUNDLE)"

install: bundle
	@bash scripts/install.sh "$(BUNDLE)" "$(PREFIX)"

smoke: native
	@bash scripts/smoke.sh "$(BUILD)/$(APP)"

uninstall:
	@rm -rf "$(PREFIX)/skyfree.app"
	@echo "removed $(PREFIX)/skyfree.app"

clean:
	@rm -rf $(BUILD)
