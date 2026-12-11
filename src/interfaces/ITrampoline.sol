// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IERC5267} from '@openzeppelin/contracts/interfaces/IERC5267.sol';

/**
 * @dev Marker address GPv2 uses for orders buying native ETH (GPv2Order.BUY_ETH_ADDRESS).
 * The balance-delta check and claim functions handle native ETH instead of ERC-20.
 */
address constant BUY_ETH_ADDRESS = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

/**
 * @dev EIP-712 type hash of the signed proposal struct. The type name "ProposalData"
 * and its ten fields are fixed by ADR-0005 and baked into every sub-solver signature —
 * renaming the Solidity struct (`Proposal`, which omits the derived interactionsHash
 * field) is safe, but changing this string invalidates all outstanding signatures.
 */
bytes32 constant PROPOSAL_TYPEHASH = keccak256(
  'ProposalData(bytes32 orderUidHash,address sellToken,address buyToken,uint256 sellAmount,uint256 minBuyAmount,uint256 quoteBuyAmount,bytes32 interactionsHash,uint256 validUntil,uint256 nonce,uint256 gasLimit)'
);

/**
 * @title BYOS Trampoline
 * @author CoW Protocol Developers
 * @notice Per-sub-solver execution sandbox. Receives the trade's sell tokens from
 * GPv2Settlement, runs the sub-solver's EIP-712-signed route, and enforces the
 * signed buy amount as a floor on the settlement's buy-token balance growth. Routes
 * deliver buy-token output directly to the settlement or via a signed self-call to
 * `sweepToken`. Tokens remaining on the instance after execution (unconsumed sell
 * tokens, intermediate dust) are reclaimable by the sub-solver via `claimToken`/`claimTokens`. One
 * immutable instance per sub-solver at a deterministic CREATE2 address (ADR-0001).
 */
interface ITrampoline is IERC5267 {
  /*///////////////////////////////////////////////////////////////
                              EVENTS
  //////////////////////////////////////////////////////////////*/

  /**
   * @notice A signed route executed and the settlement's buy-token balance growth
   * covered the floor (ADR-0003)
   * @param _orderUidHash Hash of the CoW order UID the proposal settles
   * @param _delta The measured growth of the settlement's buy-token balance
   * @param _floor The signed minBuyAmount the delta was checked against
   * @param _ceiling The signed quoteBuyAmount used as the clearing-price commitment
   * @param _gasUsed Execute-body gas measured before refunds, through the output-floor check;
   * excludes the final gas-limit comparison, this event, and settlement work outside execute
   */
  event Executed(bytes32 indexed _orderUidHash, uint256 _delta, uint256 _floor, uint256 _ceiling, uint256 _gasUsed);

  /**
   * @notice The sub-solver has permanently cancelled an unused nonce on this instance
   * @param _nonce The nonce that is no longer executable
   */
  event NonceCancelled(uint256 indexed _nonce);

  /**
   * @notice The sub-solver has claimed residue from its instance (ADR-0008)
   * @param _token The claimed token (BUY_ETH_ADDRESS for native ETH)
   * @param _amount The full balance transferred out
   * @param _recipient The address that received the claimed balance
   */
  event ResidueClaimed(address indexed _token, uint256 _amount, address indexed _recipient);

  /**
   * @notice The instance's full ERC20 balance was sent to SETTLEMENT by a signed route
   * @param _token The swept ERC20 token
   * @param _amount The amount sent; taxed tokens may deliver less to SETTLEMENT
   */
  event TokenSwept(address indexed _token, uint256 _amount);

  /*///////////////////////////////////////////////////////////////
                              STRUCTS
  //////////////////////////////////////////////////////////////*/

  /**
   * @notice One call of the sub-solver's route, mirroring GPv2Interaction.Data
   * @param target The address the call is made to
   * @param value The native token value sent with the call
   * @param callData The calldata of the call
   */
  struct Interaction {
    address target;
    uint256 value;
    bytes callData;
  }

