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

The factory's EIP-712 domain is frozen at deployment, including its chain ID. Its `domainSeparator()` and `eip712Domain()` continue to describe that original domain after a chain-ID change, and existing and future Trampoline addresses remain stable. Clients must use the deployment-time domain when signing for this generation.

This does not provide changed-chain replay protection: an unexpired proposal with an unused nonce can remain executable on both fork branches if its submitter is still authorized. Nonces are consumed independently on each branch. Before continuing operation after a fork, decide which generation to use on each branch and revoke all submitters on any generation being retired. Deploy a new Escrow/factory if a new signing domain is required.

## Fund the operator

Send native tokens to the `ESCROW_OPERATOR` address. The operator wallet submits penalty transactions on-chain and must have enough balance to cover gas costs.

## Retire a deployment generation

Deploying a new factory does not disable old Trampolines or invalidate their outstanding signatures. Stop submitting settlements for the old generation and let in-flight settlements complete. The old Escrow's admin must revoke every `SUBMITTER_ROLE` holder, including auxiliary EOAs. Verify all revocations with `hasRole`; old Trampolines remain executable until every submitter is revoked.

## Proposal gas-budget generation

The proposal tuple and EIP-712 type hash include the new gas commitment. The
`Executed` event retains its four fields and does not report gas usage or the limit.
Existing immutable instances cannot adopt this change. A rollout needs a new
Escrow, factory and Trampoline generation, updated domain factory addresses,
and newly signed proposals. Drain outstanding submissions before switching;
retain old generation configuration to reconcile historical receipts. Migrate
collateral using the existing withdrawal/transfer procedures. No deployment or
migration is performed by this source change.

Regenerate service ABIs, signing vectors and the Escrow deployment artifact from
this revision: Escrow embeds factory creation code, which embeds Trampoline code.
