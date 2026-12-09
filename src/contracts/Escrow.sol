// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {
  AccessControlDefaultAdminRules
} from '@openzeppelin/contracts/access/extensions/AccessControlDefaultAdminRules.sol';
import {ERC20} from '@openzeppelin/contracts/token/ERC20/ERC20.sol';

import {IEscrow} from 'interfaces/IEscrow.sol';
import {ITrampolineFactory} from 'interfaces/ITrampolineFactory.sol';

import {TrampolineFactory} from 'contracts/TrampolineFactory.sol';

contract Escrow is ERC20, AccessControlDefaultAdminRules, IEscrow {
  uint256 private constant _MAX_COOLDOWN_PERIOD = 30 days;

  /// @inheritdoc IEscrow
  bytes32 public constant OPERATOR_ROLE = keccak256('OPERATOR_ROLE');

  /// @inheritdoc IEscrow
  bytes32 public constant SUBMITTER_ROLE = keccak256('SUBMITTER_ROLE');

  /// @inheritdoc IEscrow
  ITrampolineFactory public immutable TRAMPOLINE_FACTORY;

  /// @inheritdoc IEscrow
  mapping(address _subSolver => uint256 _requestedAt) public withdrawalRequestedAt;

  /// @inheritdoc IEscrow
  mapping(address _subSolver => bool _isFrozen) public frozen;

  /// @inheritdoc IEscrow
  uint256 public cooldownPeriod;

  /// @inheritdoc IEscrow
  uint256 public transferCooldownPeriod;

  mapping(address _sender => TransferRequest _request) private _transferRequests;
  uint256 private _lastTransferRequestId;

  /// @inheritdoc IEscrow
  uint256 public accumulatedDebits;

  /// @inheritdoc IEscrow
  bool public paused;

  /**
   * @notice Sets the initial roles, cooldown periods, ERC20 metadata, and deploys the Trampoline factory
   * @dev The Escrow deploys the factory itself so trampolines can bind to this Escrow as
   * their submitter registry without a circular constructor dependency; Escrow, factory,
   * and EIP-712 domain form one deployment generation (ADR-0005)
   * @param _adminTransferDelay Seconds the default-admin transfer must wait before acceptance
   * @param _admin Secure wallet (e.g. multisig) that owns the contract; granted DEFAULT_ADMIN_ROLE
   * @param _operator EOA used by the BYOS service for automated debit/freeze operations; granted OPERATOR_ROLE
   * @param _submitters EOAs the BYOS service submits settlements from, each granted SUBMITTER_ROLE.
   * Includes every address that can be `tx.origin` of a settlement: the allow-listed solver EOA
   * and, when submitting through CoW's Solver7702Delegate, each approved auxiliary account (ADR-0005)
   * @param _cooldownPeriod Time in seconds a sub-solver must wait after requesting withdrawal
   * @param _transferCooldownPeriod Time in seconds a recipient must wait before accepting a transfer
   * @param _settlement GPv2Settlement address baked into the factory and its instances
   * @param _name ERC20 token name (e.g. "BYOS Escrow" or "BYOS Escrow (Gnosis)")
   * @param _symbol ERC20 token symbol (e.g. "BYOS")
   */
  constructor(
    uint48 _adminTransferDelay,
    address _admin,
    address _operator,
    address[] memory _submitters,
    uint256 _cooldownPeriod,
    uint256 _transferCooldownPeriod,
    address _settlement,
    string memory _name,
    string memory _symbol
  ) ERC20(_name, _symbol) AccessControlDefaultAdminRules(_adminTransferDelay, _admin) {
    if (_adminTransferDelay > type(uint48).max / 2) revert Escrow_InvalidAdminTransferDelay();
    if (_settlement == address(0)) revert Escrow_ZeroAddress();
    if (_cooldownPeriod > _MAX_COOLDOWN_PERIOD) revert Escrow_CooldownPeriodTooLong();
    _checkTransferCooldownPeriod(_transferCooldownPeriod);
    _grantRole(OPERATOR_ROLE, _operator);
    for (uint256 _i = 0; _i < _submitters.length; ++_i) {
      _grantRole(SUBMITTER_ROLE, _submitters[_i]);
    }
    cooldownPeriod = _cooldownPeriod;
    transferCooldownPeriod = _transferCooldownPeriod;
    TRAMPOLINE_FACTORY = new TrampolineFactory(_settlement);
  }

  /// @dev Only acceptTransfer can move collateral between accounts.
  function _update(
    address _from,
    address _to,
    uint256 _value
  ) internal virtual override {
    if (_from != address(0) && _to != address(0)) revert Escrow_TransferRequestRequired();
    if (_from == address(0) && withdrawalRequestedAt[_to] != 0) revert Escrow_WithdrawalPending();
    super._update(_from, _to, _value);
  }

  function _checkTransferAllowed(
    address _sender,
    address _recipient,
    uint256 _amount
  ) private view {
    if (paused) revert Escrow_EnforcedPause();
    if (frozen[_sender] || frozen[_recipient]) revert Escrow_AccountFrozen();
    if (withdrawalRequestedAt[_sender] != 0 || withdrawalRequestedAt[_recipient] != 0) {
      revert Escrow_WithdrawalPending();
    }
    if (_amount > balanceOf(_sender)) revert Escrow_InsufficientBalance();
  }

  // --- Admin-only ---

  /// @dev Prevents renouncing OPERATOR_ROLE or DEFAULT_ADMIN_ROLE while the
  /// contract is paused, preserving the ability to unpause.
  function renounceRole(
    bytes32 _role,
    address _callerConfirmation
  ) public override {
    if (paused && (_role == OPERATOR_ROLE || _role == DEFAULT_ADMIN_ROLE)) revert Escrow_EnforcedPause();
    super.renounceRole(_role, _callerConfirmation);
  }

  /// @inheritdoc IEscrow
  function setCooldownPeriod(
    uint256 _period
  ) external onlyRole(DEFAULT_ADMIN_ROLE) {
    if (_period > _MAX_COOLDOWN_PERIOD) revert Escrow_CooldownPeriodTooLong();
    uint256 _oldPeriod = cooldownPeriod;
    cooldownPeriod = _period;
    emit CooldownPeriodUpdated(_oldPeriod, _period);
  }

  /// @inheritdoc IEscrow
  function setTransferCooldownPeriod(
    uint256 _period
  ) external onlyRole(DEFAULT_ADMIN_ROLE) {
    _checkTransferCooldownPeriod(_period);
    uint256 _oldPeriod = transferCooldownPeriod;
    transferCooldownPeriod = _period;
    emit TransferCooldownPeriodUpdated(_oldPeriod, _period);
  }

  function _checkTransferCooldownPeriod(
    uint256 _period
  ) private pure {
    if (_period == 0 || _period > _MAX_COOLDOWN_PERIOD) revert Escrow_InvalidTransferCooldownPeriod();
  }

  // --- Operator-only ---

  /// @inheritdoc IEscrow
  function debit(
    address _subSolver,
    uint256 _amount,
    bytes32 _reason
  ) external onlyRole(OPERATOR_ROLE) {
    uint256 _balance = balanceOf(_subSolver);
    uint256 _collected = _amount < _balance ? _amount : _balance;
    uint256 _shortfall = _amount - _collected;
    if (_collected != 0) _burn(_subSolver, _collected);
    accumulatedDebits += _collected;
    emit Debited(_subSolver, _collected, _shortfall, _reason);
  }

  /// @inheritdoc IEscrow
  function freeze(
    address _subSolver
  ) external onlyRole(OPERATOR_ROLE) {
    if (frozen[_subSolver]) return;
    frozen[_subSolver] = true;
    emit Frozen(_subSolver);
  }

  /// @inheritdoc IEscrow
  function unfreeze(
    address _subSolver
  ) external onlyRole(OPERATOR_ROLE) {
    if (!frozen[_subSolver]) return;
    frozen[_subSolver] = false;
    emit Unfrozen(_subSolver);
  }

  /// @inheritdoc IEscrow
  function pause() external onlyRole(OPERATOR_ROLE) {
    if (paused) revert Escrow_EnforcedPause();
    paused = true;
    emit Paused(msg.sender);
  }

  /// @inheritdoc IEscrow
  function unpause() external onlyRole(OPERATOR_ROLE) {
    if (!paused) revert Escrow_ExpectedPause();
    paused = false;
    emit Unpaused(msg.sender);
  }

  // --- Sub-solver ---

  /// @inheritdoc IEscrow
  function approve(
    address,
    uint256
  ) public pure override(ERC20, IEscrow) returns (bool) {
    revert Escrow_ApprovalUnsupported();
  }

  /// @inheritdoc IEscrow
  function requestWithdrawal() external {
    if (withdrawalRequestedAt[msg.sender] != 0) revert Escrow_WithdrawalAlreadyRequested();
    if (balanceOf(msg.sender) == 0) revert Escrow_InsufficientBalance();
    uint256 _transferId = _transferRequests[msg.sender].id;
    if (_transferId != 0) _cancelTransfer(msg.sender, _transferId);
    withdrawalRequestedAt[msg.sender] = block.timestamp;
    emit WithdrawalRequested(msg.sender);
  }

  /// @inheritdoc IEscrow
  function executeWithdrawal() external {
    if (withdrawalRequestedAt[msg.sender] == 0) revert Escrow_NoWithdrawalRequested();
    if (frozen[msg.sender]) revert Escrow_AccountFrozen();
    if (paused) revert Escrow_EnforcedPause();
    if (block.timestamp < withdrawalRequestedAt[msg.sender] + cooldownPeriod) revert Escrow_CooldownNotElapsed();

    uint256 _amount = balanceOf(msg.sender);
    if (_amount == 0) revert Escrow_NothingToWithdraw();

    // Reset withdrawal state and burn tokens before external call (CEI pattern)
    withdrawalRequestedAt[msg.sender] = 0;
    _burn(msg.sender, _amount);

    // Send ETH to the sub-solver
    (bool _success,) = msg.sender.call{value: _amount}('');
    if (!_success) revert Escrow_TransferFailed();

    emit Withdrawn(msg.sender, _amount);
  }

  /// @inheritdoc IEscrow
  function cancelWithdrawal() external {
    if (withdrawalRequestedAt[msg.sender] == 0) revert Escrow_NoWithdrawalRequested();
    withdrawalRequestedAt[msg.sender] = 0;
    emit WithdrawalCancelled(msg.sender);
  }

  /// @inheritdoc IEscrow
  function requestTransfer(
    address _recipient,
    uint256 _amount
  ) external returns (uint256 _id) {
    if (_recipient == address(0) || _recipient == msg.sender) revert Escrow_InvalidTransferRecipient();
    if (_amount == 0) revert Escrow_ZeroValue();
    if (_transferRequests[msg.sender].id != 0) revert Escrow_TransferAlreadyRequested();
    _checkTransferAllowed(msg.sender, _recipient, _amount);

    _id = ++_lastTransferRequestId;
    _transferRequests[msg.sender] = TransferRequest(_id, _recipient, _amount, block.timestamp);
    emit TransferRequested(msg.sender, _recipient, _id, _amount);
  }

  /// @inheritdoc IEscrow
  function acceptTransfer(
    address _sender,
    uint256 _id
  ) external {
    TransferRequest memory _request = _transferRequests[_sender];
    if (_request.id == 0 || _request.id != _id) revert Escrow_NoTransferRequest();
    if (_request.recipient != msg.sender) revert Escrow_NotTransferRecipient();
    if (block.timestamp < _request.requestedAt + transferCooldownPeriod) revert Escrow_TransferCooldownNotElapsed();
    _checkTransferAllowed(_sender, msg.sender, _request.amount);

    delete _transferRequests[_sender];
    super._update(_sender, msg.sender, _request.amount);
    TRAMPOLINE_FACTORY.ensureDeployed(msg.sender);
  }

  /// @inheritdoc IEscrow
  function cancelTransfer(
    uint256 _id
  ) external {
    if (_id == 0 || _transferRequests[msg.sender].id != _id) revert Escrow_NoTransferRequest();
    _cancelTransfer(msg.sender, _id);
  }

  function _cancelTransfer(
    address _sender,
    uint256 _id
  ) private {
    delete _transferRequests[_sender];
    emit TransferCancelled(_sender, _id);
  }

  // --- Anyone ---

  /// @inheritdoc IEscrow
  function deposit(
    address _subSolver
  ) external payable {
    if (msg.value == 0) revert Escrow_ZeroValue();
    _mint(_subSolver, msg.value);
    TRAMPOLINE_FACTORY.ensureDeployed(_subSolver);
    emit Deposited(_subSolver, msg.value);
  }

  /// @inheritdoc IEscrow
  function withdrawDebits() external {
    uint256 _amount = accumulatedDebits;
    if (_amount == 0) revert Escrow_NothingToWithdraw();
    accumulatedDebits = 0;

    address _admin = defaultAdmin();
    if (_admin == address(0)) revert Escrow_NoAdmin();
    (bool _success,) = _admin.call{value: _amount}('');
    if (!_success) revert Escrow_TransferFailed();

    emit DebitsWithdrawn(_admin, _amount);
  }

  // --- Views ---

  /// @inheritdoc IEscrow
  function transferRequest(
    address _sender
  ) external view returns (TransferRequest memory _request) {
    return _transferRequests[_sender];
  }

  /// @inheritdoc IEscrow
  function effectiveBalance(
    address _subSolver
  ) external view returns (uint256 _effectiveBalance) {
    if (withdrawalRequestedAt[_subSolver] != 0 || _transferRequests[_subSolver].id != 0) return 0;
    _effectiveBalance = balanceOf(_subSolver);
  }

  /// @inheritdoc IEscrow
  function withdrawableBalance() external view returns (uint256 _withdrawableBalance) {
    _withdrawableBalance = accumulatedDebits;
  }
}
