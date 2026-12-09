// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IAccessControl} from '@openzeppelin/contracts/access/IAccessControl.sol';
import {VmSafe} from 'forge-std/Vm.sol';

import {IEscrow} from 'interfaces/IEscrow.sol';

import {EscrowTestBase} from './EscrowTestBase.sol';

contract OperatorActionsTest is EscrowTestBase {
  // --- Debit ---

  function test_debit_reduces_balance() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(op);
    escrow.debit(subSolver, 3 ether, keccak256('revert-tx-hash'));
    assertEq(escrow.balanceOf(subSolver), 7 ether);
    assertEq(escrow.withdrawableBalance(), 3 ether);
  }

  function test_debit_reverts_non_operator() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, OPERATOR_ROLE)
    );
    escrow.debit(subSolver, 1 ether, keccak256('reason'));
  }

  function test_debit_exceeding_balance_debits_remaining_balance() public {
    escrow.deposit{value: 1 ether}(subSolver);
    bytes32 reason = keccak256('reason');

    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 1 ether, 1 ether, reason);
    vm.prank(op);
    escrow.debit(subSolver, 2 ether, reason);

    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.totalSupply(), 0);
    assertEq(escrow.withdrawableBalance(), 1 ether);
    assertInvariant();
  }

  function test_debit_zero_balance_reports_full_shortfall() public {
    bytes32 reason = keccak256('reason');
    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 0, 1 ether, reason);
    vm.prank(op);
    escrow.debit(subSolver, 1 ether, reason);
    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.accumulatedDebits(), 0);
    assertInvariant();
  }

  function test_debit_zero_amount_and_zero_balance_reports_no_collection() public {
    bytes32 reason = keccak256('reason');
    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 0, 0, reason);
    vm.prank(op);
    escrow.debit(subSolver, 0, reason);
    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.accumulatedDebits(), 0);
    assertInvariant();
  }

  function test_debit_exceeding_balance_accumulates_with_prior_debits() public {
    escrow.deposit{value: 5 ether}(subSolver);
    vm.startPrank(op);
    escrow.debit(subSolver, 2 ether, keccak256('first'));

    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 3 ether, type(uint256).max - 3 ether, keccak256('second'));
    escrow.debit(subSolver, type(uint256).max, keccak256('second'));

    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 0, 1 ether, keccak256('third'));
    escrow.debit(subSolver, 1 ether, keccak256('third'));
    vm.stopPrank();

    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.withdrawableBalance(), 5 ether);
    assertInvariant();
  }

  function testFuzz_debit_reports_collected_amount_and_shortfall(
    uint96 _balance,
    uint256 _requested
  ) public {
    vm.deal(address(this), _balance);
    if (_balance != 0) escrow.deposit{value: _balance}(subSolver);
    uint256 _collected = _requested > _balance ? _balance : _requested;
    bytes32 _reason = keccak256('fuzz');
    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, _collected, _requested - _collected, _reason);
    vm.prank(op);
    escrow.debit(subSolver, _requested, _reason);
    assertEq(escrow.balanceOf(subSolver), _balance - _collected);
    assertEq(escrow.accumulatedDebits(), _collected);
    assertInvariant();
  }

  function test_debit_exceeding_balance_while_paused_and_frozen() public {
    escrow.deposit{value: 1 ether}(subSolver);
    vm.startPrank(op);
    escrow.pause();
    escrow.freeze(subSolver);
    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 1 ether, 1 ether, keccak256('incident'));
    escrow.debit(subSolver, 2 ether, keccak256('incident'));
    vm.stopPrank();
    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.accumulatedDebits(), 1 ether);
    assertInvariant();
  }

  function test_debit_exact_full_balance() public {
    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(op);
    escrow.debit(subSolver, 5 ether, keccak256('full'));
    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.withdrawableBalance(), 5 ether);
  }

  function test_debit_zero_amount() public {
    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(op);
    escrow.debit(subSolver, 0, keccak256('zero'));
    assertEq(escrow.balanceOf(subSolver), 5 ether);
  }

  function test_debit_multiple_incremental() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.startPrank(op);
    escrow.debit(subSolver, 3 ether, keccak256('first'));
    escrow.debit(subSolver, 3 ether, keccak256('second'));
    escrow.debit(subSolver, 4 ether, keccak256('third'));
    vm.stopPrank();
    assertEq(escrow.balanceOf(subSolver), 0);
    assertEq(escrow.withdrawableBalance(), 10 ether);
  }

  function test_debit_during_cooldown_reduces_withdrawal_amount() public {
    escrow.deposit{value: 10 ether}(subSolver);

    vm.prank(subSolver);
    escrow.requestWithdrawal();

    vm.prank(op);
    escrow.debit(subSolver, 3 ether, keccak256('revert'));

    vm.warp(block.timestamp + COOLDOWN);
    vm.prank(subSolver);
    escrow.executeWithdrawal();

    assertEq(subSolver.balance, 7 ether);
    assertEq(escrow.withdrawableBalance(), 3 ether);
  }

  function test_debit_after_withdrawal_reports_full_shortfall() public {
    escrow.deposit{value: 10 ether}(subSolver);

    vm.prank(subSolver);
    escrow.requestWithdrawal();

    vm.warp(block.timestamp + COOLDOWN);
    vm.prank(subSolver);
    escrow.executeWithdrawal();

    bytes32 reason = keccak256('late-debit');
    vm.expectEmit(true, false, false, true, address(escrow));
    emit IEscrow.Debited(subSolver, 0, 1 ether, reason);
    vm.prank(op);
    escrow.debit(subSolver, 1 ether, reason);
    assertEq(escrow.withdrawableBalance(), 0);
    assertInvariant();
  }

  // --- Freeze ---

  function test_freeze_blocks_execute_withdrawal() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(subSolver);
    escrow.requestWithdrawal();
    vm.warp(block.timestamp + COOLDOWN);

    vm.prank(op);
    escrow.freeze(subSolver);

    vm.prank(subSolver);
    vm.expectRevert(IEscrow.Escrow_AccountFrozen.selector);
    escrow.executeWithdrawal();
  }

  function test_unfreeze_allows_withdrawal_without_re_requesting() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(subSolver);
    escrow.requestWithdrawal();
    vm.warp(block.timestamp + COOLDOWN);

    vm.prank(op);
    escrow.freeze(subSolver);

    vm.prank(op);
    escrow.unfreeze(subSolver);

    vm.prank(subSolver);
    escrow.executeWithdrawal();
    assertEq(subSolver.balance, 10 ether);
  }

  function test_cancel_withdrawal_allowed_while_frozen() public {
    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(subSolver);
    escrow.requestWithdrawal();

    vm.prank(op);
    escrow.freeze(subSolver);

    vm.prank(subSolver);
    escrow.cancelWithdrawal();
    assertEq(escrow.effectiveBalance(subSolver), 5 ether);
  }

  function test_freeze_reverts_non_operator() public {
    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, OPERATOR_ROLE)
    );
    escrow.freeze(subSolver);
  }

  function test_double_freeze_is_idempotent_no_event() public {
    vm.startPrank(op);
    escrow.freeze(subSolver);
    assertTrue(escrow.frozen(subSolver));

    vm.recordLogs();
    escrow.freeze(subSolver);
    VmSafe.Log[] memory logs = vm.getRecordedLogs();
    assertEq(logs.length, 0);

    assertTrue(escrow.frozen(subSolver));
    vm.stopPrank();
  }

  function test_double_unfreeze_is_idempotent_no_event() public {
    vm.startPrank(op);
    escrow.freeze(subSolver);
    escrow.unfreeze(subSolver);
    assertFalse(escrow.frozen(subSolver));

    vm.recordLogs();
    escrow.unfreeze(subSolver);
    VmSafe.Log[] memory logs = vm.getRecordedLogs();
    assertEq(logs.length, 0);

    assertFalse(escrow.frozen(subSolver));
    vm.stopPrank();
  }

  function test_unfreeze_reverts_non_operator() public {
    vm.prank(op);
    escrow.freeze(subSolver);

    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, OPERATOR_ROLE)
    );
    escrow.unfreeze(subSolver);
  }

  // --- Expanded freeze semantics (transfers) ---

  function test_deposit_to_frozen_address_allowed() public {
    vm.prank(op);
    escrow.freeze(subSolver);

    escrow.deposit{value: 5 ether}(subSolver);
    assertEq(escrow.balanceOf(subSolver), 5 ether);
  }

  function test_debit_frozen_address_allowed() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(op);
    escrow.freeze(subSolver);

    vm.prank(op);
    escrow.debit(subSolver, 3 ether, keccak256('reason'));
    assertEq(escrow.balanceOf(subSolver), 7 ether);
  }

  // --- Events ---

  function test_debit_emits_event() public {
    escrow.deposit{value: 10 ether}(subSolver);
    bytes32 reason = keccak256('revert-tx');

    vm.prank(op);
    vm.expectEmit(true, false, false, true);
    emit IEscrow.Debited(subSolver, 3 ether, 0, reason);
    escrow.debit(subSolver, 3 ether, reason);
  }

  function test_freeze_unfreeze_emits_events() public {
    vm.prank(op);
    vm.expectEmit(true, false, false, false);
    emit IEscrow.Frozen(subSolver);
    escrow.freeze(subSolver);

    vm.prank(op);
    vm.expectEmit(true, false, false, false);
    emit IEscrow.Unfrozen(subSolver);
    escrow.unfreeze(subSolver);
  }
}
