# ERC20 escrow token

Status: accepted

Spec: [Withdrawal and freeze](https://bleu.github.io/byos-docs/design-document#withdrawal-and-freeze)

> Extends [ADR-0002](0002-escrow-contract.md). The shared specification must be updated before rollout of the delayed transfer and capped debit interface described here.

## Context

[ADR-0002](0002-escrow-contract.md) tracks collateral by sub-solver address. Without transfers, rotating a sub-solver's signing key requires a full withdrawal and deposit, which leaves the sub-solver without usable collateral during the withdrawal cooldown.

Transfers avoid this withdrawal and deposit cycle. Audit finding M1 showed that immediate transfers reduce the time the operator has to debit the sender. A recipient also needs a way to decline collateral that can be debited for earlier penalties.

## Decision

### ERC20 as the balance model

Escrow tokens are minted 1:1 with deposited ETH and burned on withdrawal or debit. `balanceOf` is the source of truth for collateral. A request moves no tokens, so the accounting invariant is unchanged: `totalSupply() + accumulatedDebits == address(this).balance` for ETH held through normal operations.

### Delayed transfers with recipient acceptance

A sender can have one pending transfer. The named recipient accepts the exact request ID after the transfer cooldown. The separate transfer cooldown gives the operator time to debit the sender for existing obligations. The sender's `effectiveBalance` is zero while the request is pending, so BYOS can stop accepting new proposals without changing the balance available for debit. BYOS must continue to track in-flight settlements and penalties.

The sender can cancel or start a withdrawal without the recipient's cooperation. Starting a withdrawal cancels the sender's outgoing transfer. An underfunded request stays open, so the sender can cancel it or add collateral to make it executable again. Pending requests have no expiry. See [the transfer instructions](../../README.md#transfer-escrow-collateral) for the user flow.

### Pause and freeze

Pause, a freeze on either party, or a pending withdrawal on either party blocks transfer requests and acceptance. Pause and freeze do not reset the transfer cooldown. Deposits to frozen accounts remain available. The operator can still debit during a pause, a freeze, or a pending withdrawal. This lets the operator pause movement, trace completed transfers, and freeze affected accounts before unpausing.

### Off-chain transfer-chain debit enforcement

Escrow collects up to the account's available balance. It emits `Debited` with the requested and collected amounts even when it collects zero. If the amounts differ, it also emits `DebitShortfallReported` with the uncollected amount and the same debit reason. A successful receipt alone does not show that BYOS collected the full amount.

If a shortfall remains, BYOS traces completed ERC-20 `Transfer` events. BYOS can debit recipients for penalties the original sender incurred before the transfer, up to the collateral traced to each recipient. BYOS absorbs any unrecovered amount. The trace and recipient cap are enforced by the BYOS service; the contract does not assign liability or enforce limits based on transfer history. Recipient acceptance prevents unsolicited exposure through a transfer.

### Key rotation via transfer

The sub-solver requests a transfer to the new key and uses that key to accept it after the delay. On acceptance, Escrow ensures the recipient's Trampoline is deployed. The sub-solver can rotate without withdrawing native collateral, but must wait before submitting proposals against the transferred collateral.

## Alternatives considered

- **Dedicated full-balance migration.** Rejected because it would not support partial collateral transfers.
- **Queueing via ERC-20 `transfer` or `transferFrom`.** Rejected because a successful ERC-20 call would imply that tokens moved at the time of the call. Both calls revert instead. Allowances cannot move collateral.
- **On-chain provenance tracking.** Rejected because tracing completed transfers can involve several hops, and BYOS is already trusted to apply the debit policy.
- **OpenZeppelin `ERC20Pausable`.** Rejected because its pause also blocks mints and burns. Deposits and operator debits must remain available during a pause.

## Consequences

- Escrow tokens are restricted collateral receipts. Standard ERC-20 trading and allowance-based transfers are not supported.
- The BYOS service must recognize the new `Debited` event and reconcile collections before switching to this Escrow generation.
- The default admin can change the transfer cooldown separately from the withdrawal cooldown. A shorter delay can make an open request ready for acceptance immediately. Set it according to the operator's response time.
- Pause can stop movement globally. The default admin can replace an operator who abuses pause. Renouncing the default admin removes this ability and prevents debit sweeps.
