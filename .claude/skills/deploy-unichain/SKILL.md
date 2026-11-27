---
name: deploy-unichain
description: "Prepare the LOWTIDE Unichain Sepolia deployment and demo, and print the exact commands for Jay to run. Never broadcasts."
disable-model-invocation: true
---

You prepare; Jay broadcasts. Broadcasting is denied to you by `.claude/settings.json`.

1. Confirm the gate is green (`/verify`) and `test/fork/UnichainSepolia.t.sol` passes against `https://sepolia.unichain.org` (chain id 1301).
2. Simulate `script/Deploy.s.sol` without `--broadcast`. Check that the mined address carries exactly the SPEC 11 flags, does not start with `0x91`, and that the script deploys through the CREATE2 deployer with salt and initcode, never `new Hook{salt}`.
3. Simulate `script/CreatePool.s.sol` and `script/Demo.s.sol`. Check every step of `private/PRESENTATION.md` section 4 appears in order and prints its transaction hash.
4. Confirm the official addresses the scripts use, with `cast code <address> --rpc-url https://sepolia.unichain.org` returning nonempty code:
   - PoolManager `0x00b036b58a818b1bc34d502d3fe730db729e62ac`
   - PositionManager `0xf969aee60879c54baaed9f3ed26147db216fd664`
   - StateView `0xc199f1072a74d4e905aba1a84d9a45e2546b6222`
   - PoolSwapTest `0x9140a78c1a137c7ff1c151ec8231272af78a99a4`
   - PoolModifyLiquidityTest `0x5fa728c0a5cfd51bee4b060773f50554c0c8a7ab`
   - Permit2 `0x000000000022D473030F116dDEE9F6B43aC78BA3`
   If any returns empty code, stop and report it.
5. Print, for Jay, exactly:
   ```
   make deploy-sepolia
   forge script script/CreatePool.s.sol --rpc-url unichain_sepolia --broadcast
   make demo-sepolia
   ```
6. After Jay runs them, read `broadcast/` to collect addresses and hashes, run the fork test against the live deployment, and update the README deployment table through `/evidence`.
