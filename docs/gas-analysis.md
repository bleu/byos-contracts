# Trampoline gas overhead analysis

The benchmark compares direct GPv2Settlement execution with the same Uniswap V2
route executed through a sub-solver's Trampoline. Routes send output to settlement;
unconsumed sell tokens remain reclaimable by the sub-solver.

## Results

Measured on Ethereum mainnet block **26,608,385**, with Solidity 0.8.30,
optimizer enabled at 1,000,000 runs, Cancun EVM, and Foundry 1.4.4.
Both revisions use the same fork block and benchmark harness. The baseline is
contracts commit `878e501`; the telemetry revision is `0c93171`.

| Scenario | Direct | Trampoline before telemetry | Trampoline with `gasUsed` | Telemetry increase | Total Trampoline overhead |
|---|---:|---:|---:|---:|---:|
| Sell 1 WETH for USDC | 199,920 | 284,426 | 284,697 | +271 | +84,777 (42.4%) |
| Sell 5,000 USDC for native ETH | 191,117 | 276,192 | 276,463 | +271 | +85,346 (44.7%) |
| Buy exactly 1 WETH with USDC | 196,517 | 281,613 | 281,884 | +271 | +85,367 (43.4%) |

Adding one non-indexed uint256 to `Executed` increases these measured paths by
**271 gas**, about **0.10%** of Trampoline-routed settlement execution. The existing
execute-body measurement is reused; there is no additional signature verification
or storage write. These numbers measure event telemetry, not a gas-capped executor.

The total Trampoline overhead includes signature verification, submitter access
control, nonce storage, the output-floor check, extra token transfers, and encoding
and call overhead. These results replace the earlier measurements; the previous
per-operation estimates are not a trace-derived breakdown of this revision.

## Reproduction and measurement scope

```sh
BENCHMARK_BLOCK=26608385 MAINNET_RPC_URL=https://ethereum-rpc.publicnode.com \
  forge test --match-contract GasBenchmark -vv
# Routine tests use latest state unless BENCHMARK_BLOCK is set.
forge test --match-contract GasBenchmark -vv
```

The harness is `test/fork/GasBenchmark.t.sol`. It restores chain state between
the direct and Trampoline paths and seeds standing router allowances on the
Trampoline to match the settlement's existing allowances. Buy-order residue stays
on the instance; claiming it later is outside this measurement. An RPC supporting
the pinned historical state is required once that block leaves the recent-state window.

Gas snapshots wrap the benchmark helpers, including encoding and signing setup,
and the `settle` call. They are execution comparisons, not transaction receipts:
they exclude transaction intrinsic/calldata charges and transaction-level refunds.
They are also distinct from `Executed.gasUsed`, which measures only the execute
body through the output-floor check. Fork state, compiler settings, route payload,
and first-use storage affect absolute costs. No separate executor overhead was
benchmarked here.
