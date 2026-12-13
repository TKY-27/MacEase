PROJECT := MacEase.xcodeproj
SCHEME := MacEase
DERIVED_DATA := build/DerivedData
PACKAGE := Packages/MacEaseKit
MEDIA_TOOLS := $(CURDIR)/Vendor/build/media-tools/bin
SOURCES := App AppTests FinderSync Packages Tests
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination 'platform=macOS,arch=arm64' \
	-derivedDataPath $(DERIVED_DATA)

.PHONY: bootstrap deps media-tools toolkit project build install-dev test test-build test-age test-feedback test-media-integration bench-features test-app test-device lint format dmg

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

project:
	for component in media-tools ai-audio macease-age macease-hatchzip; do \
		scripts/sign-bundled-code.sh "$(CURDIR)/Vendor/build/$$component" --sign - || exit; \
	done
	xcodegen generate

build: project
	$(XCODEBUILD) -configuration Debug build
	python3 scripts/verify-signing.py "$(DERIVED_DATA)/Build/Products/Debug/MacEase Dev.app" --configuration Debug

install-dev: build
	scripts/install-dev.sh

test:
	$(MAKE) test-build
	"$(MEDIA_TOOLS)/python3" -I -B scripts/verify-js-isolation.py "$(MEDIA_TOOLS)/qjs"
	$(MAKE) test-age
	MACEASE_MEDIA_TOOLS="$(MEDIA_TOOLS)" swift test --no-parallel --force-resolved-versions --package-path $(PACKAGE) \
		$(if $(DEVICE_RESULTS),--xunit-output "$(DEVICE_RESULTS)/package.xml") \
		$(if $(TEST_EVENTS),--event-stream-output-path "$(TEST_EVENTS)")

test-build:
	python3 scripts/test-build-deps.py
	python3 scripts/test-build-media-tools.py
	"$${MACEASE_AI_BUILD_PYTHON:-python3.11}" scripts/test-build-ai-audio.py
	python3 scripts/test-build-media-sources.py
	scripts/test-install-dev.sh

test-age:
	cd Vendor/AgeBridge && GOTOOLCHAIN=local CGO_ENABLED=0 go test -mod=readonly -count=1 ./...

test-feedback:
	scripts/test-feedback-fixture.sh

test-media-integration:
	scripts/test-media-integration.sh "$(MEDIA_TOOLS)" "$(FIXTURE_URL)" "$(FIXTURES)" $(CAPACITY)

bench-features:
	scripts/bench-features.sh "$(BASELINE)" "$(CANDIDATE)" "$(FIXTURES)" "$(RESULTS)"

test-app: project
	$(XCODEBUILD) -configuration DebugTests test -test-timeouts-enabled YES \
		$(if $(DEVICE_RESULTS),-resultBundlePath "$(DEVICE_RESULTS)/app.xcresult")

# Missing capabilities fail here instead of skipping.
test-device: build
	set -eu; results="$$(mktemp -d)"; trap 'rm -rf "$$results"' EXIT; \
	MACEASE_DEVICE_TESTS=1 $(MAKE) test DEVICE_RESULTS="$$results"; \
	$(MAKE) test-app DEVICE_RESULTS="$$results"; \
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
