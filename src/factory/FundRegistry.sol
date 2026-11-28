// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundManager} from "../fund/FundManager.sol";
import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";

interface IRegistryShare {
    function totalSupply() external view returns (uint256);
}

/// @notice Discovery and lifecycle metadata for independent FundKit deployments.
/// @dev Status is an auditable registry label. The manager's controls enforce operations.
contract FundRegistry {
    enum Status {
        Unknown,
        Configuring,
        Active,
        WindDown,
        Closed
    }

    struct Fund {
        address share;
        address manager;
        address settlementAsset;
        address compliance;
        address identity;
        address navOracle;
        address custodyOracle;
        address queue;
        address freeze;
        address forced;
        address roles;
        address guardian;
        address timelock;
        address documents;
        address proofs;
        bytes32 offeringHash;
        Status status;
    }

    address public immutable factory;
    mapping(bytes32 => Fund) private _funds;
    mapping(address => bytes32) public idOfShare;
    mapping(address => bytes32) public idOfManager;
    bytes32[] private _ids;

    error Unauthorized();
    error InvalidFund();
    error InvalidTransition();

    event FundRegistered(bytes32 indexed id, address indexed share, address indexed manager);
    event StatusChanged(bytes32 indexed id, Status previous, Status current, bytes32 indexed referenceHash);
    event OfferingUpdated(bytes32 indexed id, bytes32 previous, bytes32 current);

    constructor(address factory_) {
        if (factory_ == address(0)) revert InvalidFund();
        factory = factory_;
    }

    function exists(bytes32 id) public view returns (bool) {
        return _funds[id].status != Status.Unknown;
    }

    function register(bytes32 id, Fund calldata fund) external {
        if (msg.sender != factory) revert Unauthorized();
        if (
            id == bytes32(0) || exists(id) || fund.status != Status.Configuring || fund.share.code.length == 0
                || fund.manager.code.length == 0 || fund.timelock.code.length == 0
                || fund.offeringHash == bytes32(0) || idOfShare[fund.share] != bytes32(0)
                || idOfManager[fund.manager] != bytes32(0)
        ) revert InvalidFund();
        _funds[id] = fund;
        idOfShare[fund.share] = id;
        idOfManager[fund.manager] = id;
        _ids.push(id);
        emit FundRegistered(id, fund.share, fund.manager);
    }

    function getFund(bytes32 id) external view returns (Fund memory) {
        if (!exists(id)) revert InvalidFund();
        return _funds[id];
    }

    function count() external view returns (uint256) {
        return _ids.length;
    }

    function idAt(uint256 index) external view returns (bytes32) {
        return _ids[index];
    }

    function setStatus(bytes32 id, Status status, bytes32 ref) external {
        Fund storage f = _funds[id];
        if (msg.sender != f.timelock) revert Unauthorized();
        Status old = f.status;
        if (ref == bytes32(0) || uint8(status) != uint8(old) + 1) revert InvalidTransition();
        FundManager manager = FundManager(f.manager);
        if (status == Status.Active) {
            if (manager.paused()) revert InvalidTransition();
            // Requires a usable NAV and fresh custody report, even for a zero-size preview.
            FundKitTypes.NavData memory nav = manager.navForFees();
            if (nav.nav1e18 == 0) revert InvalidTransition();
        } else if (status == Status.WindDown) {
            if (manager.subscriptionsOpen()) revert InvalidTransition();
        } else if (status == Status.Closed) {
            if (
                !manager.paused() || IRegistryShare(f.share).totalSupply() != 0
                    || manager.totalEscrowAssets() != 0 || manager.totalEscrowShares() != 0
            ) revert InvalidTransition();
        } else {
            revert InvalidTransition();
        }
        f.status = status;
        emit StatusChanged(id, old, status, ref);
    }

    function setOfferingHash(bytes32 id, bytes32 hash) external {
        Fund storage f = _funds[id];
        if (msg.sender != f.timelock) revert Unauthorized();
        if (hash == bytes32(0) || f.status == Status.Closed) revert InvalidFund();
        bytes32 old = f.offeringHash;
        f.offeringHash = hash;
        emit OfferingUpdated(id, old, hash);
    }
}
