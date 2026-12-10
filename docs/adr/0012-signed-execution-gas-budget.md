# Signed execution gas budget

Status: accepted

Spec: docs/shared/design-document.md#signed-execution-gas-budget
      https://bleu.github.io/byos-docs/design-document#signed-execution-gas-budget

## Context

A sub-solver currently commits to route and amounts but no execution gas budget.
Full-settlement simulation gas includes BYOS orchestration outside the signed route
and cannot serve as a contract-level commitment.

## Decision

Sign an execute-body budget and reject successful routes exceeding it. Measure the
whole body through the output-floor check so signature verification, nonce storage
and balance reads have one explicit scope. Keep gas telemetry out of `Executed`
to avoid extra event cost on every successful execution; the signed limit is already
in calldata, and over-budget reverts report the measured usage. This revises the
initial decision to emit both values. The specification defines the wire schema,
boundaries and rollout semantics.

## Alternatives considered

- Route-loop-only measurement omits variable signature and validation work.
- Full-settlement measurement cannot be enforced from inside execute.
- A separate gas-capped executor adds another call boundary and changes call context
  or error handling; reserve that design for a hard forwarding-budget requirement.

## Consequences

The proposal tuple and type hash change; the `Executed` event signature is preserved.
Immutable deployments require a new Escrow/factory/Trampoline generation, regenerated artifacts and fresh
signatures. The factory address separates domains without a version bump.

The check is a success condition, not a stop at the budget. A route can exceed the
limit before the check, and out-of-gas can prevent the custom error. It neither caps
escrow debits nor proves BYOS supplied enough transaction gas. Penalty policy is
unchanged. Exact gas varies with state and account/slot warmth; clients need headroom.
