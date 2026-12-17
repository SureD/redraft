.DEFAULT_GOAL := build

.PHONY: architecture build core-build dsh-install lint monitor project release run test test-ui test-editor test-ideas test-library test-notion test-dsh test-agent agent-resources snapshots web-editor test-resources

dsh-install:
	npm install --prefix "$(HOME)/Library/Application Support/Redraft/DSH" --no-audit --no-fund --omit=dev --save-exact @deepseek-ai/dsh@0.2.2-rc.5

WebEditor/node_modules/.redraft-installed: WebEditor/package-lock.json WebEditor/package.json
	npm --prefix WebEditor ci --ignore-scripts --no-audit --no-fund
	touch $@

web-editor: WebEditor/node_modules/.redraft-installed
	npm --prefix WebEditor run build

test-resources: web-editor
	mkdir -p .build/ui-tests
	ln -sfn "$(CURDIR)/WebEditor/dist" .build/ui-tests/dist

UI_SOURCES := $(shell find App -name '*.swift' ! -path 'App/RedraftApp.swift' | sort)
SWIFT_FLAGS ?=
CORE_BUILD_DIR = $(shell swift build --package-path Packages/RedraftCore $(SWIFT_FLAGS) --show-bin-path 2>/dev/null)
AGENT_BUILD_DIR = $(shell swift build --package-path Packages/PersonalAgentKit $(SWIFT_FLAGS) --show-bin-path 2>/dev/null)
AGENT_MODULE_DIR = $(if $(wildcard $(AGENT_BUILD_DIR)/Modules),$(AGENT_BUILD_DIR)/Modules,$(AGENT_BUILD_DIR))
AGENT_OBJECTS = $(if $(wildcard $(AGENT_BUILD_DIR)/libPersonalAgentKit.a),$(AGENT_BUILD_DIR)/libPersonalAgentKit.a,$(wildcard $(AGENT_BUILD_DIR)/PersonalAgentKit.build/*.o))
CORE_MODULE_DIR = $(if $(wildcard $(CORE_BUILD_DIR)/Modules),$(CORE_BUILD_DIR)/Modules,$(CORE_BUILD_DIR))
CORE_OBJECTS = $(if $(wildcard $(CORE_BUILD_DIR)/libRedraftCore.a),$(CORE_BUILD_DIR)/libRedraftCore.a,$(wildcard $(CORE_BUILD_DIR)/RedraftCore.build/*.o))
UI_TEST_FLAGS = -target $(shell uname -m)-apple-macosx26.0 -module-cache-path .build/ui-tests/ModuleCache \
	-swift-version 6 -parse-as-library -I $(CORE_MODULE_DIR) -I $(AGENT_MODULE_DIR)

core-build:
	swift build --package-path Packages/PersonalAgentKit $(SWIFT_FLAGS)
	swift build --package-path Packages/RedraftCore $(SWIFT_FLAGS)

DEBUG_APP := .build/Build/Products/Debug/Redraft.app

build: project
	xcodebuild -project Redraft.xcodeproj -scheme Redraft -configuration Debug \
		-destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath .build build
	@if [ "$(DEBUG_APP)/Contents/Resources/AppIcon.icns" -nt "$(DEBUG_APP)" ]; then touch "$(DEBUG_APP)"; fi

project: web-editor
	xcodegen generate

run: build
	open "$(DEBUG_APP)"

release:
	./scripts/build-release.sh

test:
	swift test --package-path Packages/PersonalAgentKit $(SWIFT_FLAGS)
	swift test --package-path Packages/RedraftCore $(SWIFT_FLAGS)

test-ui: core-build
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/TestSupport.swift Tests/WorkspaceStateTests.swift \
		-o .build/ui-tests/WorkspaceStateTests
	.build/ui-tests/WorkspaceStateTests

snapshots: core-build test-resources
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/TestSupport.swift Tests/NativeUISnapshots.swift \
		-o .build/ui-tests/NativeUISnapshots
	.build/ui-tests/NativeUISnapshots

test-editor: core-build test-resources
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/TestSupport.swift Tests/EditorInteractionTests.swift \
		-o .build/ui-tests/EditorInteractionTests
	.build/ui-tests/EditorInteractionTests

test-library: core-build
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/LibraryPersistenceTests.swift -o .build/ui-tests/LibraryPersistenceTests
	.build/ui-tests/LibraryPersistenceTests

test-ideas:
	mkdir -p .build/ui-tests
	swiftc -swift-version 6 -parse-as-library App/Ideas/IdeaStore.swift \
		Tests/IdeaStoreTests.swift -o .build/ui-tests/IdeaStoreTests
	.build/ui-tests/IdeaStoreTests

test-notion: core-build
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/NotionPublishingTests.swift -o .build/ui-tests/NotionPublishingTests
	.build/ui-tests/NotionPublishingTests

agent-resources: App/Agent/DSHBridge.mjs
	mkdir -p .build/ui-tests
	cp $< .build/ui-tests/DSHBridge.mjs

test-dsh: core-build agent-resources
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) $(UI_SOURCES) $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/DSHInstallationTests.swift Tests/DSHModelSelectionTests.swift \
		Tests/DSHRuntimeTests.swift -o .build/ui-tests/DSHRuntimeTests
	.build/ui-tests/DSHRuntimeTests
	node --test Tests/DSHModels.test.mjs

test-agent: core-build
	mkdir -p .build/ui-tests
	swiftc $(UI_TEST_FLAGS) App/Agent/AgentRuntime.swift App/Agent/WritingEnvironment.swift \
		App/Agent/PersonalAgentProfileStore.swift App/Agent/AllusionSearch.swift \
		App/Agent/ManuscriptRevision.swift $(CORE_OBJECTS) $(AGENT_OBJECTS) \
		Tests/WritingEnvironmentTests.swift -o .build/ui-tests/WritingEnvironmentTests
	.build/ui-tests/WritingEnvironmentTests

lint:
	xcrun swift-format lint --strict --recursive App Packages/RedraftCore/Package.swift \
		Packages/RedraftCore/Sources Packages/RedraftCore/Tests Packages/PersonalAgentKit/Package.swift \
		Packages/PersonalAgentKit/Sources Packages/PersonalAgentKit/Tests Tests

architecture:
	python3 scripts/update_architecture.py

monitor:
	python3 scripts/agent_monitor.py serve
