# ERC20 escrow token

Status: accepted

Spec: [Withdrawal and freeze](https://bleu.github.io/byos-docs/design-document#withdrawal-and-freeze)

> Extends [ADR-0002](0002-escrow-contract.md). Its decisions remain in effect unless this ADR changes them.

## Context

Collateral transfers let sub-solvers rotate keys without withdrawing and depositing again. Immediate transfers could move collateral before the operator had time to debit it.

## Decision

### Collateral and transfers

Escrow tokens are minted 1:1 with deposited ETH and burned on withdrawal or debit. For ETH held through normal operations, `totalSupply() + accumulatedDebits == address(this).balance`.

A transfer request leaves the collateral available for debit at the sender's address. The separate transfer cooldown gives the operator time to collect. After that delay, anyone can execute the request. Execution moves the full requested amount to the named recipient and deploys their Trampoline if needed. See the [transfer instructions](../../README.md#transfer-escrow-collateral).

Standard ERC20 transfers and approvals revert. Escrow tokens are collateral receipts and do not support trading.

### Pause and freeze

Pause, a freeze on either account, or a pending withdrawal on either account blocks transfer requests and execution. Pause and freeze also block withdrawal execution. Deposits and operator debits stay available during a pause or freeze.

### Recipient exposure

If a [debit reports a shortfall](0012-capped-debits-and-shortfall-events.md), BYOS traces completed transfers for collateral it can collect. For penalties the sender incurred before the transfer, BYOS can collect from each recipient only up to the collateral traced to that recipient. BYOS absorbs any remaining shortfall. The BYOS service enforces this cap. Escrow does not track transfer history or assign liability.

## Alternatives considered

- Requiring the recipient to accept adds a transaction they must send. Recipients already trust BYOS to limit their exposure to the collateral traced to them.
- A full-balance migration call would prevent partial transfers.
- Queuing a request through `transfer` or `transferFrom` would report success before any collateral moved.
- On-chain tracing would add state for transfers that can pass through several accounts. BYOS already decides which accounts to debit.
- OpenZeppelin `ERC20Pausable` would also block mints and burns, which must remain available during a pause.

## Consequences

- The BYOS service must use `effectiveBalance` for proposal eligibility. A pending outgoing transfer sets it to zero without changing the amount available for debit.
- The default admin can change the transfer cooldown. A shorter cooldown can make an existing request ready for execution immediately.
