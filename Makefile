# Pocket Monitor task runner. Run `make help` to list the targets.

APP := build/Pocket Monitor.app

.DEFAULT_GOAL := help
.PHONY: help app app-debug run install web icon clean

help: ## List the targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

app: ## Build the Mac app (release)
	@./scripts/build-app.sh release

app-debug: ## Build the Mac app (debug)
	@./scripts/build-app.sh debug

run: app ## Build the Mac app and open it
	@open "$(APP)"

install: app ## Build the Mac app and copy it to /Applications
	@rm -rf "/Applications/Pocket Monitor.app"
	@cp -R "$(APP)" "/Applications/Pocket Monitor.app"
	@echo "Installed /Applications/Pocket Monitor.app"

web: ## Run the interface in a browser, with the dev server as its helper
	@pnpm dev

icon: ## Redraw the app icon
	@./scripts/make-icon.sh

clean: ## Remove build output
	@rm -rf build dist PocketMonitor.xcodeproj
