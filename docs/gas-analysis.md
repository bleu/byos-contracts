# Trampoline Gas Overhead Analysis

Gas comparison between a Uniswap V2 settlement executed directly by GPv2Settlement vs. routed through the Trampoline sandbox, measured on a mainnet fork with `forge test`.

## Measurement scope

The benchmark reports complete settlement cost. The signed budget instead bounds
pre-refund execute-body consumption from the first snapshot through the output-floor
check. It excludes ABI decoding, the final comparison/event and external settlement
work. `gasLimit` is the signed ceiling for that measurement, not the benchmark total.
Gas usage and the limit are not emitted in `Executed`.
The extra signed word, hashing and budget check change overhead; the historical
numbers below predate gas-budget enforcement and must not size a new deployment.
A fresh mainnet-fork run after removing the gas fields from `Executed` measured
the following with Forge 1.4.4 (2026-12-10):

| Route | Direct settlement | Through Trampoline | Overhead |
|---|---:|---:|---:|
| WETH → USDC sell | 217,020 | 288,929 | 71,909 |
| USDC → native ETH sell | 208,217 | 280,695 | 72,478 |
| USDC → WETH buy | 213,617 | 286,116 | 72,499 |

These are benchmark scenarios, not universal budgets. Fork state and toolchain
changes also affect results; differences from earlier runs do not isolate event
savings. Re-run `test/fork/GasBenchmark.t.sol` for the intended deployment and routes.

## Overview

The Trampoline adds **~89k gas (+44%)** of overhead to a single-order settlement compared to a hypothetical direct execution by Settlement. This is the cost of structural isolation: signature verification, access control, the balance-delta floor check, nonce storage, and the token transfers in and out of the sandbox.

The benchmark settles a 1 ETH WETH-to-USDC sell order against Uniswap V2. Both paths use the same order, clearing prices, and swap route -- the only difference is whether Settlement executes the swap itself or delegates to the Trampoline. The route sends swap output directly to Settlement; any unconsumed sell tokens remain on the instance as the sub-solver's reclaimable residue ([ADR-0008](adr/0008-residue-disposition.md)).

| Path | Gas | Overhead |
|---|---|---|
| Direct (Settlement calls Uniswap) | 199,920 | -- |
| Trampoline (output to Settlement) | 288,702 | +88,782 (+44%) |

## Overhead Breakdown

| Category | Gas | % |
|---|---|---|
| `WETH.transfer(Settlement -> Trampoline)` | ~25,000 | 28% |
| Nonce SSTORE (cold zero→nonzero) | ~20,000 | 23% |
| Settlement calldata/memory overhead | ~18,800 | 21% |
| `balanceOf(Settlement)` before snapshot (cold) | ~9,800 | 11% |
| ABI decoding + memory inside execute | ~5,500 | 6% |
| Nonce SLOAD (cold check) | ~2,100 | 2% |
| EIP-712 hashing + SignatureChecker | ~3,200 | 4% |
| `Escrow.hasRole()` submitter check | ~2,700 | 3% |
| `execute()` CALL opcode (cold address) | ~2,600 | 3% |
| `Executed` event | ~1,500 | 2% |
| `balanceOf(Settlement)` after snapshot (warm) | ~1,300 | 1% |
| Warm/cold storage diff on approve | +4,000 | 5% |
| Warm savings (USDC slot pre-warmed by before-snapshot) | -11,000 | -12% |
| **Total** | **~88,500** | |

The warm savings entry is negative because the delta check's before-snapshot reads Settlement's USDC balance slot (cold, ~9,800), which warms it for the Uniswap pair's subsequent `USDC.transfer` to Settlement. In the direct path, that same transfer hits the slot cold and pays ~11,000 more. The cold read cost is paid once in both paths -- it just shifts between callsites. The net cost of the delta check is effectively just the after-snapshot (~1,300, warm).

### Note on buy orders

The numbers above are for sell orders, where the route consumes all sellToken and sends output directly to Settlement. In buy orders using `swapTokensForExactTokens`, the route leaves unconsumed sellToken on the instance as the sub-solver's reclaimable residue — there is no sweep back to Settlement. The measured buy-order overhead is +89,370 gas (+45%), comparable to sell orders; the sub-solver claims residue separately via `claimToken`/`claimTokens`. A buy order benchmark scenario is included in the test suite.

## Other Optimizations Considered

### Remove on-chain signature verification (-3,200 gas)

The `ecrecover` + EIP-712 hashing exists for non-repudiation: it prevents BYOS from fabricating proposals and blaming sub-solvers for bad routes. The BYOS service already validates the sub-solver's signature before building the settlement, so the on-chain check is redundant for honest operation. Removing it would require sub-solvers to rely on off-chain evidence (signed proposal receipts, submission logs) for disputes instead of on-chain proof.

### Drop `Executed` event (-1,500 gas)

The event emits `orderUidHash`, `delta`, and `floor` on every successful execution. The BYOS service already tracks these values off-chain via simulation and proposal lifecycle. Removing the event loses on-chain observability for third-party monitoring and historical queries.

### Remove delta check (-11,100 gas)

The two `balanceOf(Settlement)` calls (before and after the route) enforce the signed floor. GPv2Settlement itself has no buffer protection -- it pays the user from whatever balance it holds, regardless of source. Without the delta check, a route that under-delivers would silently drain Settlement's existing token buffers. The check is the only on-chain guard against this; removing it would require detecting and penalizing buffer theft after the fact via Track A debits.

## Benchmark

The benchmark script is at `test/fork/GasBenchmark.t.sol`. It compares direct settlement vs. trampoline-routed settlement for sell orders (WETH to USDC, USDC to ETH) and a buy order (USDC to WETH with unconsumed sell-token residue), all against Uniswap V2 on a mainnet fork. `vm.snapshotState` resets chain state between runs. Router approvals are pre-warmed for a fair comparison, since the mainnet Settlement already holds standing `type(uint256).max` approvals.

```
forge test --match-contract GasBenchmark -vv
```
