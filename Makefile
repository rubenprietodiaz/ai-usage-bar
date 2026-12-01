PREFIX ?= $(HOME)/.local
VERSION ?= 0.1.4
AGENT  := $(HOME)/Library/LaunchAgents/com.github.ai-usage-bar.plist

build:
	mkdir -p build
	python3 scripts/embed_assets.py build/BrandMarks.swift
	swiftc -O -swift-version 5 src/main.swift build/BrandMarks.swift -o build/ai-usage-bar

test: build
	build/ai-usage-bar --test
	build/ai-usage-bar --png && test -s /tmp/rings.png && echo "icon ok (/tmp/rings.png)"

install: build
	install -d $(PREFIX)/bin
	install build/ai-usage-bar $(PREFIX)/bin

# start at login / stop starting at login
login: install
	printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>Label</key><string>com.github.ai-usage-bar</string><key>ProgramArguments</key><array><string>$(PREFIX)/bin/ai-usage-bar</string></array><key>RunAtLoad</key><true/></dict></plist>\n' > $(AGENT)
	launchctl bootout gui/$$(id -u) $(AGENT) 2>/dev/null; launchctl bootstrap gui/$$(id -u) $(AGENT)

logout:
	launchctl bootout gui/$$(id -u) $(AGENT) 2>/dev/null; rm -f $(AGENT)

dmg:
	./scripts/package-dmg.sh $(VERSION)

.PHONY: build test install login logout dmg