  /**
   * @notice The signed proposal fields (ADR-0005), minus interactionsHash which is
   * recomputed on-chain from the interactions actually being executed
   * @param orderUidHash Hash of the CoW order UID the proposal settles
   * @param sellToken The trade's sell token address, signed to prevent cross-pair reuse
   * @param buyToken The trade's buy token address; used for the balance-delta check and
   * signed to prevent a signature from being reused with an unrelated measurement token.
   * Use BUY_ETH_ADDRESS for native ETH.
   * @param sellAmount The sell amount pushed into the instance for the route
   * @param minBuyAmount The floor: the minimum growth of the settlement's buy-token
   * balance execute enforces. The delta check reverts when actual growth is below this.
   * @param quoteBuyAmount The ceiling: the clearing-price commitment. When minBuyAmount
   * equals quoteBuyAmount the sub-solver bears no slippage risk. When minBuyAmount is
   * lower, the gap between quoteBuyAmount and the actual delivery is charged against
   * the sub-solver's escrow (and over-delivery above quoteBuyAmount is credited back).
   * @param validUntil Timestamp after which the proposal is no longer executable
   * @param nonce Unordered sub-solver-chosen value; execution or cancellation invalidates
   * every proposal sharing this nonce on the instance. Use fresh nonces for replacements.
   * @param gasLimit Maximum measured execute-body gas; zero cannot execute successfully
   */
  struct Proposal {
    bytes32 orderUidHash;
    address sellToken;
    address buyToken;
    uint256 sellAmount;
    uint256 minBuyAmount;
    uint256 quoteBuyAmount;
    uint256 validUntil;
    uint256 nonce;
    uint256 gasLimit;
  }

  /*///////////////////////////////////////////////////////////////
                              ERRORS
  //////////////////////////////////////////////////////////////*/

  /**
   * @notice Throws if execute was called by someone else than the settlement contract
   */
  error Trampoline_OnlySettlement();

  /**
   * @notice Throws if sweepToken was called by anyone other than this instance
   */
  error Trampoline_OnlySelf();

  /**
   * @notice Throws if the settlement was not submitted by an authorized BYOS submitter
   * (tx.origin lacks the Escrow's SUBMITTER_ROLE)
   */
  error Trampoline_UnauthorizedSubmitter();

  /**
   * @notice Throws if the proposal's validUntil timestamp has passed
   */
  error Trampoline_ProposalExpired();

  /**
   * @notice Throws if the proposal's nonce has already been executed or cancelled
   */
  error Trampoline_NonceAlreadyUsed();

  /**
   * @notice Throws if the proposal signature does not recover to the sub-solver
   */
  error Trampoline_InvalidSignature();

  /**
   * @notice Throws if the settlement's buy-token balance grew by less than the
   * signed floor
   * @param _delta The measured growth of the settlement's buy-token balance
   * @param _floor The signed minBuyAmount required
   */
  error Trampoline_FloorNotMet(uint256 _delta, uint256 _floor);

  /**
   * @notice Throws if cancellation or claim was called by someone else than the sub-solver
   */
  error Trampoline_OnlySubSolver();

  /**
   * @notice Throws when the measured execute-body gas exceeds the signed limit
   * @param _gasUsed Measured consumption before refunds
   * @param _gasLimit The signed ceiling
   */
  error Trampoline_GasLimitExceeded(uint256 _gasUsed, uint256 _gasLimit);

  /**
   * @notice Throws if the native ETH claim transfer fails
   */
  error Trampoline_EthClaimFailed();

  /*///////////////////////////////////////////////////////////////
                             VARIABLES
  //////////////////////////////////////////////////////////////*/

  /**
   * @notice Returns the sub-solver whose signed proposals this instance executes
   * @return _subSolver The sub-solver address
   */
  // solhint-disable-next-line func-name-mixedcase
  function SUB_SOLVER() external view returns (address _subSolver);

  /**
   * @notice Returns the GPv2Settlement contract — the only address allowed to call execute
   * @return _settlement The settlement contract address
   */
  // solhint-disable-next-line func-name-mixedcase
  function SETTLEMENT() external view returns (address _settlement);

  /**
   * @notice Returns this instance's frozen EIP-712 domain separator (ADR-0005)
   * @return _domainSeparator The domain separator proposal signatures are verified against
   */
  // solhint-disable-next-line func-name-mixedcase
  function DOMAIN_SEPARATOR() external view returns (bytes32 _domainSeparator);

  /**
   * @notice Returns the Escrow acting as submitter registry: execute requires tx.origin
   * to hold its SUBMITTER_ROLE
   * @return _escrow The Escrow address
   */
  // solhint-disable-next-line func-name-mixedcase
  function ESCROW() external view returns (address _escrow);

  /**
   * @notice Returns whether a nonce has already been executed or cancelled on this instance
   * @param _nonce The nonce value to check
   * @return _used True if the nonce is permanently unavailable for execution
   */
  function noncesUsed(
    uint256 _nonce
  ) external view returns (bool _used);

