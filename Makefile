PROJECT := MacEase.xcodeproj
SCHEME := MacEase
DERIVED_DATA := build/DerivedData
PACKAGE := Packages/MacEaseKit
MEDIA_TOOLS := $(CURDIR)/Vendor/build/media-tools/bin
DOWNLOAD_TIMING := MediaDownloadTests/(healthyDownloadStagesFinish|stoppedDownloadStageTimesOut)
PACKAGE_GOALS := $(filter test test-quick test-download-timing,$(MAKECMDGOALS))
DEVICE_CHECKS = $(MAKE) -j1 build test test-app
SOURCES := App AppTests FinderSync Packages Tests
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination 'platform=macOS,arch=arm64' \
	-derivedDataPath $(DERIVED_DATA)

.PHONY: bootstrap deps media-tools toolkit project build install-dev test test-quick test-download-timing test-build test-age test-js-isolation test-feedback test-media-integration bench-features test-app test-device lint format dmg

bootstrap:
	brew list xcodegen cmake meson ninja pkg-config >/dev/null 2>&1 || brew install xcodegen cmake meson ninja pkg-config
	command -v cargo >/dev/null 2>&1 || brew install rust
	command -v go >/dev/null 2>&1 || brew install go
	command -v python3.11 >/dev/null 2>&1 || brew install python@3.11
	scripts/build-media-tools.sh
	$(MAKE) toolkit
	scripts/build-deps.sh
	xcodegen generate

deps:
	scripts/build-media-tools.sh
	scripts/build-deps.sh

media-tools:
	scripts/build-media-tools.sh

toolkit:
	scripts/build-age.sh
	scripts/build-ai-audio.sh
	scripts/build-upscaler.sh

install-dev: build
	scripts/install-dev.sh

test-quick test-download-timing: test
test-feedback: test-app

# Device acceptance already covers these goals.
ifneq ($(filter test-device,$(MAKECMDGOALS)),)
project build test test-build test-age test-js-isolation test-app: test-device
else
project:
	for component in media-tools ai-audio macease-age macease-hatchzip swiftoffice; do \
		scripts/sign-bundled-code.sh "$(CURDIR)/Vendor/build/$$component" --sign - || exit; \
	done
	xcodegen generate

build: project
	$(XCODEBUILD) -configuration Debug build
	python3 scripts/verify-signing.py "$(DERIVED_DATA)/Build/Products/Debug/MacEase Dev.app" --configuration Debug

ifeq ($(PACKAGE_GOALS),test-download-timing)
test:
	MACEASE_MEDIA_TOOLS="$(MEDIA_TOOLS)" swift test --no-parallel --force-resolved-versions --package-path $(PACKAGE) \
		--filter '$(DOWNLOAD_TIMING)'
else
ifeq ($(PACKAGE_GOALS),test-quick)
test: TIMING_EXCLUSION := --skip '$(DOWNLOAD_TIMING)'
endif
test: test-build test-age test-js-isolation
	MACEASE_MEDIA_TOOLS="$(MEDIA_TOOLS)" swift test --no-parallel --force-resolved-versions --package-path $(PACKAGE) \
		$(TIMING_EXCLUSION) \
		$(if $(DEVICE_RESULTS),--xunit-output "$(DEVICE_RESULTS)/package.xml") \
		$(if $(TEST_EVENTS),--event-stream-output-path "$(TEST_EVENTS)")
endif

ifeq ($(filter test-app test-feedback,$(MAKECMDGOALS)),test-feedback)
test-app: HOST_SELECTION := -only-testing:MacEaseAppTests/FeedbackSettingsTests
endif
test-app: project
	python3 scripts/prepare-test-metal-cache.py
	$(XCODEBUILD) -configuration DebugTests test -test-timeouts-enabled YES \
		$(HOST_SELECTION) \
		$(if $(DEVICE_RESULTS),-resultBundlePath "$(DEVICE_RESULTS)/app.xcresult")

test-build:
	python3 scripts/test-prepare-test-metal-cache.py
	python3 scripts/test-build-deps.py
	python3 scripts/test-build-media-tools.py
	"$${MACEASE_AI_BUILD_PYTHON:-python3.11}" scripts/test-build-ai-audio.py
	python3 scripts/test-build-media-sources.py
	scripts/test-install-dev.sh

test-age:
	cd Vendor/AgeBridge && GOTOOLCHAIN=local CGO_ENABLED=0 go test -mod=readonly -count=1 ./...

test-js-isolation:
	"$(MEDIA_TOOLS)/python3" -I -B scripts/verify-js-isolation.py "$(MEDIA_TOOLS)/qjs"
endif

test-media-integration:
	scripts/test-media-integration.sh "$(MEDIA_TOOLS)" "$(FIXTURE_URL)" "$(FIXTURES)" $(CAPACITY)

bench-features:
	scripts/bench-features.sh "$(BASELINE)" "$(CANDIDATE)" "$(FIXTURES)" "$(RESULTS)"

# Missing capabilities fail here instead of skipping.
test-device:
	set -eu; results="$$(mktemp -d)"; trap 'rm -rf "$$results"' EXIT; \
	MACEASE_DEVICE_TESTS=1 $(DEVICE_CHECKS) DEVICE_RESULTS="$$results"; \
	xcrun xcresulttool get test-results summary --path "$$results/app.xcresult" > "$$results/app.json"; \
	python3 scripts/check-device-results.py "$$results"

lint:
	swift format lint --strict --recursive $(SOURCES)
	python3 scripts/check-comments.py $(SOURCES)
	scripts/check-finder.sh

format:
	swift format format --in-place --recursive $(SOURCES)

dmg:
	scripts/make-dmg.sh
