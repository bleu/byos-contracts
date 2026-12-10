# Signed-route token sweeps

`sweepToken(address _token)` transfers the Trampoline's full ERC20 balance to its
immutable `SETTLEMENT`. It is optional: tokens not swept or transferred by the route
remain reclaimable through `claimToken` / `claimTokens`.

## Include the sweep in the signed route

A venue can send output to the Trampoline, followed by this interaction:

```solidity
ITrampoline.Interaction({
  target: address(trampoline),
  value: 0,
  callData: abi.encodeCall(ITrampoline.sweepToken, (buyToken))
})
```

Include it before signing the complete interactions array. BYOS cannot append it
after signing: changing the route invalidates the signature. The service continues
to wrap the route in its existing transfer-in and `execute` settlement interactions.

Only an external call from the same Trampoline passes `Trampoline_OnlySelf`.
`execute` uses ordinary `call`, so the interaction above passes. Direct calls by the
sub-solver, settlement, token callbacks, or another instance revert. No recipient
parameter or approval is needed.

The sweep runs before `execute` measures the settlement's final buy-token balance.
It emits `TokenSwept(_token, _amount)` for a nonzero balance; an empty balance skips
the transfer and event. Transfer failures bubble through `execute`, reverting the
route and nonce consumption. The balance-delta floor check still applies.

## Balance and token semantics

- Full balance includes residue, prefunded inventory, and tokens arriving after
  signing. The helper cannot distinguish these from this route's output. Use an
  explicit ERC20 transfer when the route must preserve a reserve.
- Simulation reads the current balance. Claims, other routes, or deposits before
  execution can change the delivered amount. Each signature authorizes sweeping
  the execution-time balance. A delivery below `minBuyAmount` reverts; delivery
  above the floor but below the simulated clearing amount can still expose BYOS
  to negative slippage under the existing loose-slippage policy.
- The event reports the amount sent. Taxed tokens can deliver less; `Executed`
  reports the actual settlement balance growth used by the floor check. This helper
  does not introduce general support for taxed or rebasing tokens.
- ERC20 only: neither the zero address nor `BUY_ETH_ADDRESS` represents an ERC20
  token here. For the service's native-buy path, sweep the wrapped native token to
  settlement and let the existing driver unwrap run afterward.
- Sweeping sell tokens or intermediate tokens does not satisfy a different
  buy-token floor. Restrict the route to the tokens it intends to deliver.

## Deployment and clients

Existing immutable instances do not gain this function. A new deployment generation
is required. Changing Trampoline creation bytecode also changes factory CREATE2
address derivation; resolve the instance using the matching deployed factory rather
than reusing an old computed address. Clients must use that generation's EIP-712
domain and encode the new function selector. The proposal schema is unchanged.

The shared specification pinned under `docs/shared` currently describes mandatory
trade-token sweeps, while this repository implements reclaimable residue and this
optional helper. See [ADR-0008](adr/0008-residue-disposition.md) for the discrepancy;
this feature does not change the broader residue policy or update the submodule.
