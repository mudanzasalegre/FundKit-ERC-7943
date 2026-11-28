// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";

import {Math512} from "../libraries/Math512.sol";

import {IFundManager} from "../interfaces/fundkit/IFundManager.sol";
import {IMintBurnShare} from "../interfaces/fundkit/IMintBurnShare.sol";
import {INavOracle} from "../interfaces/fundkit/INavOracle.sol";
import {ICustodyOracle} from "../interfaces/fundkit/ICustodyOracle.sol";
import {ISettlementQueue} from "../interfaces/fundkit/ISettlementQueue.sol";

/// @notice Minimal ERC20 interface for settlement asset + share token transfers (for queued escrow).
interface IERC20Like {
    function decimals() external view returns (uint8);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);

    function transfer(address to, uint256 amount) external returns (bool);

    function transferFrom(address owner, address to, uint256 amount) external returns (bool);
}

interface IERC20PermitLike {
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

interface INavPause {
    function paused() external view returns (bool);
}

interface ISharePolicy {
    function canSend(address account) external view returns (bool);
    function canReceive(address account) external view returns (bool);
    function fundOpsPaused() external view returns (bool);
    function oraclePaused() external view returns (bool);
    function yieldModule() external view returns (address);
}

/// @notice FundManager for ERC7943-FundKit.
/// @dev
/// - mode: 0 INSTANT, 1 QUEUED
/// - INSTANT: deposit/redeem executes immediately using latest NAV.
/// - QUEUED: requestDeposit/requestRedeem escrows assets/shares and creates request in SettlementQueue;
///           backoffice finalizes via processDeposit/processRedeem.
/// - Fees in bps (0..10_000).
/// - Uses NAV Oracle (price of one whole share in whole settlement tokens, scaled by 1e18).
/// - Optional custody freshness check.
contract FundManager is IFundManager {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error FundManager_AlreadyInitialized();
    error FundManager_InvalidAddress();
    error FundManager_InvalidMode();
    error FundManager_InvalidParam();
    error FundManager_Paused();
    error FundManager_StaleNAV();
    error FundManager_CustodyNotFresh();
    error FundManager_InsufficientLiquidity(uint256 needed, uint256 available);
    error FundManager_PermitFailed();
    error FundManager_RequestKindMismatch();
    error FundManager_RequestNotCancelable();
    error FundManager_NotRequestPayer();
    error FundManager_NotRequestOwner();
    error FundManager_Slippage();

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);

    event ModeUpdated(uint8 indexed mode);
    event Paused(bool paused);

