# Signed execution gas budget

Status: accepted; revised to expose measured gas in `Executed`

Spec: docs/shared/design-document.md#signed-execution-gas-budget
      https://bleu.github.io/byos-docs/design-document#signed-execution-gas-budget

## Context

Full-settlement simulation gas includes BYOS orchestration outside the signed route
and cannot serve as an exact execute-body commitment. Sub-solvers need the same
measurement that the contract checks when choosing their signed budget.

## Decision

Keep the gas check after the output-floor check. Emit its existing measurement in
`Executed` so sub-solvers can derive budgets from simulation logs rather than
estimating execute-body consumption from whole-settlement gas or traces. This
reopens the earlier decision to omit telemetry: the three refreshed benchmark
scenarios each add only 271 gas (about 0.10%); see [gas analysis](../gas-analysis.md).
The specification owns the event schema, measurement boundaries and 10% client buffer.

Do not add a separate gas-capped executor or per-call remaining-budget accounting.
Those approaches add call/copy/dispatch or bookkeeping costs on the successful
path, including handling ERC-1271 verification and failure data. We avoid that
recurring overhead and rely on the driver's existing full-settlement simulation,
explicit transaction gas limit and re-simulation policies for transaction-level
exposure. We have not benchmarked a capped executor, so no exact savings are claimed.

The reviewed driver (`cowprotocol-services` checkout `81a02a0dd`) submits with the
minimum of twice the settlement estimate, half the block gas limit and its
configured per-transaction cap. It rejects estimates above the cap and re-simulates
candidates on new blocks. Deployment operators must verify the actual driver's
policy and configuration; this is not an on-chain guarantee of the signed budget.

## Alternatives considered

- Route-loop-only measurement omits signature and validation work.
- Whole-settlement gas includes costs outside the Trampoline and can reflect refunds.
- A separate capped executor can bound failed proposal execution more tightly, but
  adds a call boundary and changes call-context and failure-handling requirements.
- Checking remaining gas around each external call adds bookkeeping to every route
  and must also cover ERC-1271 verification, call overhead and revert-data copying.
- Omitting telemetry saves an event word but forces clients to estimate another scope.

## Consequences

The new event topic/layout requires updated consumers and a legacy ABI for
historical four-field receipts. Existing immutable contracts need a new deployment
generation and regenerated artifacts. The signed proposal tuple/type hash are
unchanged by telemetry; new instance addresses still require fresh signatures.

The check is a success condition, not a hard forwarding cap. A route can spend
above the signed limit before reverting, and out-of-gas can prevent the custom
error. Reverts roll back state but do not refund gas already spent. The driver's
transaction limit bounds the whole transaction, not each signed proposal; this
choice accepts spending above a proposal's budget on a failed attempt. Collateral
and failure-cost policies must account for that exposure. It neither caps escrow
debits nor proves that BYOS supplied enough transaction gas. Penalty policy stays
unchanged. No separate insufficient-supplied-gas error is introduced.
