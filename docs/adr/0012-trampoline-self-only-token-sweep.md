# Trampoline self-only token sweep

Status: accepted

Spec: docs/shared/design-document.md#trampoline
      docs/shared/design-document.md#residue

## Context

A venue can deliver a variable ERC20 output to the Trampoline. An ordinary token
transfer requires the sub-solver to encode the amount before signing, even though
execution may produce a different amount. The route needs a way to deliver that
output to settlement without predicting its exact size.

[ADR-0008](0008-residue-disposition.md) preserves reclaimable residue for sub-solvers,
including Private MMs whose working capital must remain available. A mandatory sweep
would undermine that choice. [ADR-0005](0005-trampoline-execution-authority.md) also
requires the sub-solver to authorize the complete route; BYOS cannot append a sweep
after signing.

## Decision

Add an optional `sweepToken(address)` helper that sends the instance's full ERC20
balance to its immutable settlement, gated by `msg.sender == address(this)`.
The sub-solver includes an external self-call in the signed interactions when it
wants a sweep. Ordinary `call` in `execute` supplies the required caller identity.

The helper is `external` so the sub-solver can encode its selector and token argument
in a signed interaction targeting the instance. An `internal` function has no
externally callable selector, so the interaction loop could not invoke it. Keeping
the sweep in the interaction list also makes its execution cost opt-in: `execute`
needs no extra sweep flag or conditional check on routes that do not sweep.

The self-only boundary reuses the existing signed-route authority without adding a
privileged key. Fixing the recipient to settlement keeps the helper focused on route
delivery. Other instances and token callbacks cannot exercise that authority.

Keep the existing settlement balance-delta check as the funding guard: the helper
transfers a balance, while `execute` checks what settlement actually received. Use
SafeERC20 so failed or false-returning transfers revert the route. Limit this helper
to ERC20 tokens; the service's existing wrapped-native delivery and driver unwrap
already handle native-buy orders.

The external API and detailed transfer/event semantics are documented in
[`ITrampoline`](../../src/interfaces/ITrampoline.sol).

## Alternatives considered

- **Internal helper controlled by a sweep parameter on `execute`.** Would require
  changing the execution API and checking the parameter on every execution, adding
  gas cost even for sub-solvers that do not sweep. The existing signed interaction
  list already lets sub-solvers opt in without that extra check.
- **Mandatory sweeping after every route.** Rejected because it removes the
  sub-solver's choice to retain working capital and changes the residue policy.
- **An explicit ERC20 transfer amount.** Remains appropriate for preserving a reserve,
  but cannot deliver a variable full output without knowing its amount when signing.
- **Sub-solver-only sweep.** The interaction caller is the Trampoline, so this gate
  would prevent use inside the signed route. The signature already proves consent.
- **Permissionless sweep with a fixed recipient.** Would let outsiders redirect
  reclaimable residue to settlement without the sub-solver's authorization.
- **Caller-selected recipient.** Adds no value for settlement delivery; arbitrary
  route transfers and the existing claim functions already cover other recipients.

## Consequences

- Signing a sweep authorizes the execution-time full balance, including old residue,
  prefunded inventory, and later deposits. The helper cannot identify this route's
  output separately. Use an explicit transfer when a reserve must remain.
- Claims, other routes, and deposits between simulation and execution can change
  delivery. Below-floor delivery reverts; above-floor delivery below the simulated
  clearing amount retains the existing loose-slippage exposure for BYOS.
- Taxed tokens may deliver less than the sweep event's amount. The settlement's
  actual balance growth remains authoritative; this does not introduce general
  support for taxed or rebasing tokens.
- The helper must be included before signing. The proposal schema and service's
  transfer-in / execute wrapper are unchanged.
- Existing immutable instances cannot acquire the helper. A new deployment generation
  is required; clients must resolve instances through the matching factory and sign
  with its domain. Changed creation bytecode changes CREATE2 address derivation.
- **Existing specification discrepancy:** the pinned shared specification describes
  mandatory trade-token sweeps, contradicting ADR-0008 and the implemented
  reclaimable-residue model. This decision adds an optional helper within that model;
  reconciling the broader policy with the shared specification remains separate work.
