// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IAccessControl} from '@openzeppelin/contracts/access/IAccessControl.sol';
import {
  IAccessControlDefaultAdminRules
} from '@openzeppelin/contracts/access/extensions/IAccessControlDefaultAdminRules.sol';

import {IEscrow} from 'interfaces/IEscrow.sol';

import {EscrowTestBase} from './EscrowTestBase.sol';
import {Escrow} from 'contracts/Escrow.sol';
import {TrampolineFactory} from 'contracts/TrampolineFactory.sol';

contract AccessControlTest is EscrowTestBase {
  // --- Constructor ---

  function test_constructor_sets_roles() public view {
    assertTrue(escrow.hasRole(ADMIN_ROLE, admin));
    assertTrue(escrow.hasRole(OPERATOR_ROLE, op));
    assertEq(escrow.defaultAdmin(), admin);
    assertEq(escrow.defaultAdminDelay(), ADMIN_TRANSFER_DELAY);
    assertEq(escrow.cooldownPeriod(), COOLDOWN);
    assertEq(escrow.transferCooldownPeriod(), TRANSFER_COOLDOWN);
    assertEq(address(escrow.TRAMPOLINE_FACTORY()), address(factory));
  }

  function test_constructor_reverts_zero_admin() public {
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControlDefaultAdminRules.AccessControlInvalidDefaultAdmin.selector, address(0))
    );
    new Escrow(
      ADMIN_TRANSFER_DELAY,
      address(0),
      op,
      _soloSubmitters(submitter),
      COOLDOWN,
      TRANSFER_COOLDOWN,
      makeAddr('settlement'),
      'BYOS Escrow',
      'BYOS'
    );
  }

  function test_constructor_reverts_zero_settlement() public {
    vm.expectRevert(IEscrow.Escrow_ZeroAddress.selector);
    new Escrow(
      ADMIN_TRANSFER_DELAY,
      admin,
      op,
      _soloSubmitters(submitter),
      COOLDOWN,
      TRANSFER_COOLDOWN,
      address(0),
      'BYOS Escrow',
      'BYOS'
    );
  }

  function test_constructor_accepts_max_cooldown_period() public {
    Escrow e = new Escrow(
      ADMIN_TRANSFER_DELAY,
      admin,
      op,
      _soloSubmitters(submitter),
      30 days,
      TRANSFER_COOLDOWN,
      makeAddr('settlement'),
      'BYOS Escrow',
      'BYOS'
    );
    assertEq(e.cooldownPeriod(), 30 days);
  }

  function test_constructor_reverts_when_cooldown_period_too_long() public {
    vm.expectRevert(IEscrow.Escrow_CooldownPeriodTooLong.selector);
    new Escrow(
      ADMIN_TRANSFER_DELAY,
      admin,
      op,
      _soloSubmitters(submitter),
      30 days + 1,
      TRANSFER_COOLDOWN,
      makeAddr('settlement'),
      'BYOS Escrow',
      'BYOS'
    );
  }

  // --- Admin functions ---

  function test_set_cooldown_period() public {
    vm.prank(admin);
    escrow.setCooldownPeriod(7 days);
    assertEq(escrow.cooldownPeriod(), 7 days);
  }

  function test_set_transfer_cooldown_is_independent_of_withdrawal_cooldown() public {
    vm.expectEmit(false, false, false, true, address(escrow));
    emit IEscrow.TransferCooldownPeriodUpdated(TRANSFER_COOLDOWN, 30 days);
    vm.prank(admin);
    escrow.setTransferCooldownPeriod(30 days);
    assertEq(escrow.transferCooldownPeriod(), 30 days);
    assertEq(escrow.cooldownPeriod(), COOLDOWN);
  }

  function test_transfer_cooldown_requires_nonzero_bounded_value() public {
    uint256[2] memory invalidPeriods = [uint256(0), 30 days + 1];
    address settlement = makeAddr('settlement');
    address[] memory submitters = _soloSubmitters(submitter);
    for (uint256 i = 0; i < invalidPeriods.length; ++i) {
      uint256 period = invalidPeriods[i];
      vm.expectRevert(IEscrow.Escrow_InvalidTransferCooldownPeriod.selector);
      new Escrow(ADMIN_TRANSFER_DELAY, admin, op, submitters, COOLDOWN, period, settlement, 'BYOS Escrow', 'BYOS');

      vm.prank(admin);
      vm.expectRevert(IEscrow.Escrow_InvalidTransferCooldownPeriod.selector);
      escrow.setTransferCooldownPeriod(period);
    }
  }

  function test_operator_cannot_change_transfer_cooldown() public {
    vm.prank(op);
    vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, op, ADMIN_ROLE));
    escrow.setTransferCooldownPeriod(1 hours);
  }

  function test_grant_operator_role() public {
    address newOp = makeAddr('newOp');
    vm.prank(admin);
    escrow.grantRole(OPERATOR_ROLE, newOp);
    assertTrue(escrow.hasRole(OPERATOR_ROLE, newOp));

    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(newOp);
    escrow.debit(subSolver, 1 ether, keccak256('test'));
    assertEq(escrow.balanceOf(subSolver), 4 ether);
  }

  function test_revoke_operator_role() public {
    vm.prank(admin);
    escrow.revokeRole(OPERATOR_ROLE, op);
    assertFalse(escrow.hasRole(OPERATOR_ROLE, op));

    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(op);
    vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, op, OPERATOR_ROLE));
    escrow.debit(subSolver, 1 ether, keccak256('reason'));
  }

  function test_begin_accept_admin_transfer() public {
    address newAdmin = makeAddr('newAdmin');

    vm.prank(admin);
    escrow.beginDefaultAdminTransfer(newAdmin);

    vm.prank(newAdmin);
    vm.expectRevert();
    escrow.acceptDefaultAdminTransfer();

    vm.warp(block.timestamp + ADMIN_TRANSFER_DELAY + 1);

    vm.prank(newAdmin);
    escrow.acceptDefaultAdminTransfer();

    assertEq(escrow.defaultAdmin(), newAdmin);
    assertFalse(escrow.hasRole(ADMIN_ROLE, admin));

    vm.prank(newAdmin);
    escrow.setCooldownPeriod(2 days);
    assertEq(escrow.cooldownPeriod(), 2 days);
  }

  function test_cancel_admin_transfer() public {
    address newAdmin = makeAddr('newAdmin');

    vm.prank(admin);
    escrow.beginDefaultAdminTransfer(newAdmin);

    vm.prank(admin);
    escrow.cancelDefaultAdminTransfer();

    vm.warp(block.timestamp + ADMIN_TRANSFER_DELAY + 1);
    vm.prank(newAdmin);
    vm.expectRevert();
    escrow.acceptDefaultAdminTransfer();

    assertEq(escrow.defaultAdmin(), admin);
  }

  function test_begin_admin_transfer_reverts_non_admin() public {
    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, ADMIN_ROLE)
    );
    escrow.beginDefaultAdminTransfer(subSolver);
  }

  function test_setCooldownPeriod_accepts_max_cooldown_period() public {
    vm.prank(admin);
    escrow.setCooldownPeriod(30 days);
    assertEq(escrow.cooldownPeriod(), 30 days);
  }

  function test_setCooldownPeriod_reverts_when_period_too_long() public {
    vm.prank(admin);
    vm.expectRevert(IEscrow.Escrow_CooldownPeriodTooLong.selector);
    escrow.setCooldownPeriod(30 days + 1);
  }

  function test_setCooldownPeriod_reverts_non_admin() public {
    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, ADMIN_ROLE)
    );
    escrow.setCooldownPeriod(0);
  }

  function test_non_admin_cannot_grant_roles() public {
    vm.prank(subSolver);
    vm.expectRevert(
      abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, subSolver, ADMIN_ROLE)
    );
    escrow.grantRole(OPERATOR_ROLE, subSolver);
  }

  function test_revoke_operator_bricks_operator_functions() public {
    vm.prank(admin);
    escrow.revokeRole(OPERATOR_ROLE, op);

    escrow.deposit{value: 5 ether}(subSolver);
    vm.prank(op);
    vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, op, OPERATOR_ROLE));
    escrow.debit(subSolver, 1 ether, keccak256('reason'));
  }

  function test_old_admin_loses_access_after_transfer() public {
    address newAdmin = makeAddr('newAdmin');

    vm.prank(admin);
    escrow.beginDefaultAdminTransfer(newAdmin);
    vm.warp(block.timestamp + ADMIN_TRANSFER_DELAY + 1);
    vm.prank(newAdmin);
    escrow.acceptDefaultAdminTransfer();

    vm.prank(admin);
    vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, admin, ADMIN_ROLE));
    escrow.setCooldownPeriod(99);

    vm.prank(newAdmin);
    escrow.setCooldownPeriod(2 days);
    assertEq(escrow.cooldownPeriod(), 2 days);
  }

  // --- Events ---

  function test_setCooldownPeriod_emits_event() public {
    vm.prank(admin);
    vm.expectEmit(false, false, false, true);
    emit IEscrow.CooldownPeriodUpdated(COOLDOWN, 7 days);
    escrow.setCooldownPeriod(7 days);
  }
}
