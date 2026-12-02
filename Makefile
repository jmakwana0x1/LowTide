# LOWTIDE task runner. Every target is something CI or a phase gate runs; nothing here broadcasts
# except the two `*-sepolia` targets, which a human runs.

SHELL := /bin/bash
export PATH := $(HOME)/.foundry/bin:$(HOME)/.local/bin:$(PATH)
.DEFAULT_GOAL := help

HALMOS_VERSION ?= 0.3.3
# forge --mutate takes files, not directories.
SRC_MUTATE ?= $(wildcard src/libraries/*.sol) src/LowtideHook.sol
# Parallel mutant builds; 0 uses every core. On a 4 GB machine parallel via-IR builds run out of memory, so set 1.
MUTATION_JOBS ?= 0

.PHONY: help bootstrap build fmt test test-fast ci invariant diff halmos halmos-ledger halmos-all echidna medusa \
        fuzz-all mutate coverage gas gas-check static report gate deploy-sepolia demo-sepolia backtest

help: ## List targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-16s %s\n", $$1, $$2}'

bootstrap: ## Install pinned dependencies and tools
	forge install
	uv tool install halmos==$(HALMOS_VERSION) || pip install --user halmos==$(HALMOS_VERSION)
	@echo "Install echidna 2.3.3 and medusa 1.5.1 from their GitHub releases; see docs/TESTING.md"

build: ## Compile with sizes
	forge build --sizes

fmt: ## Format and check
	forge fmt && forge fmt --check

test: ## Default suite: unit, fuzz, short invariants (differential and fork suites need their own profiles)
	forge test --no-match-path 'test/{diff,fork}/**'

test-fast: ## Unit and fuzz only (used by the Stop hook)
	forge test --no-match-path 'test/{invariant,recon,diff,fork}/**'

ci: ## CI-depth fuzz and invariants
	FOUNDRY_PROFILE=ci forge test --no-match-path 'test/{diff,fork}/**'

invariant: ## Foundry handler invariants only
	forge test --match-path 'test/invariant/**' -vv

diff: ## Differential tests against reference/ (ffi profile)
	FOUNDRY_PROFILE=diff forge test --match-path 'test/diff/**' -vv

halmos: ## Symbolic checks on pure libraries (CI runs this until P6)
	halmos --match-contract Symbolic --function check_ --loop 4 --solver-timeout-assertion 60000

halmos-ledger: ## Symbolic invariants on the ledger model (lands in P6)
	halmos --match-contract LedgerModel --function invariant_ --invariant-depth 2

halmos-all: halmos halmos-ledger ## Every symbolic check (CI switches to this in P6)

echidna: ## Chimera properties on Echidna
	echidna . --contract CryticTester --config echidna.yaml

medusa: ## Chimera properties on Medusa
	medusa fuzz

fuzz-all: invariant echidna medusa ## Every stateful engine on the same properties

mutate: ## Native mutation testing under the shallow-invariant profile; writes reports/mutation.json
	mkdir -p reports
	FOUNDRY_PROFILE=mutation forge test --no-match-path 'test/{diff,fork}/**' --mutate $(SRC_MUTATE) --mutation-jobs $(MUTATION_JOBS) --json > reports/mutation.json

coverage: ## Line and branch coverage
	forge coverage --report lcov --report summary

gas: ## Write gas snapshots
	forge snapshot --match-path 'test/gas/**'

gas-check: ## Fail on gas regressions
	forge snapshot --match-path 'test/gas/**' --check

static: ## Slither (Aderyn was retired upstream, ADR-017)
	slither . --config-file slither.config.json

report: ## Regenerate docs/summary.json and README report tables
	python3 -I reference/tools/make_report.py

gate: build test-fast ## The fast gate the Stop hook runs

deploy-sepolia: ## HUMAN ONLY: deploy to Unichain Sepolia
	forge script script/Deploy.s.sol --rpc-url unichain_sepolia --broadcast --verify

demo-sepolia: ## HUMAN ONLY: run the six demo steps on Unichain Sepolia
	forge script script/Demo.s.sol --rpc-url unichain_sepolia --broadcast

backtest: ## Corpus replay for the Impact section
	python3 -I reference/backtest/run.py
