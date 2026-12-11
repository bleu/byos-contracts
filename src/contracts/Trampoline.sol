// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IAccessControl} from '@openzeppelin/contracts/access/IAccessControl.sol';
import {IERC5267} from '@openzeppelin/contracts/interfaces/IERC5267.sol';
import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {SafeERC20} from '@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol';
import {SignatureChecker} from '@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol';

import {BUY_ETH_ADDRESS, ITrampoline, PROPOSAL_TYPEHASH} from 'interfaces/ITrampoline.sol';

/// @dev Inlined from Escrow.SUBMITTER_ROLE to avoid an external call on every execute
bytes32 constant SUBMITTER_ROLE = keccak256('SUBMITTER_ROLE');

contract Trampoline is ITrampoline {
  using SafeERC20 for IERC20;

  /// @inheritdoc ITrampoline
  address public immutable SUB_SOLVER;

  /// @inheritdoc ITrampoline
  address public immutable SETTLEMENT;

  /// @inheritdoc ITrampoline
  bytes32 public immutable DOMAIN_SEPARATOR;

  /// @dev Factory deployment-time chain ID, also used by domain introspection.
  uint256 private immutable _CHAIN_ID;

  /// @inheritdoc ITrampoline
  address public immutable ESCROW;

  /// @inheritdoc ITrampoline
  mapping(uint256 _nonce => bool _used) public noncesUsed;

  /**
   * @notice Wires the instance to its sub-solver, the settlement contract, the
   * instance's EIP-712 domain, and the Escrow acting as submitter registry
   * @param _subSolver Sub-solver address; proposal signatures must recover to it
   * @param _settlement GPv2Settlement address
   * @param _chainId Factory deployment-time chain ID, frozen for this generation
   * @param _escrow Escrow whose SUBMITTER_ROLE gates settlement submission
   */
  constructor(
    address _subSolver,
    address _settlement,
    uint256 _chainId,
    address _escrow
  ) {
    SUB_SOLVER = _subSolver;
    SETTLEMENT = _settlement;
    _CHAIN_ID = _chainId;
    DOMAIN_SEPARATOR = keccak256(
      abi.encode(
        keccak256('EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)'),
        keccak256('BYOS'),
        keccak256('0.1'),
        _chainId,
        address(this)
      )
    );
    ESCROW = _escrow;
  }

  /**
   * @notice Accepts native ETH mid-route (e.g. a WETH unwrap or an ETH-paying venue)
   */
  receive() external payable {}

  /// @inheritdoc IERC5267
  function eip712Domain()
    external
    view
    returns (
      bytes1 _fields,
      string memory _name,
      string memory _version,
      uint256 _chainId,
      address _verifyingContract,
      bytes32 _salt,
      uint256[] memory _extensions
    )
  {
    return (hex'0f', 'BYOS', '0.1', _CHAIN_ID, address(this), bytes32(0), new uint256[](0));
  }

  /// @inheritdoc ITrampoline
  function execute(
    Proposal calldata _proposal,
    Interaction[] calldata _interactions,
    bytes calldata _signature
  ) external {
    uint256 _gasBefore = gasleft();
    if (msg.sender != SETTLEMENT) revert Trampoline_OnlySettlement();
    // Settlements are permissionless at the protocol level: once this proposal's
    // signature is public calldata, any allow-listed CoW solver could replay it
    // (or front-run it) in its own settlement.
    // tx.origin identifies the submitting solver; only BYOS's own EOAs pass.
    if (!IAccessControl(ESCROW).hasRole(SUBMITTER_ROLE, tx.origin)) {
      revert Trampoline_UnauthorizedSubmitter();
    }
    if (block.timestamp > _proposal.validUntil) revert Trampoline_ProposalExpired();
    if (noncesUsed[_proposal.nonce]) revert Trampoline_NonceAlreadyUsed();

    _verifySignature(_proposal, _interactions, _signature);

    noncesUsed[_proposal.nonce] = true;

    uint256 _buyBalanceBefore = _settlementBuyTokenBalance(_proposal.buyToken);

    for (uint256 _i = 0; _i < _interactions.length; ++_i) {
      Interaction calldata _interaction = _interactions[_i];
      address _target = _interaction.target;
      uint256 _value = _interaction.value;
      bytes calldata _callData = _interaction.callData;
      // Skip return data allocation on success — only copy on revert to
      // bubble the interaction's error for settlement-trace attribution.
      assembly ('memory-safe') {
        let _ptr := mload(0x40)
        calldatacopy(_ptr, _callData.offset, _callData.length)
        let _success := call(gas(), _target, _value, _ptr, _callData.length, 0, 0)
        if iszero(_success) {
          returndatacopy(_ptr, 0, returndatasize())
          revert(_ptr, returndatasize())
        }
      }
    }

    uint256 _delta = _settlementBuyTokenBalance(_proposal.buyToken) - _buyBalanceBefore;
    if (_delta < _proposal.minBuyAmount) revert Trampoline_FloorNotMet(_delta, _proposal.minBuyAmount);

    uint256 _gasUsed = _gasBefore - gasleft();
    if (_gasUsed > _proposal.gasLimit) revert Trampoline_GasLimitExceeded(_gasUsed, _proposal.gasLimit);

    emit Executed(_proposal.orderUidHash, _delta, _proposal.minBuyAmount, _proposal.quoteBuyAmount, _gasUsed);
  }

  /// @inheritdoc ITrampoline
  function cancelNonces(
    uint256[] calldata _nonces
  ) external {
    if (msg.sender != SUB_SOLVER) revert Trampoline_OnlySubSolver();

    for (uint256 _i = 0; _i < _nonces.length; ++_i) {
      uint256 _nonce = _nonces[_i];
      if (noncesUsed[_nonce]) continue;

      noncesUsed[_nonce] = true;
      emit NonceCancelled(_nonce);
    }
  }

  /// @dev Verifies the sub-solver's EIP-712 signature over the proposal and
  /// interactions using inline assembly for hashing and EOA/EIP-1271 signature verification
  function _verifySignature(
    Proposal calldata _proposal,
    Interaction[] calldata _interactions,
    bytes calldata _signature
  ) internal view {
    bytes32 _interactionsHash;
    {
      bytes memory _encoded = abi.encode(_interactions);
      assembly ('memory-safe') {
        _interactionsHash := keccak256(add(_encoded, 0x20), mload(_encoded))
      }
    }

    bytes32 _structHash;
    bytes32 _typeHash = PROPOSAL_TYPEHASH;
    assembly ('memory-safe') {
      let _ptr := mload(0x40)
      mstore(_ptr, _typeHash)
      mstore(add(_ptr, 0x20), calldataload(_proposal)) // orderUidHash
      mstore(add(_ptr, 0x40), calldataload(add(_proposal, 0x20))) // sellToken
      mstore(add(_ptr, 0x60), calldataload(add(_proposal, 0x40))) // buyToken
      mstore(add(_ptr, 0x80), calldataload(add(_proposal, 0x60))) // sellAmount
      mstore(add(_ptr, 0xa0), calldataload(add(_proposal, 0x80))) // minBuyAmount
      mstore(add(_ptr, 0xc0), calldataload(add(_proposal, 0xa0))) // quoteBuyAmount
      mstore(add(_ptr, 0xe0), _interactionsHash)
      mstore(add(_ptr, 0x100), calldataload(add(_proposal, 0xc0))) // validUntil
      mstore(add(_ptr, 0x120), calldataload(add(_proposal, 0xe0))) // nonce
      mstore(add(_ptr, 0x140), calldataload(add(_proposal, 0x100))) // gasLimit
      _structHash := keccak256(_ptr, 0x160)
    }

    bytes32 _digest;
    bytes32 _domainSep = DOMAIN_SEPARATOR;
    assembly ('memory-safe') {
      let _ptr := mload(0x40)
      mstore(_ptr, 0x1901000000000000000000000000000000000000000000000000000000000000)
      mstore(add(_ptr, 0x02), _domainSep)
      mstore(add(_ptr, 0x22), _structHash)
      _digest := keccak256(_ptr, 0x42)
    }

    // SignatureChecker.isValidSignatureNowCalldata handles both signer types:
    // - EOA: ECDSA.tryRecover (r || s || v, 65 bytes). Unlike the prior raw
    //   ecrecover, this applies OZ's high-s malleability rejection. The behavior
    //   change is harmless — nonce replay protection makes malleability moot —
    //   but documented here so it is not mistaken for an oversight.
    // - Contract (EIP-1271): staticcall to SUB_SOLVER.isValidSignature(digest,
    //   signature); requires the EIP-1271 magic bytes in return. Reverts from
    //   the contract are treated as an invalid signature (OZ staticcall pattern).
    if (!SignatureChecker.isValidSignatureNowCalldata(SUB_SOLVER, _digest, _signature)) {
      revert Trampoline_InvalidSignature();
    }
  }

  /// @dev Reads the settlement's balance of `_buyToken`; native ETH when BUY_ETH_ADDRESS
  function _settlementBuyTokenBalance(
    address _buyToken
  ) internal view returns (uint256 _balance) {
    _balance = _buyToken == BUY_ETH_ADDRESS ? SETTLEMENT.balance : IERC20(_buyToken).balanceOf(SETTLEMENT);
  }

  /// @inheritdoc ITrampoline
  function sweepToken(
    address _token
  ) external {
    if (msg.sender != address(this)) revert Trampoline_OnlySelf();

    uint256 _amount = IERC20(_token).balanceOf(address(this));
    if (_amount == 0) return;

    IERC20(_token).safeTransfer(SETTLEMENT, _amount);

    emit TokenSwept(_token, _amount);
  }

  /// @inheritdoc ITrampoline
  function claimToken(
    address _token,
    address _recipient
  ) external {
    if (msg.sender != SUB_SOLVER) revert Trampoline_OnlySubSolver();

    _claimToken(_token, _recipient);
  }

  /// @inheritdoc ITrampoline
  function claimTokens(
    address[] calldata _tokens,
    address _recipient
  ) external {
    if (msg.sender != SUB_SOLVER) revert Trampoline_OnlySubSolver();

    for (uint256 _i = 0; _i < _tokens.length; ++_i) {
      _claimToken(_tokens[_i], _recipient);
    }
  }

  /**
   * @notice Transfers the instance's full balance of `_token` to `_recipient`
   * @param _token The token to claim; BUY_ETH_ADDRESS for native ETH
   * @param _recipient The address receiving the claimed balance
   */
  function _claimToken(
    address _token,
    address _recipient
  ) internal {
    uint256 _amount;
    if (_token == BUY_ETH_ADDRESS) {
      _amount = address(this).balance;
      if (_amount == 0) return;
      (bool _success,) = _recipient.call{value: _amount}('');
      if (!_success) revert Trampoline_EthClaimFailed();
    } else {
      _amount = IERC20(_token).balanceOf(address(this));
      if (_amount == 0) return;
      IERC20(_token).safeTransfer(_recipient, _amount);
    }
    emit ResidueClaimed(_token, _amount, _recipient);
  }
}
