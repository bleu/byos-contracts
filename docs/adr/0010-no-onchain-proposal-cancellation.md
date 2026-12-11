# On-chain proposal cancellation through nonce invalidation

Status: accepted

Spec: docs/shared/design-document.md#on-chain-proposal-cancellation
      https://bleu.github.io/byos-docs/design-document#on-chain-proposal-cancellation

## Context

Sub-solvers submit signed proposals to BYOS off-chain. A route may become uneconomic, contain a mistake, or depend on an unsafe venue while its signature remains valid. Off-chain cancellation coordinates withdrawal from BYOS's active set, but relies on the service honouring the request and being available. Sub-solvers also need a cancellation that execution enforces independently of BYOS.

Previously, cancellation was off-chain only to avoid settlement reverts; this decision accepts that risk to provide independently enforceable proposal withdrawal.

## Decision

Adopt on-chain cancellation through individual nonce invalidation, including batches. Reuse the Trampoline's existing nonce mapping and execution guard rather than adding a separate cancellation registry. This provides enforceable withdrawal without changing the signed proposal schema or adding a lookup to every execution. The specification defines authorization, instance scope, idempotency, events, and execution ordering.

Keep off-chain cancellation as the cheaper, coordinated path. On-chain cancellation is available even when BYOS has already committed a proposal to an auction; an off-chain lifecycle state cannot constrain a transaction sent directly to the Trampoline.

### Accept the settlement race

If cancellation lands before a settlement carrying the proposal, the settlement reverts even if its earlier simulation passed. If settlement succeeds first, cancellation cannot undo it. This risk includes deliberate cancellation after winning an auction: collateral and the existing attribution policy mitigate losses but do not prevent disruption. We accept this availability and gas-cost tradeoff in exchange for sub-solver control over outstanding signatures.

Observing cancellation events and rechecking nonce availability reduces avoidable submissions but cannot eliminate the race. Cancellation-induced settlement failures remain subject to the existing attribution policy ([ADR-0004](0004-penalty-schedule-and-attribution.md)); cancellation is not a penalty-free exit from an in-flight commitment, nor permission for BYOS to knowingly submit an invalid proposal.

## Alternatives considered

- **Off-chain cancellation only.** Cheapest and easiest to coordinate, but depends on BYOS honouring requests. Retained as an option rather than the exclusive mechanism.
- **Separate proposal-hash cancellation mapping.** Cancels one exact signed proposal, but adds storage and an execution lookup when nonce uniqueness already gives independently cancellable proposals.
- **Order-level cancellation.** Convenient for withdrawing every route for an order, but a permanent flag also blocks replacements. Clients can instead batch-cancel known proposal nonces; unknown proposals with different nonces remain valid.
- **Minimum valid nonce.** Invalidates a range with one storage update, but introduces ordering requirements incompatible with arbitrary nonces and couples otherwise unrelated proposals.
- **Nonce bitmap.** Packs flags efficiently when clients deliberately allocate nearby nonces, but adds representation complexity and offers little packing benefit for random nonces. The existing mapping is sufficient.
- **Per-order version counter.** Supports withdrawing all earlier proposals and signing replacements, but requires additional state, an execution check, and a signed-schema change.
- **Delayed cancellation.** Adds coordination time without eliminating settlement races unless settlement lifetime is bounded and enforced. Rejected in favour of immediate invalidation with an explicit accepted risk.

## Consequences

- Sub-solvers gain independently enforceable cancellation while retaining off-chain cancellation for routine coordination.
- Execution and cancellation share the same nonce-availability state, keeping the hot path unchanged. Events distinguish explicit cancellation from execution without a second on-chain registry.
- Clients must use distinct nonces for independently cancellable proposals and fresh nonces for replacements. Cancelling a nonce is not an order-wide stop, signing-key revocation, or account-recovery mechanism.
- BYOS service integration must observe canonical cancellation state, exclude unavailable proposals, preserve in-flight outcome tracking, and recover after restarts or reorgs. This contract change does not implement that service integration.
- Cancellation costs a transaction and storage writes for previously available nonces. It does not revoke allowances, undo completed routes, or propagate across instances or fork branches.
- Contracts remain immutable. Existing deployments do not gain cancellation; adoption requires a new deployment generation.
