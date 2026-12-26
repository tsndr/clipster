.DEFAULT_GOAL := help

APP_NAME      := Clipster
BUILD_DIR     := build
DEBUG_APP     := $(BUILD_DIR)/Debug/$(APP_NAME).app
RELEASE_APP   := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR   := /Applications
INSTALLED_APP := $(INSTALL_DIR)/$(APP_NAME).app

.PHONY: help build release package test test-release test-site run install uninstall clean

help: ## List available commands
	@echo "Available commands:"
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z0-9_-]+:.*## / {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Build Debug configuration
	./scripts/bundle.sh debug "$(DEBUG_APP)"

release: ## Build universal Release configuration
	CLIPSTER_UNIVERSAL=1 CODESIGN_IDENTITY=- ./scripts/bundle.sh release "$(RELEASE_APP)"

package: ## Build local ad-hoc universal DMG
	./scripts/release.sh --allow-adhoc --skip-notarize --skip-tests

test: ## Run unit tests
	swift test

test-release: ## Run release pipeline tests
	./scripts/test-release-pipeline.sh

test-site: ## Run GitHub Pages site tests
	node --test docs/tests/site.test.mjs

run: build ## Build Debug and launch Clipster.app
	open "$(DEBUG_APP)"

install: release ## Build Release and install to /Applications
	codesign --verify --deep --strict "$(RELEASE_APP)"
	rm -rf "$(INSTALLED_APP)"
	ditto "$(RELEASE_APP)" "$(INSTALLED_APP)"
	codesign --verify --deep --strict "$(INSTALLED_APP)"
	@echo "Installed $(INSTALLED_APP)"

uninstall: ## Remove Clipster.app from /Applications
	rm -rf "$(INSTALLED_APP)"

clean: ## Remove build artifacts
	rm -rf "$(BUILD_DIR)" .build
