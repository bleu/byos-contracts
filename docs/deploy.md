# Contract Deployment

This guide describes how to deploy the BYOS contracts to a new chain.

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) (`forge`, `cast`)
- Git
- A funded deployer wallet

## Environment variables

Copy `.env` and fill in the values below.

### Required

| Variable | Description | Example |
|----------|-------------|---------|
| `PRIVATE_KEY` | Private key of the deployer wallet | `0xabc...` |
| `ESCROW_ADMIN` | Address that holds the admin role on the Escrow contract | `0x1234...` |
| `ESCROW_OPERATOR` | Address that the BYOS service uses to submit penalty debits on-chain | `0x5678...` |
| `TRANSFER_COOLDOWN_PERIOD` | Wait in seconds between a collateral transfer request and execution. Must be from 1 through 2,592,000 seconds (30 days). | `86400` |
| `BYOS_SUBMITTERS` | Comma-separated list of addresses allowed to submit proposals to the Escrow | `0xaaaa...,0xbbbb...` |
| `SETTLEMENT` | GPv2Settlement address on the target chain. The default (`0x9008D19f58AAbD9eD0D60971565AA8510560ab41`) is correct for Ethereum mainnet and Gnosis Chain only. Set this for all other chains. | `0xf553d0...` |

> **Cross-repo dependency.** The `ESCROW_OPERATOR` address set here must match the address derived from `OPERATOR_PRIVATE_KEY` in the BYOS service configuration. Use the same key for both.

### Optional

| Variable | Default | Description |
|----------|---------|-------------|
| `ADMIN_TRANSFER_DELAY` | `172800` (2 days) | Delay in seconds before an admin key transfer takes effect |
| `COOLDOWN_PERIOD` | `86400` (1 day) | Delay in seconds between a withdrawal request and execution |
| `ESCROW_TOKEN_NAME` | `BYOS Escrow` | ERC20 name for the escrow receipt token. Recommended pattern: `BYOS <native-token-name>` — e.g. `BYOS BNB` |
| `ESCROW_TOKEN_SYMBOL` | `BYOS` | ERC20 symbol for the escrow receipt token. Recommended pattern: `byos<symbol>` — e.g. `byosBNB` |
| `BSCSCAN_API_KEY` | — | Block explorer API key. Required only for contract verification (see below). |

Choose a transfer cooldown that gives the operator time to recognize and collect penalties. This setting is separate from the withdrawal cooldown and the admin key transfer delay. The default admin can change it with `setTransferCooldownPeriod`. Changes apply to pending requests, so a shorter delay can make them ready for execution immediately.

## Deploy

Run the deploy script:

```bash
forge script script/Deploy.s.sol \
  --broadcast \
  --rpc-url <RPC_URL>
```

The script deploys the Escrow and TrampolineFactory contracts and prints their addresses:

```
Escrow deployed at: 0x...
TrampolineFactory deployed at: 0x...
```

**Save both addresses.** You will need them to configure the BYOS service. Confirm that `transferCooldownPeriod()` returns the configured value.

## Verify contracts

Verify the contracts on the block explorer. This step is recommended but not required.

```bash
forge verify-contract <ESCROW_ADDRESS> \
  src/contracts/Escrow.sol:Escrow \
  --chain-id <CHAIN_ID>
```

This step requires a block explorer API key configured in `foundry.toml` under `[etherscan]`. See [Foundry verification docs](https://book.getfoundry.sh/forge/deploying#verifying-a-pre-existing-contract) for chain-specific setup.

## Chain-ID changes and forks

Each Trampoline verifies proposal signatures against its own EIP-712 domain (`name: BYOS`, `version: 0.1`, `verifyingContract: <instance address>`). Retrieve the signing domain from the instance's ERC-5267 `eip712Domain()` and its hash from `DOMAIN_SEPARATOR()`. Proposal POSTs must declare `subSolverAddress` for EOA and EIP-1271 signers so the service can resolve the instance before verifying the signature. Proposal signers and service verification must use this instance domain; the factory's domain is not a proposal-signing domain. The factory keeps ERC-5267 `eip712Domain()` for API read and HTTP cancellation authentication, but exposes no domain hash getter. `version` identifies signing compatibility, not the BYOS application release. Updated contract-derived signing vectors are in `test/vectors/proposal-eip712.json`.

The factory freezes the chain ID at its deployment and passes that value to every instance, including instances first deployed after a chain-ID change. Both factory and instance introspection continue to report that frozen chain ID. CREATE2 predictions, deployed addresses, and each instance's domain hash remain stable after chain-ID changes. This changes the signing domain and constructor bytecode, so existing immutable deployments require a new deployment generation and clients must update their addresses and signing configuration.

This does not provide changed-chain replay protection: an unexpired proposal with an unused nonce can remain executable on both fork branches if its submitter is still authorized. Nonces are consumed independently on each branch. Before continuing operation after a fork, decide which generation to use on each branch and revoke all submitters on any generation being retired. Deploy a new Escrow/factory if a new signing domain is required.

## Fund the operator

Send native tokens to the `ESCROW_OPERATOR` address. The operator wallet submits penalty transactions on-chain and must have enough balance to cover gas costs.

## Retire a deployment generation

Deploying a new factory does not disable old Trampolines or invalidate their outstanding signatures. Stop submitting settlements for the old generation and let in-flight settlements complete. The old Escrow's admin must revoke every `SUBMITTER_ROLE` holder, including auxiliary EOAs. Verify all revocations with `hasRole`; old Trampolines remain executable until every submitter is revoked.

## Proposal gas-budget generation

The proposal tuple and EIP-712 type hash include the new gas commitment. The
`Executed` event appends measured `gasUsed` as its fifth field. Update event topics
and decoders, retaining the four-field ABI for historical receipts. Sub-solvers
can simulate with a generous provisional limit, read that execute-body measurement,
and re-sign with 10% headroom rounded up. This is separate from the driver's
whole-settlement gas estimate and transaction limit.
Existing immutable instances cannot adopt this change. A rollout needs a new
Escrow, factory and Trampoline generation, updated instance signing domains,
and newly signed proposals. Drain outstanding submissions before switching;
retain old generation configuration to reconcile historical receipts. Migrate
collateral using the existing withdrawal/transfer procedures. No deployment or
migration is performed by this source change.

Regenerate service ABIs, signing vectors and the Escrow deployment artifact from
this revision: Escrow embeds factory creation code, which embeds Trampoline code.