    event TreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);
    event FeeRecipientUpdated(address indexed oldRecipient, address indexed newRecipient);
    event FeesUpdated(uint16 subscriptionFeeBps, uint16 redemptionFeeBps);

    event NavOracleUpdated(address indexed oldOracle, address indexed newOracle);
    event SettlementQueueUpdated(address indexed oldQueue, address indexed newQueue);
    event CustodyOracleUpdated(address indexed oldOracle, address indexed newOracle);
    event CustodyFreshnessUpdated(bool enforceFreshness, uint64 maxAgeSeconds);
    event NavFreshnessUpdated(uint32 maxNavAgeSeconds);

    event DepositInstant(
        address indexed payer,
        address indexed receiver,
        uint256 assetsIn,
        uint256 fee,
        uint256 sharesOut,
        uint256 nav1e18
    );
    event RedeemInstant(
        address indexed caller,
        address indexed owner,
        address indexed receiver,
        uint256 sharesIn,
        uint256 fee,
        uint256 assetsOut,
        uint256 nav1e18
    );

    event DepositRequested(
        uint256 indexed requestId,
        address indexed payer,
        address indexed receiver,
        uint256 assets,
        uint256 minSharesOut,
        uint64 deadline
    );
    event RedeemRequested(
        uint256 indexed requestId,
        address indexed owner,
        address indexed receiver,
        uint256 shares,
        uint256 minAssetsOut,
        uint64 deadline
    );

    event DepositProcessed(
        uint256 indexed requestId,
        address indexed receiver,
        uint256 assetsIn,
        uint256 fee,
        uint256 sharesOut,
        bytes32 ref,
        uint256 nav1e18
    );
    event RedeemProcessed(
        uint256 indexed requestId,
        address indexed owner,
        address indexed receiver,
        uint256 sharesIn,
        uint256 fee,
        uint256 assetsOut,
        bytes32 ref,
        uint256 nav1e18
    );

    event DepositRefundClaimed(uint256 indexed requestId, address indexed payer, uint256 assetsRefunded);
    event RedeemSharesClaimed(uint256 indexed requestId, address indexed owner, uint256 sharesReturned);

    event SubscriptionPolicyUpdated(bool closed, uint64 maturityTimestamp);
    event FeeManagerUpdated(address indexed feeManager);
    event PeriodicFeePaid(uint32 indexed epoch, uint256 amount, bytes32 ref);
    event TreasuryMigrated(address indexed treasury, uint256 amount, bytes32 ref);

    uint256 private _locked;
    bool private _initialized;
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    address public override settlementAsset;
    address public override shareToken;
    address public navOracle;
    address public settlementQueue;
    address public custodyOracle;
    address public treasury;
    address public feeRecipient;
    address public feeManager;

    uint8 private _mode;
    uint8 public settlementDecimals;
    uint8 public shareDecimals;
    bool public paused;
    bool public enforceCustodyFreshness;
    bool public subscriptionsClosed;
    bool public periodicFeesPaid;
    uint16 public subscriptionFeeBps;
    uint16 public redemptionFeeBps;
    uint32 public maxNavAgeSeconds;
    uint32 public lastFeeNavEpoch;
    uint64 public custodyMaxAgeSeconds;
    uint64 public maturityTimestamp;
    uint256 public conversionScale;
    uint256 public totalEscrowAssets;
    uint256 public totalEscrowShares;
    /// @notice Monotonic identifier of supply changes executed through this manager.
    uint256 public flowNonce;

    mapping(uint256 => FundKitTypes.RequestKind) public requestKind;
    mapping(uint256 => address) public depositPayer;
    mapping(uint256 => address) public redeemReceiver;
    mapping(uint256 => uint256) public escrowAssets;
    mapping(uint256 => uint256) public escrowShares;
    /// @notice Fee terms are fixed at request creation, independent of later configuration changes.
    mapping(uint256 => uint16) public requestFeeBps;

    modifier nonReentrant() {
        if (_locked != 1) revert FundKitErrors.FundKit_NotAuthorized();
        _locked = 2;
        _;
        _locked = 1;
    }
    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }
    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    constructor(
        address owner_,
        address settlementAsset_,
        address shareToken_,
        address navOracle_,
        address settlementQueue_,
        address custodyOracle_,
        address treasury_,
        address feeRecipient_,
        uint8 mode_
    ) {
        _init(
            owner_,
            settlementAsset_,
            shareToken_,
            navOracle_,
            settlementQueue_,
            custodyOracle_,
            treasury_,
            feeRecipient_,
            mode_
        );
    }

    function initialize(
        address owner_,
        address settlementAsset_,
        address shareToken_,
        address navOracle_,
        address settlementQueue_,
        address custodyOracle_,
        address treasury_,
        address feeRecipient_,
        uint8 mode_
    ) external {
        _init(
            owner_,
            settlementAsset_,
            shareToken_,
            navOracle_,
            settlementQueue_,
            custodyOracle_,
            treasury_,
            feeRecipient_,
            mode_
        );
    }

    function _init(
        address owner_,
        address settlementAsset_,
        address shareToken_,
        address navOracle_,
        address settlementQueue_,
        address custodyOracle_,
        address treasury_,
        address feeRecipient_,
        uint8 mode_
    ) internal {
        if (_initialized) revert FundManager_AlreadyInitialized();
        _initialized = true;
        _locked = 1; // Constructors do not initialize clone storage.
        if (
            owner_ == address(0) || settlementAsset_.code.length == 0 || shareToken_.code.length == 0
                || settlementAsset_ == shareToken_
        ) revert FundManager_InvalidAddress();
        owner = owner_;
        settlementAsset = settlementAsset_;
        shareToken = shareToken_;
        navOracle = navOracle_;
        settlementQueue = settlementQueue_;
        custodyOracle = custodyOracle_;
        treasury = treasury_ == address(0) ? address(this) : treasury_;
        feeRecipient = feeRecipient_;
        uint8 assetD = IERC20Like(settlementAsset_).decimals();
        uint8 shareD = IERC20Like(shareToken_).decimals();
        if (assetD > 18 || shareD > 18) revert FundManager_InvalidParam();
        settlementDecimals = assetD;
        shareDecimals = shareD;
        conversionScale = 10 ** (18 + uint256(shareD) - uint256(assetD));
        _setMode(mode_);
        emit OwnershipTransferred(address(0), owner_);
    }

    function mode() external view override returns (uint8) {
        return _mode;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert FundManager_InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert FundKitErrors.FundKit_NotAuthorized();
        address old = owner;
        owner = msg.sender;
        pendingOwner = address(0);
        emit OwnershipTransferred(old, msg.sender);
    }

    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert FundManager_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        // Operators may stop an emergency; only governance may reopen the fund.
        if (!p && msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        paused = p;
        emit Paused(p);
    }

    function setMode(uint8 mode_) external onlyOwner {
        _setMode(mode_);
    }

    function _setMode(uint8 mode_) internal {
        if (mode_ > 1) revert FundManager_InvalidMode();
        if (mode_ != _mode && (totalEscrowAssets != 0 || totalEscrowShares != 0)) {
            revert FundManager_InvalidParam();
        }
        // Queued shares would otherwise receive dividends in the escrow's name.
        if (mode_ == 1 && ISharePolicy(shareToken).yieldModule() != address(0)) {
            revert FundManager_InvalidMode();
        }
        _mode = mode_;
        emit ModeUpdated(mode_);
    }

    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert FundManager_InvalidAddress();
        if (newTreasury == treasury) return;
        _requireNoEscrow();
        if (treasury == address(this) && IERC20Like(settlementAsset).balanceOf(address(this)) != 0) {
            revert FundManager_InvalidParam();
        }
        address old = treasury;
        treasury = newTreasury;
        emit TreasuryUpdated(old, newTreasury);
    }

    /// @notice Move the entire internal treasury atomically; no investor escrow may be outstanding.
    function migrateInternalTreasury(address newTreasury, bytes32 ref) external onlyOwner nonReentrant {
        if (
            !paused || treasury != address(this) || newTreasury == address(0) || newTreasury == address(this)
                || ref == bytes32(0)
        ) revert FundManager_InvalidParam();
        _requireNoEscrow();
        uint256 amount = IERC20Like(settlementAsset).balanceOf(address(this));
        treasury = newTreasury;
        if (amount != 0) _safeTransfer(settlementAsset, newTreasury, amount);
        emit TreasuryUpdated(address(this), newTreasury);
        emit TreasuryMigrated(newTreasury, amount, ref);
    }

    function setFeeRecipient(address recipient) external onlyOwner {
        // Outstanding requests retain their original fee rates even after a rate reset.
        // Clearing the recipient while either escrow exists could strand settlement.
        if (
            recipient == address(0)
                && (subscriptionFeeBps != 0 || redemptionFeeBps != 0 || totalEscrowAssets != 0
                    || totalEscrowShares != 0)
        ) {
            revert FundManager_InvalidParam();
        }
        address old = feeRecipient;
        feeRecipient = recipient;
        emit FeeRecipientUpdated(old, recipient);
    }

    function setFees(uint16 subBps, uint16 redBps) external onlyOwner {
        if (
            subBps > 10_000 || redBps > 10_000 || ((subBps != 0 || redBps != 0) && feeRecipient == address(0))
        ) {
            revert FundManager_InvalidParam();
        }
        subscriptionFeeBps = subBps;
        redemptionFeeBps = redBps;
        emit FeesUpdated(subBps, redBps);
    }

    function setNavOracle(address oracle) external onlyOwner {
        if (oracle.code.length == 0) revert FundManager_InvalidAddress();
        address old = navOracle;
        navOracle = oracle;
        emit NavOracleUpdated(old, oracle);
    }

    function setSettlementQueue(address queue) external onlyOwner {
        if (queue.code.length == 0) revert FundManager_InvalidAddress();
        if (queue == settlementQueue) return;
        // Request IDs and claim ownership cannot be migrated by swapping a pointer.
        if (settlementQueue != address(0)) revert FundManager_InvalidParam();
        _requireNoEscrow();
        settlementQueue = queue;
        emit SettlementQueueUpdated(address(0), queue);
    }

    function setCustodyOracle(address oracle) external onlyOwner {
        if (oracle != address(0) && oracle.code.length == 0) revert FundManager_InvalidAddress();
        if (enforceCustodyFreshness && oracle == address(0)) revert FundManager_InvalidParam();
        address old = custodyOracle;
        custodyOracle = oracle;
        emit CustodyOracleUpdated(old, oracle);
    }

    function setCustodyFreshness(bool enforce, uint64 maxAge) external onlyOwner {
        if (enforce && custodyOracle == address(0)) revert FundManager_InvalidParam();
        enforceCustodyFreshness = enforce;
        custodyMaxAgeSeconds = maxAge;
        emit CustodyFreshnessUpdated(enforce, maxAge);
    }

    function setNavFreshness(uint32 maxAge) external onlyOwner {
        maxNavAgeSeconds = maxAge;
        emit NavFreshnessUpdated(maxAge);
    }

    function setSubscriptionPolicy(bool closed, uint64 maturity) external onlyOwner {
        subscriptionsClosed = closed;
        maturityTimestamp = maturity;
        emit SubscriptionPolicyUpdated(closed, maturity);
    }

    function subscriptionsOpen() public view returns (bool) {
        return !subscriptionsClosed && (maturityTimestamp == 0 || block.timestamp < maturityTimestamp);
    }

    function setFeeManager(address module) external onlyOwner {
        if (!paused || (module != address(0) && module.code.length == 0)) revert FundManager_InvalidParam();
        feeManager = module;
        emit FeeManagerUpdated(module);
    }

    function navForFees() external view returns (FundKitTypes.NavData memory) {
        _checkCustody();
        return _latestNavStrict();
    }

    function assetsAtNav(uint256 shares, uint256 nav1e18) external view returns (uint256) {
        return _sharesToAssets(shares, nav1e18);
    }

    function payPeriodicFee(uint32 epoch, uint256 amount, bytes32 ref) external nonReentrant {
        if (msg.sender != feeManager || feeManager == address(0)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        if (
            !paused || amount == 0 || ref == bytes32(0) || feeRecipient == address(0)
                || feeRecipient == treasury
        ) {
            revert FundManager_InvalidParam();
        }
        _requireNoEscrow();
        _checkCustody();
        FundKitTypes.NavData memory nav = _latestNavStrict();
        if (nav.epoch != epoch) revert FundManager_InvalidParam();
        lastFeeNavEpoch = epoch;
        periodicFeesPaid = true;
        _safeTransferFromTreasury(feeRecipient, amount);
        emit PeriodicFeePaid(epoch, amount, ref);
    }

    /// @notice Close-out recovery only after every share and escrow claim has been extinguished.
    function withdrawResidualAssets(address to, uint256 amount, bytes32 ref) external onlyOwner nonReentrant {
        if (!paused || IERC20Like(shareToken).totalSupply() != 0 || amount == 0 || ref == bytes32(0)) {
            revert FundManager_InvalidParam();
        }
        _requireNoEscrow();
        _safeTransferFromTreasury(to, amount);
        emit TreasuryMigrated(to, amount, ref);
    }

    function availableLiquidity() public view returns (uint256) {
        uint256 bal = IERC20Like(settlementAsset).balanceOf(treasury);
        uint256 reserved = treasury == address(this) ? totalEscrowAssets : 0;
        return bal > reserved ? bal - reserved : 0;
    }

    function previewDeposit(uint256 assets) external view returns (uint256) {
        FundKitTypes.NavData memory nav = _latestNavStrict();
        return _assetsToShares(assets - _fee(assets, subscriptionFeeBps), nav.nav1e18);
    }

    function previewRedeem(uint256 shares) external view returns (uint256) {
        uint256 assets = _sharesToAssets(shares, _latestNavStrict().nav1e18);
        return assets - _fee(assets, redemptionFeeBps);
    }

    function deposit(uint256 assets, address receiver, uint256 minSharesOut)
        external
        override
        nonReentrant
        returns (uint256 sharesOut)
    {
        _requireActive(0);
        _requireSubscriptionsOpen();
        _requireEligible(msg.sender, receiver);
        if (assets == 0) return 0;
        _checkCustody();
        FundKitTypes.NavData memory nav = _latestNavStrict();
        uint256 fee = _fee(assets, subscriptionFeeBps);
        sharesOut = _assetsToShares(assets - fee, nav.nav1e18);
        if (sharesOut == 0) revert FundManager_InvalidParam();
        if (sharesOut < minSharesOut) revert FundManager_Slippage();
        _safeTransferFrom(settlementAsset, msg.sender, treasury, assets);
        _payFee(fee);
        ++flowNonce;
        IMintBurnShare(shareToken).mint(receiver, sharesOut);
        emit DepositInstant(msg.sender, receiver, assets, fee, sharesOut, nav.nav1e18);
    }

    function redeem(uint256 shares, address receiver, address owner_, uint256 minAssetsOut)
        external
        override
        nonReentrant
        returns (uint256)
    {
        return _redeem(shares, receiver, owner_, minAssetsOut);
    }

    function redeemWithPermit(
        uint256 shares,
        address receiver,
        address owner_,
        uint256 minAssetsOut,
        uint256 permitDeadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant returns (uint256) {
        // A permit signs an allowance, not the recipient or economics of a redemption.
        if (msg.sender != owner_) revert FundKitErrors.FundKit_NotAuthorized();
        _requireActive(0);
        _requireEligible(owner_, receiver);
        if (shares == 0) return 0;
        _permitShares(owner_, shares, permitDeadline, v, r, s);
        return _redeem(shares, receiver, owner_, minAssetsOut);
    }

    function _redeem(uint256 shares, address receiver, address owner_, uint256 minAssetsOut)
        internal
        returns (uint256 assetsOut)
    {
        _requireActive(0);
        if (msg.sender != owner_) revert FundKitErrors.FundKit_NotAuthorized();
        _requireEligible(owner_, receiver);
        if (shares == 0) return 0;
        _checkCustody();
        FundKitTypes.NavData memory nav = _latestNavStrict();
        uint256 grossAssets = _sharesToAssets(shares, nav.nav1e18);
        uint256 fee = _fee(grossAssets, redemptionFeeBps);
        assetsOut = grossAssets - fee;
        if (assetsOut == 0) revert FundManager_InvalidParam();
        if (assetsOut < minAssetsOut) revert FundManager_Slippage();
        _requireLiquidity(grossAssets);
        _safeTransferFrom(shareToken, owner_, address(this), shares);
        ++flowNonce;
        IMintBurnShare(shareToken).burn(address(this), shares);
        _safeTransferFromTreasury(receiver, assetsOut);
        _payFee(fee);
        emit RedeemInstant(msg.sender, owner_, receiver, shares, fee, assetsOut, nav.nav1e18);
    }

    function requestDeposit(uint256 assets, address receiver, uint256 minSharesOut, uint64 deadline)
        external
        override
        nonReentrant
        returns (uint256 id)
    {
        _requireActive(1);
        _requireSubscriptionsOpen();
        _requireEligible(msg.sender, receiver);
        if (assets == 0) revert FundManager_InvalidParam();
        address q = _queue();
        _safeTransferFrom(settlementAsset, msg.sender, address(this), assets);
        id = ISettlementQueue(q).requestDeposit(receiver, assets, minSharesOut, deadline);
        requestKind[id] = FundKitTypes.RequestKind.DEPOSIT;
        depositPayer[id] = msg.sender;
        escrowAssets[id] = assets;
        requestFeeBps[id] = subscriptionFeeBps;
        totalEscrowAssets += assets;
        emit DepositRequested(id, msg.sender, receiver, assets, minSharesOut, deadline);
    }

    function requestRedeem(uint256 shares, address receiver, uint256 minAssetsOut, uint64 deadline)
        external
        override
        nonReentrant
        returns (uint256)
    {
        return _requestRedeem(shares, receiver, minAssetsOut, deadline);
    }

    function requestRedeemWithPermit(
        uint256 shares,
        address receiver,
        uint256 minAssetsOut,
        uint64 deadline,
        uint256 permitDeadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant returns (uint256) {
        _requireActive(1);
        _permitShares(msg.sender, shares, permitDeadline, v, r, s);
        return _requestRedeem(shares, receiver, minAssetsOut, deadline);
    }

    function _requestRedeem(uint256 shares, address receiver, uint256 minAssetsOut, uint64 deadline)
        internal
        returns (uint256 id)
    {
        _requireActive(1);
        _requireEligible(msg.sender, receiver);
        if (shares == 0) revert FundManager_InvalidParam();
        if (ISharePolicy(shareToken).yieldModule() != address(0)) revert FundManager_InvalidMode();
        address q = _queue();
        _safeTransferFrom(shareToken, msg.sender, address(this), shares);
        id = ISettlementQueue(q).requestRedeem(msg.sender, shares, minAssetsOut, deadline);
        requestKind[id] = FundKitTypes.RequestKind.REDEEM;
        redeemReceiver[id] = receiver;
        escrowShares[id] = shares;
        requestFeeBps[id] = redemptionFeeBps;
        totalEscrowShares += shares;
        emit RedeemRequested(id, msg.sender, receiver, shares, minAssetsOut, deadline);
    }

    /// @notice The deposit payer can cancel even when the subscription beneficiary is another address.
    function cancelDeposit(uint256 id) external nonReentrant {
        if (depositPayer[id] != msg.sender || escrowAssets[id] == 0) revert FundManager_NotRequestPayer();
        ISettlementQueue(_queue()).cancel(id);
    }

    function cancelRedeem(uint256 id) external nonReentrant {
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind k) = _getRequest(id);
        if (k != FundKitTypes.RequestKind.REDEEM || r.account != msg.sender || escrowShares[id] == 0) {
            revert FundManager_NotRequestOwner();
        }
        ISettlementQueue(_queue()).cancel(id);
    }

    function processDeposit(uint256 id, uint256 sharesOut, bytes32 ref)
        external
        override
        nonReentrant
        onlyOwnerOrOperator
    {
        _requireActive(1);
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind) = _getRequest(id);
        if (kind != FundKitTypes.RequestKind.DEPOSIT) revert FundManager_RequestKindMismatch();
        uint256 assets = escrowAssets[id];
        _requirePending(r, assets);
        _requireEligible(depositPayer[id], r.account);
        _checkCustody();
        FundKitTypes.NavData memory nav = _latestNavStrict();
        uint256 fee = _fee(assets, requestFeeBps[id]);
        if (sharesOut == 0 || sharesOut != _assetsToShares(assets - fee, nav.nav1e18)) {
            revert FundManager_InvalidParam();
        }
        if (sharesOut < r.limit) revert FundManager_Slippage();
        escrowAssets[id] = 0;
        totalEscrowAssets -= assets;
        ISettlementQueue(_queue()).processSingle(id, assets, true);
        if (treasury != address(this)) _safeTransfer(settlementAsset, treasury, assets);
        _payFee(fee);
        ++flowNonce;
        IMintBurnShare(shareToken).mint(r.account, sharesOut);
        emit DepositProcessed(id, r.account, assets, fee, sharesOut, ref, nav.nav1e18);
    }

    function processRedeem(uint256 id, uint256 assetsOut, bytes32 ref)
        external
        override
        nonReentrant
        onlyOwnerOrOperator
    {
        _requireActive(1);
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind) = _getRequest(id);
        if (kind != FundKitTypes.RequestKind.REDEEM) revert FundManager_RequestKindMismatch();
        uint256 shares = escrowShares[id];
        _requirePending(r, shares);
        address receiver = redeemReceiver[id];
        _requireEligible(r.account, receiver);
        _checkCustody();
        FundKitTypes.NavData memory nav = _latestNavStrict();
        uint256 grossAssets = _sharesToAssets(shares, nav.nav1e18);
        uint256 fee = _fee(grossAssets, requestFeeBps[id]);
        if (assetsOut == 0 || assetsOut != grossAssets - fee) revert FundManager_InvalidParam();
        if (assetsOut < r.limit) revert FundManager_Slippage();
        _requireLiquidity(grossAssets);
        escrowShares[id] = 0;
        totalEscrowShares -= shares;
        ISettlementQueue(_queue()).processSingle(id, shares, true);
        ++flowNonce;
        IMintBurnShare(shareToken).burn(address(this), shares);
        _safeTransferFromTreasury(receiver, assetsOut);
        _payFee(fee);
        emit RedeemProcessed(id, r.account, receiver, shares, fee, assetsOut, ref, nav.nav1e18);
    }

    /// @notice Refunds remain available while the manager is paused. No treasury or NAV dependency.
    function claimCanceledDeposit(uint256 id) external nonReentrant {
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind) = _getRequest(id);
        if (kind != FundKitTypes.RequestKind.DEPOSIT) revert FundManager_RequestKindMismatch();
        _requireCancelableStatus(r.status);
        address payer = depositPayer[id];
        if (payer != msg.sender) revert FundManager_NotRequestPayer();
        uint256 amount = escrowAssets[id];
        if (amount == 0) revert FundManager_InvalidParam();
        escrowAssets[id] = 0;
        totalEscrowAssets -= amount;
        _safeTransfer(settlementAsset, payer, amount);
        emit DepositRefundClaimed(id, payer, amount);
    }

    function claimCanceledRedeem(uint256 id) external nonReentrant {
        (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind) = _getRequest(id);
        if (kind != FundKitTypes.RequestKind.REDEEM) revert FundManager_RequestKindMismatch();
        _requireCancelableStatus(r.status);
        if (r.account != msg.sender) revert FundManager_NotRequestOwner();
        uint256 shares = escrowShares[id];
        if (shares == 0) revert FundManager_InvalidParam();
        escrowShares[id] = 0;
        totalEscrowShares -= shares;
        _safeTransfer(shareToken, msg.sender, shares);
        emit RedeemSharesClaimed(id, msg.sender, shares);
    }

    function _queue() internal view returns (address q) {
        q = settlementQueue;
        if (q == address(0)) revert FundKitErrors.FundKit_InvalidModule();
    }

    function _getRequest(uint256 id)
        internal
        view
        returns (FundKitTypes.Request memory, FundKitTypes.RequestKind)
    {
        return ISettlementQueue(_queue()).getRequest(id);
    }

    function _requireCancelableStatus(FundKitTypes.RequestStatus status) internal pure {
        if (status != FundKitTypes.RequestStatus.CANCELED && status != FundKitTypes.RequestStatus.EXPIRED) {
            revert FundManager_RequestNotCancelable();
        }
    }

    function _requirePending(FundKitTypes.Request memory r, uint256 amount) internal pure {
        if (amount == 0 || r.amount != amount || r.status != FundKitTypes.RequestStatus.PENDING) {
            revert FundManager_InvalidParam();
        }
    }

    function _requireNoEscrow() internal view {
        if (totalEscrowAssets != 0 || totalEscrowShares != 0) revert FundManager_InvalidParam();
    }

    function _requireActive(uint8 expectedMode) internal view {
        if (paused || ISharePolicy(shareToken).fundOpsPaused()) revert FundManager_Paused();
        if (_mode != expectedMode) revert FundManager_InvalidMode();
    }

    function _requireSubscriptionsOpen() internal view {
        if (!subscriptionsOpen()) revert FundManager_InvalidParam();
    }

    function _requireEligible(address payer, address receiver) internal view {
        if (
            payer == address(0) || receiver == address(0) || receiver == address(this)
                || receiver == shareToken
        ) revert FundManager_InvalidAddress();
        if (!ISharePolicy(shareToken).canSend(payer) || !ISharePolicy(shareToken).canReceive(receiver)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
    }

    function _latestNavStrict() internal view returns (FundKitTypes.NavData memory nav) {
        if (ISharePolicy(shareToken).oraclePaused()) revert FundManager_StaleNAV();
        if (navOracle == address(0)) revert FundKitErrors.FundKit_InvalidModule();
        if (INavPause(navOracle).paused()) revert FundManager_StaleNAV();
        nav = INavOracle(navOracle).latest();
        if (nav.nav1e18 == 0) revert FundManager_InvalidParam();
        if (nav.timestamp == 0 || nav.timestamp > block.timestamp) revert FundManager_StaleNAV();
        if (periodicFeesPaid && nav.epoch <= lastFeeNavEpoch) revert FundManager_StaleNAV();
        if (nav.validUntil != 0 && block.timestamp > nav.validUntil) revert FundManager_StaleNAV();
        if (maxNavAgeSeconds != 0 && block.timestamp - uint256(nav.timestamp) > maxNavAgeSeconds) {
            revert FundManager_StaleNAV();
        }
    }

    function _checkCustody() internal view {
        if (
            enforceCustodyFreshness
                && (custodyOracle == address(0)
                    || !ICustodyOracle(custodyOracle).isFresh(custodyMaxAgeSeconds))
        ) revert FundManager_CustodyNotFresh();
    }

    function _assetsToShares(uint256 assets, uint256 nav) internal view returns (uint256) {
        return Math512.mulDiv(assets, conversionScale, nav);
    }

    function _sharesToAssets(uint256 shares, uint256 nav) internal view returns (uint256) {
        return Math512.mulDiv(shares, nav, conversionScale);
    }

    function _fee(uint256 amount, uint16 bps) internal pure returns (uint256) {
        return Math512.mulDiv(amount, bps, 10_000);
    }

    function _permitShares(address holder, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        internal
    {
        (bool ok,) = shareToken.call(
            abi.encodeWithSelector(
                IERC20PermitLike.permit.selector, holder, address(this), value, deadline, v, r, s
            )
        );
        if (!ok) revert FundManager_PermitFailed();
    }

    function _requireLiquidity(uint256 amount) internal view {
        uint256 available = availableLiquidity();
        if (available < amount) revert FundManager_InsufficientLiquidity(amount, available);
    }

    function _payFee(uint256 fee) internal {
        if (fee == 0) return;
        address recipient = feeRecipient;
        if (recipient == address(0)) revert FundManager_InvalidParam();
        // A fee recipient equal to treasury deliberately retains the fee in the fund.
        if (recipient != treasury) _safeTransferFromTreasury(recipient, fee);
    }

    function _safeTransferFromTreasury(address to, uint256 amount) internal {
        _requireLiquidity(amount);
        if (treasury == address(this)) _safeTransfer(settlementAsset, to, amount);
        else _safeTransferFrom(settlementAsset, treasury, to, amount);
    }

    // Exact debit AND credit are required. Fee-on-transfer and rebasing assets are not supported.
    function _safeTransfer(address token, address to, uint256 amount) internal {
        _transferExact(token, address(this), to, amount, false);
    }

    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        _transferExact(token, from, to, amount, true);
    }

    function _transferExact(address token, address from, address to, uint256 amount, bool pull) internal {
        if (from == to || to == address(0) || token.code.length == 0) revert FundManager_InvalidAddress();
        uint256 beforeFrom = IERC20Like(token).balanceOf(from);
        uint256 beforeTo = IERC20Like(token).balanceOf(to);
        bytes memory callData = pull
            ? abi.encodeWithSelector(IERC20Like.transferFrom.selector, from, to, amount)
            : abi.encodeWithSelector(IERC20Like.transfer.selector, to, amount);
        (bool ok, bytes memory data) = token.call(callData);
        if (!ok || (data.length != 0 && (data.length != 32 || !abi.decode(data, (bool))))) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        uint256 afterFrom = IERC20Like(token).balanceOf(from);
        uint256 afterTo = IERC20Like(token).balanceOf(to);
        if (
            afterFrom > beforeFrom || beforeFrom - afterFrom != amount || afterTo < beforeTo
                || afterTo - beforeTo != amount
        ) {
            revert FundManager_InvalidParam();
        }
    }

    /// @notice Only unrelated accidental tokens may be recovered. Investor reserves are never sweepable.
    function sweepERC20(address token, address to, uint256 amount) external onlyOwner nonReentrant {
        if (token == settlementAsset || token == shareToken) revert FundManager_InvalidParam();
        _safeTransfer(token, to, amount);
    }
}
