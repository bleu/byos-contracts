# Trampoline execution authority & proposal signature

Status: accepted

Spec: docs/shared/design-document.md#execution-authority
      https://bleu.github.io/byos-docs/design-document#execution-authority

> Contract-scoped extract of the BYOS proposal-API design. This ADR records what the
> Trampoline verifies on-chain: the execution-authority model, the EIP-712 schema, the
> domain separator, and the nonce semantics. The HTTP API itself (endpoints,
> rate limiting, proposal lifecycle, persistence) lives with the BYOS service.

## Context

Sub-solvers submit proposals `{order_uid, sell_amount, min_buy_amount, quote_buy_amount, interactions, valid_until, nonce, gas_limit, signature}` to the BYOS service. [ADR-0001](0001-trampoline-topology.md) flagged two decisions as coupled to the proposal schema:

- **Execution authority** — whether the Trampoline's `execute` requires a sub-solver EIP-712 signature (signature-gated) or BYOS can call it unilaterally.
- **Proposal payload shape** — raw `interactions` (any-DEX generality; approve-filter is best-effort) vs structured route (BYOS authors every call, can forbid sub-solver approvals; less general).

## Decision

### Execution authority: signature-gated

The Trampoline's `execute` requires an EIP-712 signature from the sub-solver that commits to the route being executed. A reverted settlement self-evidences exactly what the sub-solver authorized — the signed data is in the calldata, recoverable from the tx. This makes Track A escrow debits ([ADR-0004](0004-penalty-schedule-and-attribution.md)) indisputable by any third party, not just BYOS.

Why not BYOS-unilateral:

- Sub-solver signatures ensure BYOS cannot act maliciously. Without on-chain proof of what the sub-solver authorized, BYOS could fabricate faults — substitute different interactions, submit a settlement that reverts, then debit the sub-solver's escrow under Track A. The signature makes each settlement's interactions verifiably consented to by the sub-solver, and any tampering fails on-chain verification.
- The gas cost is a single `ecrecover` (~3k gas) or one `isValidSignature` staticcall per settlement — negligible against DEX swap costs.
- Sub-solvers get an on-chain audit trail for disputes, which matters in a permissionless system with no pre-existing trust relationship.
- Aligns with cow-shed (`cowdao-grants/cow-shed`), which implements the same pattern: a per-user, signature-gated, CREATE2 proxy with revert bubbling.

### Signer type: EOA and EIP-1271 contract signers

`SUB_SOLVER` may be an EOA or a contract implementing EIP-1271 (`isValidSignature`). The Trampoline uses OZ's `SignatureChecker.isValidSignatureNowCalldata`, which selects the verification path by checking `SUB_SOLVER.code.length`:

- **EOA**: OZ ECDSA with high-s malleability rejection. This tightens the prior raw `ecrecover` (which skipped the high-s check), but is harmless — nonce replay protection makes s-malleability moot.
- **Contract**: `staticcall` to `SUB_SOLVER.isValidSignature(digest, signature)`; requires the EIP-1271 magic bytes (`0x1626ba7e`). A reverting `isValidSignature` is treated as an invalid signature (OZ swallows the revert via `staticcall`).

**Non-repudiation caveat for contract signers.** The non-repudiation guarantee (signed data recoverable from calldata) weakens when `SUB_SOLVER` is a mutable contract (e.g. a Gnosis Safe whose owner set can rotate). The signed calldata is still permanently in the transaction, but a sub-solver could change their contract's verification logic after execution, making the on-chain proof disputable off-chain. Immutable or append-only signing contracts preserve the full non-repudiation guarantee. BYOS may require contract sub-solvers to attest their signing contract is non-upgradeable as a gatekeeping condition.

### Submitter gating: `tx.origin` must hold the Escrow's SUBMITTER_ROLE

Once BYOS settles a proposal, its signature and route are public calldata, so while `validUntil` is live any other allow-listed CoW solver could replay or front-run the `execute` in its own settlement — rerunning the signed route outside BYOS's control and muddying Track A attribution. `execute` therefore also requires `tx.origin` to hold the Escrow's grantable `SUBMITTER_ROLE` — granted at deploy time to the solver EOA and, for parallel submission through CoW's `Solver7702Delegate`, each approved auxiliary account.

