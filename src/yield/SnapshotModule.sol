// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Math512} from "../libraries/Math512.sol";

import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "../interfaces/fundkit/FundKitErrors.sol";
import {IYieldModule} from "../interfaces/fundkit/IYieldModule.sol";

/// @notice Minimal ERC20-like interface used by SnapshotModule (reward token + share token reads).
interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function canSend(address account) external view returns (bool);
    function canReceive(address account) external view returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address owner, address to, uint256 amount) external returns (bool);
}

/// @notice SnapshotModule (modo contable exacto por epoch) para ERC7943-FundKit.
/// @dev
/// - Guarda checkpoints de balance por cuenta, indexados por epoch (monótono).
/// - La distribución se “cierra” por epoch: rewardPerShare[epoch] = rewardsForEpoch / totalSupply(end-of-epoch).
/// - Claim: el usuario cobra epochs finalizados usando balanceAt(epoch) exacto (binary search en checkpoints).
/// - Se engancha vía hooks del token (onMint/onBurn/onTransfer). Los hooks pueden revertir si hay misconfig.
///
/// NOTA sobre gas:
/// - onTransfer/onMint/onBurn escriben checkpoints O(1) (push/update del último).
/// - claim itera epochs; por defecto limita epochs por claim para no reventar gas.
contract SnapshotModule is IYieldModule {
    // ─────────────────────────────────────────────────────────────────────────────
    // Errors
    // ─────────────────────────────────────────────────────────────────────────────
    error SnapshotModule_AlreadyInitialized();
    error SnapshotModule_InvalidAddress();
    error SnapshotModule_InvalidParam();
    error SnapshotModule_Paused();
    error SnapshotModule_EpochNotMonotonic();
    error SnapshotModule_EpochNotFinalized();
    error SnapshotModule_Overflow();
    error SnapshotModule_InsufficientRewards(uint256 needed, uint256 available);

    // ─────────────────────────────────────────────────────────────────────────────
    // Events
    // ─────────────────────────────────────────────────────────────────────────────
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OperatorSet(address indexed operator, bool allowed);

    event Paused(bool paused);
    event RewardTokenSet(address indexed oldToken, address indexed newToken);

    event RewardNotified(uint32 indexed epoch, address indexed caller, uint256 added, bytes32 ref);
    event RewardsSynced(uint32 indexed epoch, address indexed caller, uint256 added, bytes32 ref);

    event EpochRolled(uint32 indexed prevEpoch, uint32 indexed newEpoch, bytes32 ref);
    event EpochFinalized(
        uint32 indexed epoch,
        uint256 rewardsApplied,
        uint256 totalSupplySnapshot,
        uint256 rewardPerShare1e18,
        bytes32 ref
    );

    event Claimed(
        address indexed account, address indexed receiver, uint256 amount, uint32 fromEpoch, uint32 toEpoch
    );

    // ─────────────────────────────────────────────────────────────────────────────
    // Reentrancy guard (para notify/sync/finalize/claim)
    // ─────────────────────────────────────────────────────────────────────────────
    uint256 private _locked = 1;
    modifier nonReentrant() {
        if (_locked != 1) revert FundKitErrors.FundKit_NotAuthorized();
        _locked = 2;
        _;
        _locked = 1;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Ownership / operators (patrón consistente con el resto del kit)
    // ─────────────────────────────────────────────────────────────────────────────
    address public owner;
    address public pendingOwner;
    mapping(address => bool) public operator;

    modifier onlyOwner() {
        if (msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    modifier onlyOwnerOrOperator() {
        if (msg.sender != owner && !operator[msg.sender]) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Wiring
    // ─────────────────────────────────────────────────────────────────────────────
    address public immutable shareToken; // CompliantFundShare
    address public rewardToken; // ERC20 rewards (puede ser settlementAsset)

    bool public paused;

    // ─────────────────────────────────────────────────────────────────────────────
    // Epoch model
    // ─────────────────────────────────────────────────────────────────────────────
    uint256 private constant ACC_SCALE = 1e18;

    /// @notice Epoch actual (abierto). Empieza en 1.
    uint32 public currentEpoch;

    /// @notice Último epoch finalizado (cerrado) con rewardPerShare calculado.
    uint32 public finalizedEpoch;

    /// @notice Carry para rewards acumulados en epochs con supply=0 (o no distribuibles).
    uint256 public carryRewards;

    /// @notice Rewards contabilizados por epoch (suma de notify/sync durante ese epoch).
    mapping(uint32 => uint256) public epochRewards;

    /// @notice rewardPerShare por epoch (scaled 1e18). Se fija al finalizar epoch.
    mapping(uint32 => uint256) public epochRewardPerShare;

    /// @notice Total de rewards aplicados al finalizar epoch (incluye carry).
    mapping(uint32 => uint256) public epochFinalRewards;
    mapping(uint32 => uint256) public epochSupply;

    /// @notice Marca epoch como finalizado.
    mapping(uint32 => bool) public isFinalized;

    /// @notice Antispam de gas: epochs máximos por claim() estándar.
    uint32 public maxEpochsPerClaim;

    /// @notice Para syncRewards (contabiliza deltas positivos del balance de rewardToken).
    uint256 public lastRewardBalance;

    /// @notice Último epoch reclamado por cuenta (inclusive).
    mapping(address => uint32) public lastClaimedEpoch;

    // ─────────────────────────────────────────────────────────────────────────────
    // Checkpoints de balance por cuenta
    // ─────────────────────────────────────────────────────────────────────────────
    struct Checkpoint {
        uint32 epoch;
        uint224 balance; // suficiente para balances normales; si no, revertimos.
    }

    mapping(address => Checkpoint[]) private _balanceCkpts;

    modifier onlyShareToken() {
        if (msg.sender != shareToken) revert FundKitErrors.FundKit_NotAuthorized();
        _;
    }

    bool private _initialized;

    // ─────────────────────────────────────────────────────────────────────────────
    // Init
    // ─────────────────────────────────────────────────────────────────────────────
    constructor(address shareToken_, address owner_, address rewardToken_) {
        if (shareToken_ == address(0)) revert SnapshotModule_InvalidAddress();
        shareToken = shareToken_;
        _init(owner_, rewardToken_);
    }

    function initialize(address owner_, address rewardToken_) external {
        _init(owner_, rewardToken_);
    }

    function _init(address owner_, address rewardToken_) internal {
        if (_initialized) revert SnapshotModule_AlreadyInitialized();
        _initialized = true;
        _locked = 1;
        if (IERC20Like(shareToken).totalSupply() != 0) revert SnapshotModule_InvalidParam();

        if (owner_ == address(0)) revert SnapshotModule_InvalidAddress();
        owner = owner_;
        emit OwnershipTransferred(address(0), owner_);

        if (rewardToken_.code.length == 0 || rewardToken_ == shareToken) {
            revert SnapshotModule_InvalidAddress();
        }
        rewardToken = rewardToken_;
        emit RewardTokenSet(address(0), rewardToken_);

        paused = false;
        emit Paused(false);

        currentEpoch = 1;
        finalizedEpoch = 0;
        maxEpochsPerClaim = 32;

        lastRewardBalance = 0;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // IFundKitModule
    // ─────────────────────────────────────────────────────────────────────────────
    function moduleId() external pure override returns (bytes32) {
        return FundKitTypes.MODULE_YIELD;
    }

    function apiVersion() external pure override returns (uint64) {
        return FundKitTypes.API_VERSION;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Admin
    // ─────────────────────────────────────────────────────────────────────────────
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert SnapshotModule_InvalidAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        address po = pendingOwner;
        if (msg.sender != po) revert FundKitErrors.FundKit_NotAuthorized();
        address prev = owner;
        owner = po;
        pendingOwner = address(0);
        emit OwnershipTransferred(prev, po);
    }

    function setOperator(address op, bool allowed) external onlyOwner {
        if (op == address(0)) revert SnapshotModule_InvalidAddress();
        operator[op] = allowed;
        emit OperatorSet(op, allowed);
    }

    function setPaused(bool p) external onlyOwnerOrOperator {
        if (!p && msg.sender != owner) revert FundKitErrors.FundKit_NotAuthorized();
        paused = p;
        emit Paused(p);
    }

    function setMaxEpochsPerClaim(uint32 m) external onlyOwnerOrOperator {
        if (m == 0 || m > 512) revert SnapshotModule_InvalidParam();
        maxEpochsPerClaim = m;
    }

    /// @notice Cambiar rewardToken sólo si NO has empezado a distribuir (seguridad).
    function setRewardToken(address newToken) external nonReentrant onlyOwner {
        if (newToken.code.length == 0 || newToken == shareToken) revert SnapshotModule_InvalidAddress();

        // Guard: si ya hay epochs finalizados con rewards o carry/rewards contabilizados, no swap.
        if (finalizedEpoch != 0 || carryRewards != 0 || IERC20Like(rewardToken).balanceOf(address(this)) != 0)
        {
            revert SnapshotModule_InvalidParam();
        }

        // También bloquea si el epoch actual ya recibió rewards.
        if (epochRewards[currentEpoch] != 0) revert SnapshotModule_InvalidParam();

        address old = rewardToken;
        rewardToken = newToken;
        emit RewardTokenSet(old, newToken);

        lastRewardBalance = 0;
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Hooks (IYieldModule) — llamados por el token
    // ─────────────────────────────────────────────────────────────────────────────
    function onTransfer(
        address from,
        address to,
        uint256 /*amount*/
    )
        external
        override
        onlyShareToken
        nonReentrant
    {
        if (from == address(0) || to == address(0) || from == to) return;

        // Hooks llamados AFTER mutation: leemos balances ya actualizados.
        uint256 bFrom = IERC20Like(shareToken).balanceOf(from);
        uint256 bTo = IERC20Like(shareToken).balanceOf(to);

        _writeBalanceCheckpoint(from, bFrom);
        _writeBalanceCheckpoint(to, bTo);
    }

    function onMint(
        address to,
        uint256 /*amount*/
    )
        external
        override
        onlyShareToken
        nonReentrant
    {
        if (to == address(0)) return;
        uint256 bTo = IERC20Like(shareToken).balanceOf(to);
        _writeBalanceCheckpoint(to, bTo);
    }

    function onBurn(
        address from,
        uint256 /*amount*/
    )
        external
        override
        onlyShareToken
        nonReentrant
    {
        if (from == address(0)) return;
        uint256 bFrom = IERC20Like(shareToken).balanceOf(from);
        _writeBalanceCheckpoint(from, bFrom);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Rewards ingestion (extras del módulo; no forman parte de IYieldModule)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Pull de rewards vía transferFrom; contabiliza el delta real recibido para el epoch actual.
    function notifyReward(uint256 amount, bytes32 ref)
        external
        nonReentrant
        onlyOwnerOrOperator
        returns (uint256 added)
    {
        if (paused) revert SnapshotModule_Paused();
        if (amount == 0) revert SnapshotModule_InvalidParam();

        address rt = rewardToken;

        _syncRewards(ref);
        uint256 beforeBal = IERC20Like(rt).balanceOf(address(this));
        _safeTransferFrom(rt, msg.sender, address(this), amount);
        uint256 afterBal = IERC20Like(rt).balanceOf(address(this));
        if (afterBal < beforeBal || afterBal - beforeBal != amount) revert SnapshotModule_InvalidParam();
        added = amount;
        lastRewardBalance += added;
        epochRewards[currentEpoch] += added;
        emit RewardNotified(currentEpoch, msg.sender, added, ref);
    }

    function syncRewards(bytes32 ref) external nonReentrant onlyOwnerOrOperator returns (uint256 added) {
        if (paused) revert SnapshotModule_Paused();
        return _syncRewards(ref);
    }

    function _syncRewards(bytes32 ref) internal returns (uint256 added) {
        uint256 bal = IERC20Like(rewardToken).balanceOf(address(this));
        uint256 last = lastRewardBalance;
        if (bal < last) revert SnapshotModule_InsufficientRewards(last, bal);
        added = bal - last;
        if (added == 0) return 0;
        lastRewardBalance = bal;
        epochRewards[currentEpoch] += added;
        emit RewardsSynced(currentEpoch, msg.sender, added, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Epoch control (extras)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Finaliza el epoch actual y avanza a newEpoch (monótono).
    /// @dev Usa totalSupply() del token en el momento de cierre (end-of-epoch).
    function rollEpoch(uint32 newEpoch, bytes32 ref)
        external
        nonReentrant
        onlyOwnerOrOperator
        returns (uint256 rewardPerShare1e18)
    {
        if (paused) revert SnapshotModule_Paused();
        uint32 prev = currentEpoch;
        if (prev == type(uint32).max || newEpoch != prev + 1) revert SnapshotModule_EpochNotMonotonic();
        _syncRewards(ref);

        rewardPerShare1e18 = _finalizeEpoch(prev, ref);

        currentEpoch = newEpoch;
        emit EpochRolled(prev, newEpoch, ref);
    }

    /// @notice Finaliza explícitamente el epoch indicado (sólo el actual).
    function finalizeCurrentEpoch(bytes32 ref)
        external
        nonReentrant
        onlyOwnerOrOperator
        returns (uint256 rewardPerShare1e18)
    {
        if (paused) revert SnapshotModule_Paused();
        uint32 prev = currentEpoch;
        if (prev == type(uint32).max) revert SnapshotModule_EpochNotMonotonic();
        _syncRewards(ref);
        rewardPerShare1e18 = _finalizeEpoch(prev, ref);
        currentEpoch = prev + 1;
        emit EpochRolled(prev, prev + 1, ref);
    }

    function _finalizeEpoch(uint32 epoch, bytes32 ref) internal returns (uint256 rps) {
        if (isFinalized[epoch]) return epochRewardPerShare[epoch];

        uint256 supply = IERC20Like(shareToken).totalSupply();

        uint256 total = epochRewards[epoch] + carryRewards;

        if (supply == 0) {
            // No hay holders: carry forward
            carryRewards = total;
            rps = 0;
        } else {
            rps = Math512.mulDiv(total, ACC_SCALE, supply);
            carryRewards = 0;
        }

        epochRewardPerShare[epoch] = rps;
        epochFinalRewards[epoch] = total;
        epochSupply[epoch] = supply;
        isFinalized[epoch] = true;

        if (epoch > finalizedEpoch) finalizedEpoch = epoch;

        emit EpochFinalized(epoch, total, supply, rps, ref);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Claiming (IYieldModule)
    // ─────────────────────────────────────────────────────────────────────────────

    /// @notice Reclama rewards hacia `receiver` (puede ser el propio user).
    /// @dev Para evitar gas excesivo, procesa como máximo `maxEpochsPerClaim` epochs por llamada.
    function claim(address receiver) external override nonReentrant returns (uint256 amountClaimed) {
        if (paused) revert SnapshotModule_Paused();
        if (receiver == address(0) || receiver == address(this)) revert SnapshotModule_InvalidAddress();
        if (!IERC20Like(shareToken).canSend(msg.sender) || !IERC20Like(shareToken).canReceive(receiver)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }

        uint32 last = lastClaimedEpoch[msg.sender];
        uint32 fin = finalizedEpoch;

        if (fin <= last) return 0;

        uint32 maxN = maxEpochsPerClaim;
        uint32 toEpoch = fin - last > maxN ? last + maxN : fin;

        amountClaimed = _computeOwed(msg.sender, last + 1, toEpoch);

        // effects
        lastClaimedEpoch[msg.sender] = toEpoch;

        if (amountClaimed == 0) {
            emit Claimed(msg.sender, receiver, 0, last + 1, toEpoch);
            return 0;
        }

        // interactions
        address rt = rewardToken;
        uint256 avail = IERC20Like(rt).balanceOf(address(this));
        if (avail < lastRewardBalance) revert SnapshotModule_InsufficientRewards(lastRewardBalance, avail);

        lastRewardBalance -= amountClaimed;
        _safeTransfer(rt, receiver, amountClaimed);

        emit Claimed(msg.sender, receiver, amountClaimed, last + 1, toEpoch);
    }

    /// @notice Helper extra: claim con límite explícito.
    function claimMax(address receiver, uint32 maxEpochs)
        external
        nonReentrant
        returns (uint256 amountClaimed)
    {
        if (paused) revert SnapshotModule_Paused();
        if (receiver == address(0) || receiver == address(this)) revert SnapshotModule_InvalidAddress();
        if (!IERC20Like(shareToken).canSend(msg.sender) || !IERC20Like(shareToken).canReceive(receiver)) {
            revert FundKitErrors.FundKit_NotAuthorized();
        }
        if (maxEpochs == 0 || maxEpochs > 512) revert SnapshotModule_InvalidParam();

        uint32 last = lastClaimedEpoch[msg.sender];
        uint32 fin = finalizedEpoch;
        if (fin <= last) return 0;

        uint32 toEpoch = fin - last > maxEpochs ? last + maxEpochs : fin;

        amountClaimed = _computeOwed(msg.sender, last + 1, toEpoch);
        lastClaimedEpoch[msg.sender] = toEpoch;

        if (amountClaimed == 0) {
            emit Claimed(msg.sender, receiver, 0, last + 1, toEpoch);
            return 0;
        }

        address rt = rewardToken;
        uint256 avail = IERC20Like(rt).balanceOf(address(this));
        if (avail < lastRewardBalance) revert SnapshotModule_InsufficientRewards(lastRewardBalance, avail);

        lastRewardBalance -= amountClaimed;
        _safeTransfer(rt, receiver, amountClaimed);

        emit Claimed(msg.sender, receiver, amountClaimed, last + 1, toEpoch);
    }

    /// @notice Pending total (puede ser costoso si hay muchos epochs). Úsalo más para offchain/UI.
    function pending(address account) external view override returns (uint256) {
        uint32 last = lastClaimedEpoch[account];
        uint32 fin = finalizedEpoch;
        if (fin <= last) return 0;
        return _computeOwedView(account, last + 1, fin);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Views / helpers
    // ─────────────────────────────────────────────────────────────────────────────

    function balanceAtEpoch(address account, uint32 epoch) external view returns (uint256) {
        return _balanceAt(account, epoch);
    }

    function checkpointCount(address account) external view returns (uint256) {
        return _balanceCkpts[account].length;
    }

    function checkpointAt(address account, uint256 index)
        external
        view
        returns (uint32 epoch, uint256 balance)
    {
        Checkpoint storage c = _balanceCkpts[account][index];
        return (c.epoch, uint256(c.balance));
    }

    function _computeOwed(address account, uint32 fromEpoch, uint32 toEpoch)
        internal
        view
        returns (uint256 amt)
    {
        for (uint256 e = fromEpoch; e <= uint256(toEpoch); ++e) {
            uint256 supply = epochSupply[uint32(e)];
            if (supply == 0 || !isFinalized[uint32(e)]) continue;
            // One full-precision division prevents double-rounding through rewardPerShare.
            amt += Math512.mulDiv(_balanceAt(account, uint32(e)), epochFinalRewards[uint32(e)], supply);
        }
    }

    function _computeOwedView(address account, uint32 fromEpoch, uint32 toEpoch)
        internal
        view
        returns (uint256)
    {
        return _computeOwed(account, fromEpoch, toEpoch);
    }

    /// @notice Bounded pending query for APIs; continue from returned lastEpoch on the next page.
    function pendingRange(address account, uint32 fromEpoch, uint32 maxEpochs)
        external
        view
        returns (uint256 amount, uint32 lastEpoch)
    {
        if (maxEpochs == 0 || maxEpochs > 512) revert SnapshotModule_InvalidParam();
        if (fromEpoch == 0) fromEpoch = 1;
        if (fromEpoch > finalizedEpoch) return (0, fromEpoch - 1);
        uint32 available = finalizedEpoch - fromEpoch;
        lastEpoch = available >= maxEpochs ? fromEpoch + maxEpochs - 1 : finalizedEpoch;
        amount = _computeOwed(account, fromEpoch, lastEpoch);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // Checkpoints (write + binary search)
    // ─────────────────────────────────────────────────────────────────────────────

    function _writeBalanceCheckpoint(address account, uint256 newBalance) internal {
        if (newBalance > type(uint224).max) revert SnapshotModule_Overflow();

        uint32 e = currentEpoch;
        Checkpoint[] storage ck = _balanceCkpts[account];
        uint256 n = ck.length;

        if (n == 0) {
            ck.push(Checkpoint({epoch: e, balance: uint224(newBalance)}));
            return;
        }

        Checkpoint storage last = ck[n - 1];
        if (last.epoch == e) {
            last.balance = uint224(newBalance);
        } else {
            ck.push(Checkpoint({epoch: e, balance: uint224(newBalance)}));
        }
    }

    function _balanceAt(address account, uint32 epoch) internal view returns (uint256) {
        Checkpoint[] storage ck = _balanceCkpts[account];
        uint256 n = ck.length;
        if (n == 0) return 0;

        // Si el último checkpoint es <= epoch, devolvemos directo.
        if (ck[n - 1].epoch <= epoch) return uint256(ck[n - 1].balance);

        // Si el primero es > epoch, no había balance aún en ese epoch.
        if (ck[0].epoch > epoch) return 0;

        // upper-bound: primer índice con ck[i].epoch > epoch
        uint256 low = 0;
        uint256 high = n;
        while (low < high) {
            uint256 mid = (low + high) >> 1;
            if (ck[mid].epoch > epoch) {
                high = mid;
            } else {
                low = mid + 1;
            }
        }

        // low es el primer > epoch, por tanto low-1 es el <= epoch
        return uint256(ck[low - 1].balance);
    }

    // ─────────────────────────────────────────────────────────────────────────────
    // ERC20 safe transfers (supports no-return tokens)
    // ─────────────────────────────────────────────────────────────────────────────
    function _safeTransfer(address token, address to, uint256 amount) internal {
        _transferExact(token, address(this), to, amount, false);
    }

    function _safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        _transferExact(token, from, to, amount, true);
    }

    function _transferExact(address token, address from, address to, uint256 amount, bool pull) internal {
        if (from == to || to == address(0) || token.code.length == 0) revert SnapshotModule_InvalidAddress();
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
            revert SnapshotModule_InvalidParam();
        }
    }

    function sweepERC20(address token, address to, uint256 amount) external onlyOwner nonReentrant {
        if (token == rewardToken || token == shareToken) revert SnapshotModule_InvalidParam();
        _safeTransfer(token, to, amount);
    }
}
