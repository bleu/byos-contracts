// SPDX-License-Identifier: LGPL-3.0-or-later
pragma solidity ^0.8.28;

import {IERC5267} from '@openzeppelin/contracts/interfaces/IERC5267.sol';

import {ITrampolineFactory} from 'interfaces/ITrampolineFactory.sol';

import {Trampoline} from 'contracts/Trampoline.sol';

contract TrampolineFactory is ITrampolineFactory {
  /// @inheritdoc ITrampolineFactory
  address public immutable SETTLEMENT;

  /// @inheritdoc ITrampolineFactory
  address public immutable ESCROW;

  /// @dev Frozen chain ID used by instance deployment, address prediction, and domain introspection.
  uint256 private immutable _CHAIN_ID;

  /**
   * @notice Sets the settlement contract and the EIP-712 domain (name "BYOS", version "0.1")
   * @dev The deployer is recorded as the Escrow whose SUBMITTER_ROLE gates instance
   * execution; in production the Escrow deploys the factory from its constructor
   * @param _settlement GPv2Settlement address for this chain
   */
  constructor(
    address _settlement
  ) {
    SETTLEMENT = _settlement;
    ESCROW = msg.sender;
    _CHAIN_ID = block.chainid;
  }

  /// @inheritdoc ITrampolineFactory
  function ensureDeployed(
    address _subSolver
  ) external returns (address _instance) {
    _instance = addressOf(_subSolver);
    if (_instance.code.length == 0) {
      new Trampoline{salt: bytes32(uint256(uint160(_subSolver)))}(_subSolver, SETTLEMENT, _CHAIN_ID, ESCROW);
      emit TrampolineDeployed(_subSolver, _instance);
    }
  }

  /// @inheritdoc IERC5267
  function eip712Domain()
    public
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

  /// @inheritdoc ITrampolineFactory
  function addressOf(
    address _subSolver
  ) public view returns (address _trampoline) {
    bytes32 _initCodeHash =
      keccak256(abi.encodePacked(type(Trampoline).creationCode, abi.encode(_subSolver, SETTLEMENT, _CHAIN_ID, ESCROW)));
    _trampoline = address(
      uint160(
        uint256(
          keccak256(abi.encodePacked(bytes1(0xff), address(this), bytes32(uint256(uint160(_subSolver))), _initCodeHash))
        )
      )
    );
  }
}