### Instance-scoped, deployment-time domain

Bind proposal signatures to their executing Trampoline rather than sharing a factory domain. The factory-domain design was replaced after audit finding L1 showed that accounts accepting signatures from the same key could authorize the same digest on different instances; independent nonce mappings do not prevent that cross-instance reuse. Instance separation preserves the sub-solver's choice of execution context without changing the proposal payload.

Freeze the factory's chain ID at deployment and pass that value to each instance. Keeping the CREATE2 constructor inputs independent of subsequent chain-ID changes preserves deterministic addresses even for instances deployed later. Compute the instance separator inside its constructor using its own address, avoiding a circular dependency between CREATE2 address prediction and constructor arguments. Introspection must describe the same frozen domain used by verification.

This deliberately accepts fork replay risk: an unexpired proposal with an unused nonce may execute on both branches if the submitter remains authorized on each. Nonce consumption is local to each branch. A chain-ID change therefore requires an operational decision about which deployment to continue using; it does not itself invalidate outstanding signatures.

The factory exposes domain fields through ERC-5267 but does not expose a domain hash, since it does not verify proposals. Proposal signers and service verification must use the instance domain. Both contract interfaces inherit ERC-5267 so clients can discover the fields without hardcoding the domain; the instance also exposes its frozen hash through `DOMAIN_SEPARATOR()`.

