# LOWTIDE task runner. Every target is something CI or a phase gate runs; nothing here broadcasts
# except the two `*-sepolia` targets, which a human runs.

SHELL := /bin/bash
export PATH := $(HOME)/.foundry/bin:$(HOME)/.local/bin:$(PATH)
.DEFAULT_GOAL := help

HALMOS_VERSION ?= 0.3.3
# forge --mutate takes files, not directories.
SRC_MUTATE ?= $(wildcard src/libraries/*.sol) src/LowtideHook.sol
# Parallel mutant builds. Each one is a via-IR build of the whole test project: with every core, and then with 2, a
# CI runner ran out of memory and was shut down (exit 143), so builds run one at a time and CI splits the files.
MUTATION_JOBS ?= 1
# Deployable contracts whose sizes the build checks against EIP-170 and EIP-3860.
SRC_SIZES ?= $(wildcard src/*.sol src/*/*.sol)
# The testnet deployer's public address. Forge deploys the hook's linked libraries before the script's broadcast
# starts, so it must be told the sender; the key itself is read from PRIVATE_KEY in .env at broadcast time.
DEPLOYER ?= 0x8efCCd76b373914eF30411E1b95b88800e328D48
# Which demo step `make demo-sepolia` runs.
DEMO_STEP ?= 1
# Where `make mutate` writes its report; CI names one per mutated file.
MUTATION_REPORT ?= reports/mutation.json

.PHONY: help bootstrap build fmt test test-fast ci invariant diff halmos halmos-deferred halmos-ledger halmos-all echidna medusa \
        fuzz-all recon mutate coverage gas gas-check static report gate deploy-sepolia create-pool-sepolia demo-sepolia sepolia-all backtest

help: ## List targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-16s %s\n", $$1, $$2}'

bootstrap: ## Install pinned dependencies and tools
	forge install
	uv tool install halmos==$(HALMOS_VERSION) || pip install --user halmos==$(HALMOS_VERSION)
	@echo "Install echidna 2.3.3 and medusa 1.5.1 from their GitHub releases; see docs/TESTING.md"

build: ## Compile with sizes
	# Sizes only for deployable contracts: CryticTester deploys the handlers, so its initcode exceeds EIP-3860 by design.
	forge build --sizes $(SRC_SIZES)

fmt: ## Format and check
	forge fmt && forge fmt --check

test: ## Default suite: unit, fuzz, short invariants (differential, fork and Chimera suites have their own targets)
	forge test --no-match-path 'test/{diff,fork,recon}/**'

recon: ## The Chimera properties as Foundry invariants (CryticToFoundry), the third engine beside Echidna and Medusa
	forge test --match-contract CryticToFoundry

test-fast: ## Unit and fuzz only (used by the Stop hook)
	forge test --no-match-path 'test/{invariant,recon,diff,fork}/**'

ci: ## CI-depth fuzz and invariants
	FOUNDRY_PROFILE=ci forge test --no-match-path 'test/{diff,fork}/**'

invariant: ## Foundry handler invariants only
	forge test --match-path 'test/invariant/**' -vv

diff: ## Differential tests against reference/ (ffi profile)
	FOUNDRY_PROFILE=diff forge test --match-path 'test/diff/**' -vv

halmos: ## Symbolic checks on pure libraries that close within a minute (BandSymbolic, RateSymbolic)
	halmos --match-contract '^(Band|Rate)Symbolic$$' --function check_ --loop 4 --solver-timeout-assertion 60000

halmos-deferred: ## One deferred check from DeferredSymbolic: make halmos-deferred CHECK=check_R02_rateMonotone
	halmos --match-contract DeferredSymbolic --function $(CHECK) --loop 4

halmos-ledger: ## Symbolic invariants on the ledger model (D-01); they time out, so CI does not gate on them
	halmos --match-contract LedgerModel --function invariant_ --invariant-depth 2 --solver-timeout-assertion 300000

halmos-all: halmos ## The gating symbolic checks; CI runs LedgerModel and each deferred check in its own job

echidna: ## Chimera properties on Echidna
	echidna . --contract CryticTester --config echidna.yaml

medusa: ## Chimera properties on Medusa
	medusa fuzz

fuzz-all: invariant recon echidna medusa ## Every stateful engine on the same properties

mutate: ## Native mutation testing against the unit and fuzz suites; writes $(MUTATION_REPORT)
	mkdir -p reports
	FOUNDRY_PROFILE=mutation forge test --no-match-path 'test/{diff,fork,recon,invariant,gas,symbolic}/**' --mutate $(SRC_MUTATE) --mutation-jobs $(MUTATION_JOBS) --json > $(MUTATION_REPORT)

coverage: ## Line and branch coverage
	forge coverage --report lcov --report summary

gas: ## Write gas snapshots
	forge snapshot --match-path 'test/gas/**'

gas-check: ## Fail on gas regressions
	forge snapshot --match-path 'test/gas/**' --check

static: ## Slither (Aderyn was retired upstream, ADR-017)
	slither . --config-file slither.config.json

report: ## Regenerate docs/summary.json and the report tables in README.md and docs/DEEP_DIVE.md
	python3 -I reference/tools/make_report.py

gate: build test-fast ## The fast gate the Stop hook runs

deploy-sepolia: ## HUMAN ONLY: deploy to Unichain Sepolia
	forge script script/Deploy.s.sol --rpc-url unichain_sepolia --sender $(DEPLOYER) --broadcast --verify

create-pool-sepolia: ## HUMAN ONLY: demo tokens, demo router, demo pool and incentive program, after deploy-sepolia
	forge script script/CreatePool.s.sol --rpc-url unichain_sepolia --sender $(DEPLOYER) --broadcast --verify

sepolia-all: ## Deploy, create the pool and run all six demo steps on Unichain Sepolia, waiting where the demo waits
	script/demo-all.sh

demo-sepolia: ## HUMAN ONLY: one demo step on Unichain Sepolia: make demo-sepolia DEMO_STEP=1 (1 to 6, in order)
	# Forge estimates each transaction against the latest block, already opened; on chain each lands in a new block and
	# pays for the hook's open too, so the estimate is raised 5x. Testnet gas makes that cost nothing.
	DEMO_STEP=$(DEMO_STEP) forge script script/Demo.s.sol --rpc-url unichain_sepolia --sender $(DEPLOYER) --broadcast --slow --gas-estimate-multiplier 500

backtest: ## Corpus replay for the Impact section
	python3 -I reference/backtest/run.py
