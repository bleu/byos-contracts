// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IEscrow} from 'interfaces/IEscrow.sol';

import {EscrowTestBase} from './EscrowTestBase.sol';

contract ERC20Test is EscrowTestBase {
  function test_erc20_total_supply_tracks_deposits_and_withdrawals() public {
    assertEq(escrow.totalSupply(), 0);

    escrow.deposit{value: 10 ether}(subSolver);
    assertEq(escrow.totalSupply(), 10 ether);

    escrow.deposit{value: 5 ether}(subSolver2);
    assertEq(escrow.totalSupply(), 15 ether);

    // Debit reduces totalSupply
    vm.prank(op);
    escrow.debit(subSolver, 3 ether, keccak256('reason'));
    assertEq(escrow.totalSupply(), 12 ether);

    // Withdrawal reduces totalSupply
    vm.prank(subSolver2);
    escrow.requestWithdrawal();
    vm.warp(block.timestamp + COOLDOWN);
    vm.prank(subSolver2);
    escrow.executeWithdrawal();
    assertEq(escrow.totalSupply(), 7 ether);

    assertInvariant();
  }

  function test_erc20_transfers_require_the_delayed_transfer_interface() public {
    escrow.deposit{value: 10 ether}(subSolver);

    vm.startPrank(subSolver);
    vm.expectRevert(IEscrow.Escrow_TransferRequestRequired.selector);
    escrow.transfer(subSolver2, 3 ether);
    vm.expectRevert(IEscrow.Escrow_ApprovalUnsupported.selector);
    escrow.approve(subSolver2, 5 ether);
    vm.stopPrank();

    vm.prank(subSolver2);
    vm.expectRevert();
    escrow.transferFrom(subSolver, subSolver2, 3 ether);

    assertEq(escrow.balanceOf(subSolver), 10 ether);
    assertEq(escrow.balanceOf(subSolver2), 0);
  }
}
