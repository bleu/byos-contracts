# Signed execution gas budget

Status: accepted; revised to expose measured gas in `Executed`

Spec: docs/shared/design-document.md#signed-execution-gas-budget
      https://bleu.github.io/byos-docs/design-document#signed-execution-gas-budget

## Context

Full-settlement simulation gas includes BYOS work outside the signed route. It
cannot be the execute-body budget. Sub-solvers must know the value that the
contract checks to set their budget. The driver sets a gas limit for each
settlement transaction.

## Decision

Check the gas after the output-floor check. Emit the measured value as `gasUsed`
in `Executed`. Sub-solvers read it from simulation logs to set their budget.

This replaces the earlier decision to not emit the value. The cost is 271 gas
(approximately 0.10%) for each execution. See [gas analysis](../gas-analysis.md).

## Alternatives considered

- Measure only the route loop. This does not include signature and validation gas.
- Measure the full settlement. This includes gas outside the Trampoline and refunds.
- Use a separate executor with a gas cap. This gives a tighter limit on failed
  routes, but adds a call to every execution and changes the call context.
- Check the remaining gas around each call. This adds work to every route,
  including ERC-1271 verification.
- Do not emit `gasUsed`. This saves one event word, but clients must estimate the
  value.

## Consequences

The `Executed` event has a new layout. Update all consumers. Use the legacy ABI
to decode historical four-field events. Existing immutable contracts need a new
deployment generation.

The gas check is a success condition, not a gas cap. A failed route can use more
gas than its budget before it reverts. The transaction still spends that gas. Collateral
and penalty policy must include this risk. The penalty policy does not change.