  /*///////////////////////////////////////////////////////////////
                               LOGIC
  //////////////////////////////////////////////////////////////*/

  /**
   * @notice Executes a sub-solver's signed route and reverts unless the settlement's
   * buy-token balance grew by at least `_proposal.minBuyAmount`
   * @dev Callable only by the settlement contract, and only in a settlement submitted
   * by a BYOS submitter: tx.origin must hold the Escrow's SUBMITTER_ROLE, since a live
   * proposal's calldata is public and any allow-listed solver could otherwise replay it
   * (ADR-0005). The balance-delta check is the funding guard (ADR-0003): minBuyAmount
   * is the floor the sub-solver signed, measured as the growth of the settlement's
   * buy-token balance between entry and return. quoteBuyAmount is the clearing-price
   * commitment; the gap between quoteBuyAmount and the actual delivery is settled
   * off-chain against the sub-solver's escrow. Routes deliver buy-token output
   * directly to the settlement or via a signed self-call to sweepToken. Tokens
   * remaining on the instance after execution (unconsumed sell tokens, intermediate
   * dust) are reclaimable by the sub-solver via `claimToken`/`claimTokens`. Both trade tokens are signed
   * proposal fields, binding the signature to a specific token pair. When
   * `_proposal.buyToken` is BUY_ETH_ADDRESS the snapshot and delta are in native ETH.
   * Gas is measured from the first statement in the body through the output-floor
   * check, including signature verification and nonce consumption. ABI decoding,
   * the gas-limit comparison, event emission and work outside execute are excluded.
   * This is a success condition, not a hard cap: out-of-gas can precede this check.
   * @param _proposal The signed proposal fields (includes sellToken and buyToken)
   * @param _interactions The route, hashed into the verified signature
   * @param _signature Sub-solver's EIP-712 signature over the proposal
   */
  function execute(
    Proposal calldata _proposal,
    Interaction[] calldata _interactions,
    bytes calldata _signature
  ) external;

  /**
   * @notice Permanently cancels the supplied nonces on this instance
   * @dev Only SUB_SOLVER may call. Skips used nonces; emits NonceCancelled for each new cancellation.
   * Blocks every proposal sharing a cancelled nonce and may revert an in-flight settlement.
   * @param _nonces The unordered nonce values to invalidate
   */
  function cancelNonces(
    uint256[] calldata _nonces
  ) external;

  /**
   * @notice Transfers the instance's full balance of `_token` to SETTLEMENT
   * @dev ERC20 only; BUY_ETH_ADDRESS is not supported. Include an external self-call
   * in the signed interactions, after the route produces output and before execute's
   * balance-delta check. External visibility provides the selector for that interaction;
   * an internal function could not be called through the interaction loop. This keeps
   * sweeping opt-in without adding a sweep flag and conditional check to every execute
   * call (ADR-0014). Only this instance may call the helper (`msg.sender == address(this)`).
   * Direct calls, including from SETTLEMENT and SUB_SOLVER,
   * revert. The full balance includes pre-existing residue and deposits made after
   * signing; claiming or consuming that balance can change delivery after simulation.
   * Skips empty balances without emitting TokenSwept. Transfer failures revert the
   * route. The settlement's actual received balance, not TokenSwept's amount, is
   * used for the floor check. Tokens not explicitly swept remain reclaimable.
   * @param _token The ERC20 token to sweep
   */
  function sweepToken(
    address _token
  ) external;

  /**
   * @notice Transfers the instance's full balance of `_token` to `_recipient`
   * @dev Residue is the sub-solver's property (ADR-0008). The instance is storage-free
   * and cannot enumerate what it holds; the caller identifies tokens off-chain. Use
   * BUY_ETH_ADDRESS to claim native ETH. Unclaimed residue is exposed to route-planted
   * approvals and to replay by BYOS submitters while any signed proposal for this
   * instance is unexpired — claim promptly.
   * @param _token The token to claim; BUY_ETH_ADDRESS for native ETH
   * @param _recipient The address receiving the claimed balance
   */
  function claimToken(
    address _token,
    address _recipient
  ) external;

  /**
   * @notice Transfers the instance's full balance of each listed token to `_recipient`
   * @dev Batch form of claimToken; same semantics per token
   * @param _tokens The tokens to claim; full balance each, BUY_ETH_ADDRESS for native ETH
   * @param _recipient The address receiving the claimed balances
   */
  function claimTokens(
    address[] calldata _tokens,
    address _recipient
  ) external;
}
