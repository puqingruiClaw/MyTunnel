# MyTunnel — top-level developer entry points.
#
# Everything here is a thin wrapper over swift / docker / scripts,
# so the underlying tools remain first-class citizens.

.PHONY: help build test lint format app app-open dmg dmg-open sshd-up sshd-down sshd-logs sshd-smoke sshd-status clean

help:  ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?##' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

build:  ## swift build
	swift build

test:  ## swift test
	swift test --parallel

lint:  ## SwiftLint (strict) + SwiftFormat lint
	swiftlint lint --strict
	swiftformat --lint .

format:  ## SwiftFormat in-place
	swiftformat .

app:  ## Build dist/MyTunnel.app (release + ad-hoc sign)
	./scripts/make-app.sh

app-open:  ## Build dist/MyTunnel.app and launch it
	./scripts/make-app.sh --open

dmg:  ## Build dist/MyTunnel-<version>.dmg for distribution
	./scripts/make-dmg.sh

dmg-open:  ## Build DMG and open it in Finder
	./scripts/make-dmg.sh --open

sshd-up:  ## Start test sshd container stack
	./scripts/test-sshd.sh up

sshd-down:  ## Stop and remove test containers + volumes
	./scripts/test-sshd.sh down

sshd-logs:  ## Follow sshd logs
	./scripts/test-sshd.sh logs

sshd-status:  ## Show compose status
	./scripts/test-sshd.sh status

sshd-smoke:  ## Smoke: ssh into container and expect hello
	./scripts/test-sshd.sh smoke

clean:  ## Remove build artifacts
	rm -rf .build DerivedData dist