**Specification synchronization:** The instance-domain remediation is specified in [byos-docs PR #38](https://github.com/bleu/byos-docs/pull/38). The `docs/shared` pin currently follows the gas-budget companion [byos-docs PR #37](https://github.com/bleu/byos-docs/pull/37), which still describes factory-scoped proposal domains. That is a known discrepancy with this implementation; refresh the pin after integrating the companion specifications. Proposal signers and service verification must roll out the matching instance-domain changes before operating the new deployment generation.

### Nonces: replay protection and cancellation scope

Keep unordered nonces as both replay protection and cancellation identifiers. Reusing the existing availability mapping lets sub-solvers withdraw proposals without another execution lookup or signed-schema change. Independent proposals and replacements need distinct nonces so cancellation does not unintentionally couple their lifetimes. See [ADR-0010](0010-no-onchain-proposal-cancellation.md) for why the resulting settlement race is accepted and the specification's [cancellation semantics](../shared/design-document.md#on-chain-proposal-cancellation) for the contract surface.

### Proposal payload shape: raw interactions

`Vec<{target, value, calldata}>` — the sub-solver encodes arbitrary calls against any DEX or protocol. The Trampoline executes them as-is.

Restricting to BYOS-known venues (structured routes) would defeat the permissionless any-DEX value proposition. [ADR-0001](0001-trampoline-topology.md) resolved that per-instance isolation is the robust containment layer, and the approve-filter is best-effort defense-in-depth. The sub-solver is fully responsible for the complete route, including required hooks and approvals. BYOS can only accept or reject at gatekeeping, never patch.

The EIP-712 signed struct is `ProposalData`; the specification owns its field order and types. Every route commitment includes the token pair and `gasLimit`, appended after `nonce`. The Solidity `Proposal` omits the derived `interactionsHash`. The gas commitment prevents accepting a successful execution outside the sub-solver's declared budget; [ADR-0013](0013-signed-execution-gas-budget.md) records its measurement boundary. Previously proposals had no signed execution budget.

## Alternatives considered

- **BYOS-unilateral execution (no signature on trampoline).** Simpler (no `ecrecover` / `isValidSignature`), but sub-solvers have zero on-chain proof of consent. BYOS could fabricate faults. Rejected — the trust cost outweighs the small gas saving.
- **No `interactionsHash` in signed struct (sign amounts only).** Follows the CoW order pattern more closely, but opens the fabricated-fault vector (substitute interactions, blame sub-solver for revert). Rejected — the threat model is inverted vs CoW orders.
- **`escrow_account` in signed struct (delegated collateral).** Allows signing with one key, collateral from another. Rejected for v1 — complicates the escrow contract, and signer == escrow key is the cleanest invariant. Delegation is a v2 concern.
- **Storage-free nonce salt.** Initially preferred, then replaced by an unordered nonce mapping (COW-1254): the nonce mapping provides hard replay protection independent of BYOS trust, at the cost of one SSTORE per settlement (~20k gas cold / 5k warm). The submitter gate remains for third-party replay; the nonce check hardens against BYOS-side replay.
- **Executed-digest mapping instead of submitter gating.** Mark each proposal digest on first execution; replays revert. Keyless, but adds an SSTORE per settlement and does not stop a rival solver front-running the original settlement from a public mempool — the gate closes both. Rejected.
- **BYOS co-signature on execute.** A second EIP-712 signature from a BYOS key becomes public calldata itself and is equally replayable unless paired with storage. Rejected — key management without closing the hole.
- **Immutable submitter address (in factory or instances).** Purest no-key posture, but submitter rotation would force redeploying the whole generation, including the Escrow and every sub-solver's collateral cycle. Rejected.
- **Factory-held submitter allowlist.** Equivalent power to the Escrow role, but adds a second admin surface next to the Escrow's existing `AccessControlDefaultAdminRules`. Rejected in favor of one admin surface; the Escrow deploys the factory to avoid the circular constructor dependency.
- **Structured routes instead of raw interactions.** BYOS encodes every low-level call, can forbid sub-solver approvals entirely. Rejected — kills any-DEX generality, requires BYOS to maintain a venue registry, bottlenecks sub-solver innovation.

## Consequences

- **Each Trampoline is its own domain anchor.** Instance-specific domains prevent signatures from being reused across instances accepting the same signing key. A new factory generation produces different instance addresses and therefore different proposal domains. Redeployment does not revoke signatures on old instances, which retain their original domain and Escrow registry. Retiring a generation requires revoking every `SUBMITTER_ROLE` holder on its Escrow; see [the retirement procedure](../deploy.md#retire-a-deployment-generation). Reuse the existing role boundary rather than adding a separate shutdown flag. Retirement remains reversible by the admin through a new role grant. Sub-solver clients and service verification must use each new instance domain; existing signatures cannot be migrated to the new deployment.
- **Sub-solvers must include all required interactions (hooks, approvals) in their proposals.** The signature covers the complete route; a sub-solver who passes gatekeeping but causes an EBBO violation is still liable (gatekeeping is non-exculpatory per [ADR-0004](0004-penalty-schedule-and-attribution.md)).
- **The signature address is load-bearing three ways.** One address is the proposal signer, the escrow key, and the Trampoline CREATE2 salt. Rotating a sub-solver key means a new escrow deposit and a new trampoline instance.
- **BYOS must submit settlements from EOAs holding SUBMITTER_ROLE.** The `tx.origin` gate ties submission to keys the Owner has granted; a submission path where the originating EOA is not a granted key (e.g. a third-party relayer signing with its own key) would fail the gate. Rotation is a `grantRole`/`revokeRole` on the Escrow, not a redeploy.
- **The submitter set must stay in sync with the 7702 delegate's approved callers.** `Solver7702Delegate`'s auxiliary accounts are immutable constructor arguments, so rotating an auxiliary key or adding lanes means a new delegate deploy plus a fresh EIP-7702 authorization — and matching `grantRole`/`revokeRole` calls on the Escrow. This is a deployment-runbook item, not a contract change; an auxiliary account missing its grant fails settlements at the Trampoline, it does not create risk.
- **Trampoline execution now reads Escrow state.** The instances are no longer dependency-free: `execute` performs two staticcalls into the Escrow per settlement (role id + role check), and a compromised Owner could block settlements by revoking all submitters — no worse than the pre-existing Owner trust.
- **Sub-solvers must use unique nonces.** Successful execution and explicit cancellation permanently invalidate a nonce for the instance. Clients must track both and use fresh nonces for replacements. Nonces are unordered; a larger nonce does not supersede earlier proposals. See [ADR-0010](0010-no-onchain-proposal-cancellation.md).
