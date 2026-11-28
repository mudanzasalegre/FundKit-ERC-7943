// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ComplianceModule} from "../compliance/ComplianceModule.sol";

interface IProfileShare {
    function fundManager() external view returns (address);
}

interface IProfileManager {
    function paused() external view returns (bool);
}

/// @notice Versioned policy parameters supported by an externally supplied legal memorandum.
/// @dev No jurisdiction's law is encoded by default. Individual identity/account overrides remain explicit.
contract JurisdictionProfiles {
    struct Tier {
        uint8 tier;
        uint256 holdingCap;
        uint256 dailyOutCap;
    }

    struct Profile {
        uint16 jurisdiction;
        uint32 version;
        uint256 policy;
        bytes32 legalMemoHash;
        bytes32 documentationHash;
        bool exists;
    }

    address public immutable governance;
    mapping(bytes32 => Profile) public profiles;
    mapping(bytes32 => uint16[]) private _blocked;
    mapping(bytes32 => Tier[]) private _tiers;
    mapping(address => bytes32) public appliedProfile;

    error Unauthorized();
    error InvalidProfile();
    event ProfilePublished(bytes32 indexed id, uint16 jurisdiction, uint32 version, bytes32 legalMemoHash);
    event ProfileApplied(address indexed compliance, bytes32 indexed previous, bytes32 indexed current);

    constructor(address governance_) {
        if (governance_ == address(0)) revert InvalidProfile();
        governance = governance_;
    }

    modifier onlyGovernance() {
        if (msg.sender != governance) revert Unauthorized();
        _;
    }

    function publish(
        uint16 jurisdiction,
        uint32 version,
        uint256 policy,
        bytes32 legalMemoHash,
        bytes32 documentationHash,
        uint16[] calldata blocked,
        Tier[] calldata tiers
    ) external onlyGovernance returns (bytes32 id) {
        if (
            jurisdiction == 0 || version == 0 || legalMemoHash == bytes32(0)
                || documentationHash == bytes32(0) || blocked.length > 64 || tiers.length > 64
                || policy >> 137 != 0
        ) revert InvalidProfile();
        id = keccak256(abi.encode(jurisdiction, version));
        if (profiles[id].exists) revert InvalidProfile();
        profiles[id] = Profile(jurisdiction, version, policy, legalMemoHash, documentationHash, true);
        for (uint256 i; i < blocked.length; ++i) {
            if (blocked[i] == 0 || (i != 0 && blocked[i] <= blocked[i - 1])) revert InvalidProfile();
            _blocked[id].push(blocked[i]);
        }
        for (uint256 i; i < tiers.length; ++i) {
            if (tiers[i].tier == 255 || (i != 0 && tiers[i].tier <= tiers[i - 1].tier)) {
                revert InvalidProfile();
            }
            _tiers[id].push(tiers[i]);
        }
        emit ProfilePublished(id, jurisdiction, version, legalMemoHash);
    }

    function blockedJurisdictions(bytes32 id) external view returns (uint16[] memory) {
        return _blocked[id];
    }

    function tierCaps(bytes32 id) external view returns (Tier[] memory) {
        return _tiers[id];
    }

    function applyProfile(address complianceAddress, bytes32 id) external onlyGovernance {
        Profile memory profile = profiles[id];
        ComplianceModule compliance = ComplianceModule(complianceAddress);
        if (!profile.exists || compliance.owner() != governance || !compliance.operator(address(this))) {
            revert InvalidProfile();
        }
        address manager = IProfileShare(compliance.shareToken()).fundManager();
        if (!IProfileManager(manager).paused()) revert InvalidProfile();
        bytes32 previous = appliedProfile[complianceAddress];
        appliedProfile[complianceAddress] = id;
        uint16[] storage oldBlocked = _blocked[previous];
        Tier[] storage oldTiers = _tiers[previous];
        for (uint256 i; i < oldBlocked.length; ++i) compliance.setJurisdictionBlocked(oldBlocked[i], false);
        for (uint256 i; i < oldTiers.length; ++i) {
            compliance.setTierHoldingCap(oldTiers[i].tier, 0);
            compliance.setTierDailyOutCap(oldTiers[i].tier, 0);
        }
        uint16[] storage blocked = _blocked[id];
        Tier[] storage tiers = _tiers[id];
        for (uint256 i; i < blocked.length; ++i) compliance.setJurisdictionBlocked(blocked[i], true);
        for (uint256 i; i < tiers.length; ++i) {
            compliance.setTierHoldingCap(tiers[i].tier, tiers[i].holdingCap);
            compliance.setTierDailyOutCap(tiers[i].tier, tiers[i].dailyOutCap);
        }
        compliance.setPolicy(profile.policy);
        emit ProfileApplied(complianceAddress, previous, id);
    }
}
