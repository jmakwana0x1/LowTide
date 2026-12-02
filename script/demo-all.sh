#!/usr/bin/env bash
# Deploys LOWTIDE to Unichain Sepolia and runs the six demo steps, waiting where the demo must wait.
# Run from the repository root with PRIVATE_KEY and ETHERSCAN_API_KEY in .env: `make sepolia-all`.
set -euo pipefail
RPC=https://sepolia.unichain.org
POSM=0xf969Aee60879C54bAAed9F3eD26147Db216Fd664
DEPLOYER=${DEPLOYER:-0x8efCCd76b373914eF30411E1b95b88800e328D48}
AGE_BLOCKS=130 # past minStayBlocks = 128, so LP A and LP B are aged before step 2

make deploy-sepolia
make create-pool-sepolia
make demo-sepolia DEMO_STEP=1

# Step 1 records the position ids from its simulation; confirm they are the deployer's on chain.
for key in tokenIdBase tokenIdA tokenIdB; do
  id=$(python3 -I -c "import json; print(json.load(open('deployments/unichain-sepolia.json'))['$key'])")
  owner=$(cast call "$POSM" "ownerOf(uint256)(address)" "$id" --rpc-url "$RPC")
  if [ "$(echo "$owner" | tr 'A-F' 'a-f')" != "$(echo "$DEPLOYER" | tr 'A-F' 'a-f')" ]; then
    echo "position $key=$id is owned by $owner, not $DEPLOYER: another mint landed first; stop and re-run step 1" >&2
    exit 1
  fi
done
echo "positions confirmed: owned by $DEPLOYER"

start=$(cast block-number --rpc-url "$RPC")
target=$((start + AGE_BLOCKS))
echo "waiting for block $target (about $AGE_BLOCKS seconds) so the positions age past k = 128"
until [ "$(cast block-number --rpc-url "$RPC")" -ge "$target" ]; do sleep 5; done

for step in 2 3 4 5 6; do
  make demo-sepolia DEMO_STEP=$step
done
echo "done: addresses in deployments/unichain-sepolia.json, transactions in broadcast/"
