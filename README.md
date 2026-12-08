# BYOS Contracts

Solidity contracts for the **Bring Your Own Solver (BYOS)** project — a bonded CoW Protocol solver that sources proposed solutions from a permissionless set of external sub-solvers. Source RFP: [Bring Your Own Solver (BYOS)](https://forum.cow.fi/t/rfp-bring-your-own-solver-byos/3469).

## Contracts

| Contract | Status | Description |
|----------|--------|-------------|
| [Escrow](src/contracts/Escrow.sol) | implemented | Per-chain, native-token collateral keyed by sub-solver address. Deposits, capped debits, delayed transfers with recipient acceptance, freeze/unfreeze, and all-or-nothing withdrawal with cooldown. |
| [Trampoline](src/contracts/Trampoline.sol) | implemented | Per-sub-solver execution sandbox: verifies the sub-solver's EIP-712 proposal signature (including the route hash and expiry), runs the signed route in a fund-less context, sweeps its full remaining balance of both trade tokens back to `GPv2Settlement` (native ETH via the `0xeee…` marker), and reverts unless the settlement's buy-token balance grew by at least the signed `buyAmount` floor. Immutable, no admin key. |
| [TrampolineFactory](src/contracts/TrampolineFactory.sol) | implemented | CREATE2 deployer for Trampoline instances (salt = sub-solver address) and the EIP-712 domain anchor for proposal signatures. `ensureDeployed` is idempotent and permissionless. |

## Architecture

Sub-solvers submit EIP-712-signed routing proposals to BYOS, collateralized by their escrow balance. BYOS retains exclusive control over on-chain settlement. The Escrow contract is the only sub-solver capital BYOS touches — trade capital flows atomically through `GPv2Settlement`.

Domain language and the architecture map live in [`CONTEXT.md`](CONTEXT.md). The normative BYOS specification and CoW protocol background are in [`docs/shared/`](docs/shared/) (a Git submodule).

See [`docs/adr/`](docs/adr/) for architecture decision records:
- [ADR-0001](docs/adr/0001-trampoline-topology.md) — Trampoline topology (one instance per sub-solver)
- [ADR-0002](docs/adr/0002-escrow-contract.md) — Escrow contract design
- [ADR-0003](docs/adr/0003-trampoline-deployment-settlement-integration.md) — Trampoline deployment & settlement integration
- [ADR-0004](docs/adr/0004-penalty-schedule-and-attribution.md) — Penalty schedule & attribution
- [ADR-0005](docs/adr/0005-trampoline-execution-authority.md) — Trampoline execution authority & proposal signature

## Transfer Escrow collateral

1. The sender calls `requestTransfer(recipient, amount)`. As with a withdrawal request, Escrow sets the sender's `effectiveBalance` to zero immediately and keeps it at zero while the request is pending. The BYOS service must use this value to check eligibility for new proposals. The tokens stay in the sender's `balanceOf` and remain available for debit until acceptance.
2. The recipient checks `transferRequest(sender)` and waits for `transferCooldownPeriod()` to elapse. The recipient calls `acceptTransfer(sender, id)` to receive the exact amount. If the sender's balance is too low, acceptance fails and the request stays open. Escrow blocks requests and acceptance during pause and if either account is frozen or has a pending withdrawal.
3. The sender can call `cancelTransfer(id)` at any time before acceptance. Requesting a withdrawal also cancels any outgoing transfer. ERC-20 `transfer` and `transferFrom` cannot move Escrow tokens.

**Before accepting collateral:** BYOS can debit the collateral you receive for penalties the sender incurred before the transfer. BYOS service policy caps this exposure at the collateral it traces to you. The contract does not enforce that cap or assign liability. Escrow tokens are intended for collateral migration, including key rotation, and do not support standard ERC-20 trading.

## Development

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### Build

```bash
forge build
```

### Test

```bash
forge test
```

The fork suite (`test/fork/`) drives a real `GPv2Settlement.settle()` on mainnet state.
It uses a public RPC endpoint by default; set `MAINNET_RPC_URL` to use your own, or set
it to an empty string to skip the suite (e.g. offline):

```bash
forge test --match-path 'test/fork/*'          # public endpoint
MAINNET_RPC_URL=<url> forge test               # custom endpoint
MAINNET_RPC_URL= forge test                    # skip fork tests
```

### Deploy

See [`docs/deploy.md`](docs/deploy.md) for the full deployment guide, including environment variables, verification, and on-chain setup.

## License

LGPL-3.0-or-later
