// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';

import {IEscrow} from 'interfaces/IEscrow.sol';

import {EscrowTestBase} from './EscrowTestBase.sol';

contract TransferTest is EscrowTestBase {
  function test_recipient_accepts_transfer_after_delay() public {
    escrow.deposit{value: 10 ether}(subSolver);
    address predicted = factory.addressOf(subSolver2);
    uint256 requestedAt = block.timestamp;
    uint256 readyAt = requestedAt + TRANSFER_COOLDOWN;

    vm.expectEmit(true, true, false, true, address(escrow));
    emit IEscrow.TransferRequested(subSolver, subSolver2, 0, 4 ether);
    uint256 id = _requestTransfer();

    IEscrow.TransferRequest memory request = escrow.transferRequest(subSolver);
    assertEq(request.id, id);
    assertEq(request.recipient, subSolver2);
    assertEq(request.amount, 4 ether);
    assertEq(request.requestedAt, requestedAt);
    assertEq(escrow.balanceOf(subSolver), 10 ether);
    assertEq(escrow.effectiveBalance(subSolver), 0);
    assertEq(escrow.balanceOf(subSolver2), 0);
    assertEq(predicted.code.length, 0);

    vm.warp(readyAt - 1);
    _expectAcceptanceBlocked(id, IEscrow.Escrow_TransferCooldownNotElapsed.selector);

    vm.warp(readyAt);
    vm.expectEmit(true, true, false, true, address(escrow));
    emit IERC20.Transfer(subSolver, subSolver2, 4 ether);
    vm.prank(subSolver2);
    escrow.acceptTransfer(subSolver, id);
    _expectAcceptanceBlocked(id, IEscrow.Escrow_NoTransferRequest.selector);

    assertEq(escrow.transferRequest(subSolver).id, 0);
    assertEq(escrow.balanceOf(subSolver), 6 ether);
    assertEq(escrow.effectiveBalance(subSolver), 6 ether);
    assertEq(escrow.balanceOf(subSolver2), 4 ether);
    assertGt(predicted.code.length, 0);
    assertInvariant();
  }

  function test_only_named_recipient_can_accept_mature_transfer() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 id = _requestTransfer();
    vm.warp(block.timestamp + TRANSFER_COOLDOWN);

    vm.prank(subSolver);
    vm.expectRevert(IEscrow.Escrow_NotTransferRecipient.selector);
    escrow.acceptTransfer(subSolver, id);
  }

  function test_contract_recipient_can_accept_transfer() public {
    TransferRecipient recipient = new TransferRecipient();
    address predicted = factory.addressOf(address(recipient));
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(subSolver);
    uint256 id = escrow.requestTransfer(address(recipient), 4 ether);

    vm.warp(block.timestamp + TRANSFER_COOLDOWN);
    recipient.acceptTransfer(escrow, subSolver, id);

    assertEq(escrow.balanceOf(address(recipient)), 4 ether);
    assertGt(predicted.code.length, 0);
  }

  function test_request_rejects_invalid_recipient_or_amount() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.startPrank(subSolver);
    vm.expectRevert(IEscrow.Escrow_InvalidTransferRecipient.selector);
    escrow.requestTransfer(address(0), 4 ether);
    vm.expectRevert(IEscrow.Escrow_InvalidTransferRecipient.selector);
    escrow.requestTransfer(subSolver, 4 ether);
    vm.expectRevert(IEscrow.Escrow_ZeroValue.selector);
    escrow.requestTransfer(subSolver2, 0);
    vm.expectRevert(IEscrow.Escrow_InsufficientBalance.selector);
    escrow.requestTransfer(subSolver2, 11 ether);
    vm.stopPrank();

    assertEq(escrow.transferRequest(subSolver).id, 0);
  }

  function test_second_request_does_not_replace_pending_transfer() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 id = _requestTransfer();

    vm.prank(subSolver);
    vm.expectRevert(IEscrow.Escrow_TransferAlreadyRequested.selector);
    escrow.requestTransfer(address(this), 3 ether);

    IEscrow.TransferRequest memory request = escrow.transferRequest(subSolver);
    assertEq(request.id, id);
    assertEq(request.recipient, subSolver2);
    assertEq(request.amount, 4 ether);
  }

  function test_sender_can_cancel_transfer_while_paused_and_frozen() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 id = _requestTransfer();
    vm.startPrank(op);
    escrow.pause();
    escrow.freeze(subSolver);
    vm.stopPrank();

    vm.expectEmit(true, true, false, false, address(escrow));
    emit IEscrow.TransferCancelled(subSolver, id);
    vm.prank(subSolver);
    escrow.cancelTransfer(id);

    assertEq(escrow.effectiveBalance(subSolver), 10 ether);
    assertEq(escrow.balanceOf(subSolver2), 0);
  }

  function test_stale_request_cannot_cancel_or_accept_replacement() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 oldId = _requestTransfer();
    vm.prank(subSolver);
    escrow.cancelTransfer(oldId);
    uint256 newId = _requestTransfer();
    vm.warp(block.timestamp + TRANSFER_COOLDOWN);

    vm.prank(subSolver);
    vm.expectRevert(IEscrow.Escrow_NoTransferRequest.selector);
    escrow.cancelTransfer(oldId);
    _expectAcceptanceBlocked(oldId, IEscrow.Escrow_NoTransferRequest.selector);
    assertEq(escrow.transferRequest(subSolver).id, newId);
  }

  function test_request_withdrawal_cancels_outgoing_transfer() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 id = _requestTransfer();

    vm.expectEmit(true, true, false, false, address(escrow));
    emit IEscrow.TransferCancelled(subSolver, id);
    vm.prank(subSolver);
    escrow.requestWithdrawal();
    _expectRequestBlocked(IEscrow.Escrow_WithdrawalPending.selector);

    vm.prank(subSolver);
    escrow.cancelWithdrawal();
    assertEq(escrow.effectiveBalance(subSolver), 10 ether);
  }

  function test_pause_blocks_request_and_acceptance() public {
    escrow.deposit{value: 10 ether}(subSolver);
    vm.prank(op);
    escrow.pause();
    _expectRequestBlocked(IEscrow.Escrow_EnforcedPause.selector);

    vm.prank(op);
    escrow.unpause();
    uint256 id = _requestTransfer();
    vm.warp(block.timestamp + TRANSFER_COOLDOWN);

    vm.prank(op);
    escrow.pause();
    _expectAcceptanceBlocked(id, IEscrow.Escrow_EnforcedPause.selector);

    vm.prank(op);
    escrow.unpause();
    vm.prank(subSolver2);
    escrow.acceptTransfer(subSolver, id);
    assertEq(escrow.balanceOf(subSolver2), 4 ether);
  }

  function test_freeze_blocks_request_and_acceptance_for_both_parties() public {
    escrow.deposit{value: 10 ether}(subSolver);
    address[2] memory parties = [subSolver, subSolver2];
    for (uint256 i = 0; i < parties.length; ++i) {
      vm.prank(op);
      escrow.freeze(parties[i]);
      _expectRequestBlocked(IEscrow.Escrow_AccountFrozen.selector);
      vm.prank(op);
      escrow.unfreeze(parties[i]);
    }

    uint256 id = _requestTransfer();
    vm.warp(block.timestamp + TRANSFER_COOLDOWN);
    for (uint256 i = 0; i < parties.length; ++i) {
      vm.prank(op);
      escrow.freeze(parties[i]);
      _expectAcceptanceBlocked(id, IEscrow.Escrow_AccountFrozen.selector);
      vm.prank(op);
      escrow.unfreeze(parties[i]);
    }

    vm.prank(subSolver2);
    escrow.acceptTransfer(subSolver, id);
    assertEq(escrow.balanceOf(subSolver2), 4 ether);
  }

  function test_recipient_withdrawal_blocks_request_and_acceptance() public {
    escrow.deposit{value: 10 ether}(subSolver);
    escrow.deposit{value: 5 ether}(subSolver2);
    vm.prank(subSolver2);
    escrow.requestWithdrawal();
    _expectRequestBlocked(IEscrow.Escrow_WithdrawalPending.selector);

    vm.prank(subSolver2);
    escrow.cancelWithdrawal();
    uint256 id = _requestTransfer();
    assertEq(escrow.effectiveBalance(subSolver2), 5 ether);
    vm.warp(block.timestamp + TRANSFER_COOLDOWN);

    vm.prank(subSolver2);
    escrow.requestWithdrawal();
    _expectAcceptanceBlocked(id, IEscrow.Escrow_WithdrawalPending.selector);

    vm.startPrank(subSolver2);
    escrow.cancelWithdrawal();
    escrow.acceptTransfer(subSolver, id);
    vm.stopPrank();
    assertEq(escrow.balanceOf(subSolver2), 9 ether);
  }

  function test_pending_transfer_leaves_collateral_available_for_debit() public {
    escrow.deposit{value: 5 ether}(subSolver);
    uint256 id = _requestTransfer();

    vm.prank(op);
    escrow.debit(subSolver, 2 ether, keccak256('penalty'));
    assertEq(escrow.balanceOf(subSolver), 3 ether);
    assertEq(escrow.withdrawableBalance(), 2 ether);

    vm.warp(block.timestamp + TRANSFER_COOLDOWN);
    _expectAcceptanceBlocked(id, IEscrow.Escrow_InsufficientBalance.selector);
    assertEq(escrow.transferRequest(subSolver).id, id);
    assertEq(escrow.balanceOf(subSolver2), 0);
    assertInvariant();
  }

  function test_pending_transfer_uses_current_transfer_delay() public {
    escrow.deposit{value: 10 ether}(subSolver);
    uint256 id = _requestTransfer();
    vm.prank(admin);
    escrow.setTransferCooldownPeriod(1 hours);

    vm.warp(block.timestamp + 1 hours);
    vm.prank(subSolver2);
    escrow.acceptTransfer(subSolver, id);
    assertEq(escrow.balanceOf(subSolver2), 4 ether);
  }

  function _requestTransfer() internal returns (uint256) {
    vm.prank(subSolver);
    return escrow.requestTransfer(subSolver2, 4 ether);
  }

  function _expectRequestBlocked(
    bytes4 _error
  ) internal {
    vm.expectRevert(_error);
    _requestTransfer();
  }

  function _expectAcceptanceBlocked(
    uint256 _id,
    bytes4 _error
  ) internal {
    vm.prank(subSolver2);
    vm.expectRevert(_error);
    escrow.acceptTransfer(subSolver, _id);
  }
}

contract TransferRecipient {
  function acceptTransfer(
    IEscrow _escrow,
    address _sender,
    uint256 _id
  ) external {
    _escrow.acceptTransfer(_sender, _id);
  }
}
