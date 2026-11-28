// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundRegistry} from "./FundRegistry.sol";
import {FundManager} from "../fund/FundManager.sol";
import {CompliantFundShare} from "../core/CompliantFundShare.sol";
import {RoleManager} from "../access/RoleManager.sol";
import {ComplianceModule} from "../compliance/ComplianceModule.sol";
import {IdentityAttestation} from "../compliance/IdentityAttestation.sol";
import {FreezeManager} from "../control/FreezeManager.sol";
import {ForcedTransferController} from "../control/ForcedTransferController.sol";
import {NavOracle} from "../oracle/NavOracle.sol";
import {CustodyOracle} from "../oracle/CustodyOracle.sol";
import {SettlementQueue} from "../settlement/SettlementQueue.sol";
import {MultisigGuardian} from "../governance/MultisigGuardian.sol";
import {TimelockController} from "../governance/TimelockController.sol";
import {DocumentRegistry} from "../registry/DocumentRegistry.sol";
import {ProofRegistry} from "../registry/ProofRegistry.sol";
import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";

interface ITwoStepOwner {
    function transferOwnership(address newOwner) external;
    function acceptOwnership() external;
}

/// @notice Atomic EIP-1167 deployment; each fund receives isolated storage and governance.
/// @dev Implementations are immutable references, not upgradeable proxies. Verify their code hashes before use.
contract FundFactory {
    struct Templates {
        address share;
        address manager;
        address compliance;
        address identity;
        address nav;
        address custody;
        address queue;
        address freeze;
        address forced;
        address roles;
        address guardian;
        address timelock;
        address documents;
        address proofs;
    }

    struct Config {
        string name;
        string symbol;
        address settlementAsset;
        address navSigner;
        address custodySigner;
        address identitySigner;
        address feeRecipient;
        address[] guardians;
        uint16 threshold;
        uint64 governanceDelay;
        uint32 navMaxAge;
        uint64 custodyMaxAge;
        uint8 mode;
        uint16 subscriptionFeeBps;
        uint16 redemptionFeeBps;
        uint64 maturity;
        bytes32 offeringHash;
    }

    Templates public templates;
    FundRegistry public immutable registry;
    address public immutable creator;
    bool private _creating;

    error Unauthorized();
    error InvalidConfiguration();
    error CloneFailed();
    event FundCreated(bytes32 indexed id, address indexed share, address indexed manager, address timelock);

    constructor(Templates memory t, address creator_) {
        if (creator_ == address(0)) revert InvalidConfiguration();
        address[14] memory implementations = [
            t.share,
            t.manager,
            t.compliance,
            t.identity,
            t.nav,
            t.custody,
            t.queue,
            t.freeze,
            t.forced,
            t.roles,
            t.guardian,
            t.timelock,
            t.documents,
            t.proofs
        ];
        for (uint256 i; i < implementations.length; ++i) {
            if (implementations[i].code.length == 0) revert InvalidConfiguration();
        }
        templates = t;
        creator = creator_;
        registry = new FundRegistry(address(this));
    }

    function predictId(bytes32 salt) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), salt));
    }

    function createFund(bytes32 salt, Config calldata c) external returns (bytes32 id) {
        if (msg.sender != creator || _creating) revert Unauthorized();
        _validate(c);
        id = predictId(salt);
        if (registry.exists(id)) revert InvalidConfiguration();
        _creating = true;
        Templates memory t = templates;
        FundRegistry.Fund memory f;
        f.share = _clone(t.share);
        f.manager = _clone(t.manager);
        f.compliance = _clone(t.compliance);
        f.identity = _clone(t.identity);
        f.navOracle = _clone(t.nav);
        f.custodyOracle = _clone(t.custody);
        f.queue = _clone(t.queue);
        f.freeze = _clone(t.freeze);
        f.forced = _clone(t.forced);
        f.roles = _clone(t.roles);
        f.guardian = _clone(t.guardian);
        f.timelock = _clone(t.timelock);
        f.documents = _clone(t.documents);
        f.proofs = _clone(t.proofs);
        f.settlementAsset = c.settlementAsset;
        f.offeringHash = c.offeringHash;
        f.status = FundRegistry.Status.Configuring;
        _configure(f, c);
        _handover(f, c.governanceDelay, id);
        registry.register(id, f);
        _creating = false;
        emit FundCreated(id, f.share, f.manager, f.timelock);
    }

    function _validate(Config calldata c) private view {
        if (
            bytes(c.name).length == 0 || bytes(c.name).length > 96 || bytes(c.symbol).length == 0
                || bytes(c.symbol).length > 16 || c.settlementAsset.code.length == 0
                || c.navSigner == address(0) || c.custodySigner == address(0)
                || c.identitySigner == address(0) || c.feeRecipient == address(0) || c.threshold < 2
                || c.threshold > c.guardians.length || c.guardians.length > 32 || c.governanceDelay < 1 days
                || c.governanceDelay > 30 days || c.navMaxAge == 0 || c.custodyMaxAge == 0 || c.mode > 1
                || c.subscriptionFeeBps > 1_000 || c.redemptionFeeBps > 1_000
                || (c.maturity != 0 && c.maturity <= block.timestamp) || c.offeringHash == bytes32(0)
        ) {
            revert InvalidConfiguration();
        }
    }

    function _configure(FundRegistry.Fund memory f, Config calldata c) private {
        RoleManager roles = RoleManager(f.roles);
        roles.initialize(address(this));
        bytes32 guardianRole = keccak256("GUARDIAN");
        roles.setRoleAcceptanceRequired(guardianRole, false);
        roles.grantRole(guardianRole, f.guardian);
        roles.setRoleAcceptanceRequired(guardianRole, true);

        address[] memory consumers = new address[](1);
        consumers[0] = f.forced;
        MultisigGuardian(payable(f.guardian)).initializeWithConsumers(c.guardians, c.threshold, consumers);
        address[] memory proposers = new address[](2);
        proposers[0] = address(this);
        proposers[1] = f.guardian;
        address[] memory executors = new address[](1); // zero means open execution of READY operations only.
        TimelockController(payable(f.timelock)).initialize(0, proposers, executors, address(this));

        ComplianceModule compliance = ComplianceModule(f.compliance);
        compliance.initialize(address(this), f.share);
        IdentityAttestation identity = IdentityAttestation(f.identity);
        identity.initialize(address(this));
        identity.setProviderSigner(1, c.identitySigner);
        // Service address: no PII, tier 255, allowlisted, maximum representable expiry.
        uint256 serviceIdentity =
            (uint256(255) << 16) | (uint256(1) << 24) | (uint256(type(uint40).max) << 56);
        identity.adminSetIdentity(f.manager, FundKitTypes.PackedIdentity(serviceIdentity));
        compliance.setIdentityAttestation(f.identity);
        compliance.setPolicy(7 | (uint256(1) << 136));
        NavOracle(f.navOracle).initialize(address(this), c.navSigner);
        CustodyOracle(f.custodyOracle).initialize(address(this), c.custodySigner, c.custodyMaxAge);
        SettlementQueue(f.queue).initialize(address(this), f.manager);
        FreezeManager(f.freeze).initialize(f.share, address(this));
        ForcedTransferController(f.forced).initialize(f.share, address(this), f.guardian, true);
        DocumentRegistry(f.documents).initialize(address(this));
        ProofRegistry(f.proofs).initialize(address(this), f.roles);

        CompliantFundShare.InitParams memory p = CompliantFundShare.InitParams({
            name: c.name,
            symbol: c.symbol,
            decimals: 18,
            owner: address(this),
            roleManager: f.roles,
            fundManager: f.manager,
            compliance: f.compliance,
            freeze: f.freeze,
            forced: f.forced,
            navOracle: f.navOracle,
            custodyOracle: f.custodyOracle,
            yieldModule: address(0),
            settlementQueue: f.queue,
            proofRegistry: f.proofs,
            documentRegistry: f.documents,
            guardian: f.guardian
        });
        CompliantFundShare(f.share).initialize(p);
        FundManager manager = FundManager(f.manager);
        manager.initialize(
            address(this),
            c.settlementAsset,
            f.share,
            f.navOracle,
            f.queue,
            f.custodyOracle,
            f.manager,
            c.feeRecipient,
            c.mode
        );
        manager.setNavFreshness(c.navMaxAge);
        manager.setCustodyFreshness(true, c.custodyMaxAge);
        manager.setFees(c.subscriptionFeeBps, c.redemptionFeeBps);
        manager.setSubscriptionPolicy(false, c.maturity);
        manager.setPaused(true);
    }

    function _handover(FundRegistry.Fund memory f, uint64 delay, bytes32 id) private {
        address[12] memory modules = [
            f.share,
            f.manager,
            f.compliance,
            f.identity,
            f.navOracle,
            f.custodyOracle,
            f.queue,
            f.freeze,
            f.forced,
            f.roles,
            f.documents,
            f.proofs
        ];
        address[] memory targets = new address[](13);
        uint256[] memory values = new uint256[](13);
        bytes[] memory calls = new bytes[](13);
        for (uint256 i; i < modules.length; ++i) {
            ITwoStepOwner(modules[i]).transferOwnership(f.timelock);
            targets[i] = modules[i];
            calls[i] = abi.encodeCall(ITwoStepOwner.acceptOwnership, ());
        }
        targets[12] = f.timelock;
        calls[12] = abi.encodeCall(TimelockController.updateMinDelay, (delay));
        TimelockController timelock = TimelockController(payable(f.timelock));
        timelock.scheduleBatch(targets, values, calls, bytes32(0), id, 0);
        timelock.executeBatch(targets, values, calls, bytes32(0), id);
        timelock.revokeRole(timelock.PROPOSER_ROLE(), address(this));
        timelock.revokeRole(timelock.CANCELLER_ROLE(), address(this));
        timelock.revokeRole(timelock.TIMELOCK_ADMIN_ROLE(), address(this));
    }

    function _clone(address implementation) private returns (address instance) {
        bytes memory creationCode = abi.encodePacked(
            hex"3d602d80600a3d3981f3",
            hex"363d3d373d3d3d363d73",
            bytes20(implementation),
            hex"5af43d82803e903d91602b57fd5bf3"
        );
        // The allocated byte array contains the complete 55-byte EIP-1167 creation code.
        assembly ("memory-safe") { instance := create(0, add(creationCode, 0x20), mload(creationCode)) }
        if (instance == address(0)) revert CloneFailed();
    }
}
