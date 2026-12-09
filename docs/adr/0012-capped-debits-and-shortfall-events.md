# Capped debits and shortfall events

Status: accepted

Spec: docs/shared/design-document.md#withdrawal-and-freeze
      https://bleu.github.io/byos-docs/design-document#withdrawal-and-freeze

## Context

The shared penalty policy says BYOS drains available collateral and absorbs an
escrow shortfall, without tracking debt. Rejecting the entire requested debit
when collateral is insufficient prevents that recovery. Reading the balance in
the service and submitting a smaller debit introduces a race with other debits
and collateral movement before inclusion.

## Decision

Cap collection atomically inside the Escrow. Expose both collection and shortfall
in the existing debit event so service accounting can distinguish requested
liability from recovered funds using the transaction receipt. Keep the ledger
minimal: no outstanding-debt storage and no follow-up collection obligation.

Accept empty-balance debits so every authorized attempt can leave receipt-based
evidence of the unrecovered amount. A successful transaction records the outcome
of the attempt, not a guarantee that collateral was collected. Preserve zero-amount
requests, including against empty balances.

## Alternatives considered

- **Cap the amount in the service.** Rejected: a balance read cannot reserve funds
  until the transaction executes.
- **Emit only the collected amount.** Rejected: receipt consumers would need the
  transaction input to discover the unrecovered amount.
- **Revert on an empty balance.** Rejected: hides zero-collection outcomes from
  receipt-based accounting and requires a separate service path for exhausted collateral.
- **Track outstanding debt on-chain.** Rejected: contradicts the shared shortfall
  policy and adds state unrelated to the Escrow's ledger responsibilities.

## Consequences

- The contract guarantees collected amount plus shortfall equals the request;
  service consumers trust that guarantee.
- The debit event signature changes. Consumers must use the matching interface.
- A successful partial or zero collection completes that chargeable event. The service
  records the loss separately instead of charging it again after a top-up.
- Owner withdrawals accumulate only recovered funds; the supply invariant holds.
