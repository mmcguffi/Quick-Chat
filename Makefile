# Where `make install` puts the app. For only your account: make install PREFIX="$HOME/Applications"
PREFIX = /Applications
INSTALLED = $(PREFIX)/scrap chat.app

.PHONY: all test install uninstall open icon clean quit

all:
	scripts/build.sh

# Needs no account and leaves your own chats and settings alone.
test:
	scripts/check.sh
	scripts/test.sh

install: all quit
	mkdir -p "$(PREFIX)"
	rm -rf "$(INSTALLED)"
	cp -R "build/scrap chat.app" "$(INSTALLED)"

open: install
	open "$(INSTALLED)"

uninstall: quit
	rm -rf "$(INSTALLED)"

# Asks a running scrap chat to quit and waits until its backend has been cleaned up.
quit:
	@killall ScrapChat 2>/dev/null || true
	@while killall -0 ScrapChat 2>/dev/null; do sleep 0.1; done

icon:
	rm -rf build/AppIcon.iconset
	mkdir -p build/AppIcon.iconset
	xcrun swiftc $(SWIFTC_ARGS) -o build/draw-icon scripts/icon.swift
	build/draw-icon build/AppIcon.iconset
	iconutil --convert icns --output Resources/AppIcon.icns build/AppIcon.iconset

clean:
	rm -rf build .build
