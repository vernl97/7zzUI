# Makefile for 7zzUI — thin aliases over the scripts and xcodebuild commands.
# The scripts hold the logic; these targets only shorten the typing.

PROJECT := -project 7zzUI.xcodeproj -scheme 7zzUI
DEST    := -destination 'platform=macOS,arch=$(shell uname -m)'
# ADHOC=1: sign ad hoc as CI does, for machines without the maintainer's team.
ifeq ($(ADHOC),1)
# Own DerivedData: switching signing in a shared one breaks embedded-binary validation.
SIGN := CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= -derivedDataPath build/DerivedData-adhoc
export SEVENZZUI_ADHOC := 1
endif
SWIFT_DIRS := 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests Packages/SevenZipCore

.PHONY: help check check-full check-all test-one build test lint format map check-arch check-loc unused smoke finder

help: ## show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "%-12s %s\n", $$1, $$2}'

check: ## lint + rules + build + tests for your changes (terse)
	@Scripts/check-fast.sh

check-full: ## canonical full gate (lint + rules + package tests + full suite + periphery)
	@Scripts/check-full.sh

check-all: ## lint + rules + build + the full test suite
	@Scripts/check-fast.sh --all

test-one: ## run one test class/method via the fast check (TEST=Class[/method])
	@test -n "$(TEST)" || { printf 'usage: make test-one TEST=Class[/testMethod]\n'; exit 1; }
	@Scripts/check-fast.sh $(TEST)

build: ## build Debug for the native arch (quiet)
	@xcodebuild $(PROJECT) $(DEST) -configuration Debug build $(SIGN) -quiet

finder: ## build Debug with the Finder menu extension embedded (opt-in)
	@xcodebuild $(PROJECT) $(DEST) -configuration Debug build $(SIGN) -quiet \
		SEVENZZUI_EXCLUDED_EMBEDDED_EXTENSIONS=
	@printf 'Built 7zzUIDebug.app with its Finder extension. Enable it in System Settings, then run the app.\n'

test: ## run the full test suite (verbose log)
	@xcodebuild $(PROJECT) $(DEST) test $(SIGN)

lint: ## swift-format lint (--strict) over the Swift sources
	@xcrun swift-format lint --strict --recursive --parallel --configuration .swift-format $(SWIFT_DIRS)

format: ## swift-format format in place over the Swift sources + regenerate codebase map
	@xcrun swift-format format -i --recursive --parallel --configuration .swift-format $(SWIFT_DIRS)
	@Scripts/gen-map.sh

map: ## regenerate docs/CODEBASE_MAP.md
	@Scripts/gen-map.sh

check-arch: ## architecture / layering rules (Scripts/check-architecture.sh)
	@Scripts/check-architecture.sh

check-loc: ## localization completeness (Scripts/check-localization.py)
	@python3 Scripts/check-localization.py

unused: ## unused-code scan, Periphery (brew install periphery; config in .periphery.yml)
ifeq ($(ADHOC),1)
	@xcodebuild $(PROJECT) -configuration Debug build-for-testing $(SIGN) -quiet
	@periphery scan --strict --skip-build --index-store-path build/DerivedData-adhoc/Index.noindex/DataStore
else
	@STORE=$$(ls -td ~/Library/Developer/Xcode/DerivedData/7zzUI-*/Index.noindex/DataStore 2>/dev/null | head -n 1); if [ -n "$$STORE" ]; then periphery scan --strict --skip-build --index-store-path "$$STORE"; else periphery scan --strict; fi
endif

smoke: ## release gate (~6 min, needs the maintainer's team)
	@Scripts/smoke-test.sh Release
