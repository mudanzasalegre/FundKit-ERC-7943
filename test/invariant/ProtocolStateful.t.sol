// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {AccountingAsset} from "../security/FundAccountingSecurity.t.sol";
import {ComplianceAllowAll} from "../mocks/ComplianceMocks.sol";
import {FundManager} from "src/fund/FundManager.sol";
import {CompliantFundShare} from "src/core/CompliantFundShare.sol";
import {SettlementQueue} from "src/settlement/SettlementQueue.sol";
import {NavOracle} from "src/oracle/NavOracle.sol";
import {FundKitTypes} from "src/interfaces/fundkit/FundKitTypes.sol";
import {FundKitErrors} from "src/interfaces/fundkit/FundKitErrors.sol";

/// @dev Closed-world reference ledger: transitions use only ghost state, not contract quotes.
/// Exact 6-decimal asset; 18-decimal shares; variable NAV, no custody/yield; internal treasury.
contract ProtocolStatefulHandler is Test {
    uint256 constant SCALE = 1e30;
    uint256 constant INITIAL = 1e12;
    uint256 constant MAX_REQUESTS = 32;
    bytes32 constant REF = keccak256("PROTOCOL_STATEFUL");
    address constant FEES = address(0xFEE);
    AccountingAsset public asset;
    CompliantFundShare public share;
    FundManager public manager;
    SettlementQueue public queue;
    NavOracle public oracle;
    address[4] internal actors = [address(0xA101), address(0xA102), address(0xA103), address(0xA104)];
    uint256[4] internal cash;
    uint256[4] internal holdings;
    uint256 internal treasury;
    uint256 internal paidFees;
    uint256 internal supply;
    uint256 internal assetReserve;
    uint256 internal shareReserve;
    uint256 internal flows;
    uint256 internal price = 1e18;
    uint64 internal clock = 1_000_000;
    uint32 internal epoch;
    uint16 internal sub;
    uint16 internal red;
    uint8 internal mode;
    bool internal paused;
    bool internal retained;
    uint256[18] public hits;
    uint256[2] public settled;
    uint256[2] public refunded;
    uint256 public expiredRefunds;

    struct Entry {
        uint8 kind;
        uint8 payer;
        uint8 receiver;
        uint8 status;
        uint16 fee;
        uint64 deadline;
        uint256 original;
        uint256 reserve;
        uint256 limit;
    }
    Entry[] internal entries;

    address immutable initializer = msg.sender;
    function initialize(AccountingAsset asset_, CompliantFundShare share_, FundManager manager_,
        SettlementQueue queue_, NavOracle oracle_) external {
        require(msg.sender == initializer && address(manager) == address(0), "initialize once");
        vm.warp(clock);
        asset = asset_; share = share_; manager = manager_; queue = queue_; oracle = oracle_;
        _publish();
        for (uint256 i; i < 4; ++i) {
            cash[i] = INITIAL;
            asset.mint(actors[i], INITIAL);
            vm.startPrank(actors[i]);
            asset.approve(address(manager), type(uint256).max);
            share.approve(address(manager), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _publish() internal {
        oracle.setNav(FundKitTypes.NavData(price, clock, ++epoch, 0), REF);
    }
    function _amount(uint256 seed, uint256 available, uint256 cap) internal pure returns (uint256) {
        uint256 max = available < cap ? available : cap;
        return max == 0 ? 0 : 1 + seed % max;
    }
    function _fee(uint256 amount, uint16 bps) internal pure returns (uint256) { return amount*bps/10000; }
    function _mintQuote(uint256 amount, uint16 bps) internal view returns (uint256) {
        return (amount-_fee(amount,bps))*SCALE/price;
    }
    function _gross(uint256 amount) internal view returns (uint256) { return amount*price/SCALE; }
    function _liquidity() internal view returns (uint256) { return treasury-assetReserve; }
    function _pay(uint256 fee) internal {
        if (!retained) { treasury -= fee; paidFees += fee; }
    }
    function _status(Entry storage e) internal view returns (uint8) {
        return e.status == 1 && e.deadline != 0 && clock > e.deadline ? 5 : e.status;
    }
    function _reject(address caller, bytes memory data, bytes4 reason) internal {
        vm.prank(caller);
        (bool ok, bytes memory result) = address(manager).call(data);
        assertFalse(ok, "model: forbidden manager action succeeded");
        assertEq(bytes4(result), reason, "model: unexpected rejection");
    }

    /// @notice The only invariant fuzz target. Guards are computed from independent state.
    function act(uint8 operation, uint8 actorSeed, uint8 receiverSeed, uint256 seed) external {
        uint8 op = operation % 18;
        uint8 a = actorSeed % 4;
        uint8 b = receiverSeed % 4;
        if (op == 0) {
            if (paused || mode != 0) return;
            uint256 x = _amount(seed,cash[a],1e9);
            uint256 minted = _mintQuote(x,sub);
            if (minted == 0) return;
            vm.prank(actors[a]); assertEq(manager.deposit(x,actors[b],minted),minted);
            cash[a] -= x; treasury += x; _pay(_fee(x,sub)); holdings[b] += minted; supply += minted; ++flows;
        } else if (op == 1) {
            if (paused || mode != 0) return;
            uint256 x = _amount(seed,holdings[a],1e21);
            uint256 gross = _gross(x); uint256 fee = _fee(gross,red); uint256 net = gross-fee;
            if (net == 0 || gross > _liquidity()) return;
            vm.prank(actors[a]); assertEq(manager.redeem(x,actors[b],actors[a],net),net);
            holdings[a] -= x; supply -= x; treasury -= net; cash[b] += net; _pay(fee); ++flows;
        } else if (op == 2 || op == 3) {
            if (paused || mode != 1 || entries.length >= MAX_REQUESTS) return;
            uint8 kind = op-2;
            uint256 x = kind == 0 ? _amount(seed,cash[a],1e9) : _amount(seed,holdings[a],1e21);
            if (x == 0) return;
            uint16 fee = kind == 0 ? sub : red;
            uint256 gross = _gross(x);
            uint256 limit = receiverSeed & 8 != 0 ? (kind == 0 ? _mintQuote(x,fee) : gross-_fee(gross,fee)) : 0;
            uint64 deadline = receiverSeed & 4 != 0 ? clock+30 : 0;
            vm.prank(actors[a]);
            uint256 id = kind == 0 ? manager.requestDeposit(x,actors[b],limit,deadline)
                : manager.requestRedeem(x,actors[b],limit,deadline);
            assertEq(id,entries.length+1);
            entries.push(Entry(kind,a,b,1,fee,deadline,x,x,limit));
            if (kind == 0) { cash[a] -= x; treasury += x; assetReserve += x; }
            else { holdings[a] -= x; shareReserve += x; }
        } else if (op >= 4 && op <= 6) {
            if (entries.length == 0) return;
            uint256 id = 1 + seed % entries.length;
            Entry storage e = entries[id-1];
            uint8 status = _status(e);
            if (e.reserve == 0) return;
            uint256 x = e.reserve;
            if (op == 4) {
                if (paused || mode != 1 || status != 1) return;
                if (e.kind == 0) {
                    uint256 minted = _mintQuote(x,e.fee);
                    if (minted == 0 || minted < e.limit) return;
                    manager.processDeposit(id,minted,REF);
                    assetReserve -= x; _pay(_fee(x,e.fee)); holdings[e.receiver] += minted; supply += minted;
                } else {
                    uint256 gross = _gross(x); uint256 fee = _fee(gross,e.fee); uint256 net = gross-fee;
                    if (net == 0 || net < e.limit || gross > _liquidity()) return;
                    manager.processRedeem(id,net,REF);
                    shareReserve -= x; supply -= x; treasury -= net; cash[e.receiver] += net; _pay(fee);
                }
                e.reserve = 0; e.status = 3; ++flows; ++settled[e.kind];
            } else if (op == 5) {
                if (status != 1) return;
                vm.prank(actors[e.payer]);
                if (e.kind == 0) manager.cancelDeposit(id); else manager.cancelRedeem(id);
                e.status = 4;
            } else {
                if (status != 4 && status != 5) return;
                vm.prank(actors[e.payer]);
                if (e.kind == 0) {
                    manager.claimCanceledDeposit(id); treasury -= x; assetReserve -= x; cash[e.payer] += x;
                } else {
                    manager.claimCanceledRedeem(id); shareReserve -= x; holdings[e.payer] += x;
                }
                e.reserve = 0; ++refunded[e.kind]; if (status == 5) ++expiredRefunds;
            }
        } else if (op == 7) {
            uint256 x = _amount(seed,holdings[a],1e21);
            if (a == b || x == 0) return;
            vm.prank(actors[a]); assertTrue(share.transfer(actors[b],x));
            holdings[a] -= x; holdings[b] += x;
        } else if (op == 8) {
            if (assetReserve != 0 || shareReserve != 0) return;
            mode = 1-mode; manager.setMode(mode);
        } else if (op == 9) {
            sub = uint16(seed%1001); red = uint16((seed/1001)%1001); manager.setFees(sub,red);
        } else if (op == 10) {
            retained = !retained; manager.setFeeRecipient(retained ? address(manager) : FEES);
        } else if (op == 11) {
            price = (50+seed%151)*1e16; _publish();
        } else if (op == 12) {
            clock += uint64(1+seed%60); vm.warp(clock);
        } else if (op == 13) {
            paused = !paused; manager.setPaused(paused);
        } else if (op == 14) {
            uint256 x = _amount(seed,cash[a],1e9);
            if (x == 0) return;
            vm.prank(actors[a]); assertTrue(asset.transfer(address(manager),x));
            cash[a] -= x; treasury += x;
        } else if (op == 15) {
            _reject(actors[a],abi.encodeCall(manager.setFees,(uint16(0),uint16(0))),FundKitErrors.FundKit_NotAuthorized.selector);
        } else if (op == 16) {
            if (entries.length == 0) return;
            uint256 id = 1 + seed%entries.length;
            Entry storage e = entries[id-1];
            if (e.reserve == 0 || a == e.payer || _status(e) != 1) return;
            if (e.kind == 0) _reject(actors[a],abi.encodeCall(manager.cancelDeposit,(id)),FundManager.FundManager_NotRequestPayer.selector);
            else _reject(actors[a],abi.encodeCall(manager.cancelRedeem,(id)),FundManager.FundManager_NotRequestOwner.selector);
        } else {
            if (assetReserve == 0 && shareReserve == 0) return;
            _reject(address(this),abi.encodeCall(manager.setMode,(1-mode)),FundManager.FundManager_InvalidParam.selector);
        }
        ++hits[op];
    }

    function assertModel() external view {
        uint256 totalCash = treasury+paidFees;
        uint256 totalShares = shareReserve;
        uint256 sumAssets;
        uint256 sumShares;
        for (uint256 i; i < 4; ++i) {
            assertEq(asset.balanceOf(actors[i]),cash[i],"model: investor asset balance");
            assertEq(share.balanceOf(actors[i]),holdings[i],"model: investor shares");
            totalCash += cash[i]; totalShares += holdings[i];
        }
        assertEq(totalCash,4*INITIAL,"model: total asset conservation");
        assertEq(asset.totalSupply(),totalCash);
        assertEq(asset.balanceOf(address(manager)),treasury);
        assertEq(asset.balanceOf(FEES),paidFees);
        assertEq(totalShares,supply,"model: total share conservation");
        assertEq(share.totalSupply(),supply);
        assertEq(share.balanceOf(address(manager)),shareReserve);
        assertEq(manager.totalEscrowAssets(),assetReserve);
        assertEq(manager.totalEscrowShares(),shareReserve);
        assertGe(treasury,assetReserve);
        assertEq(manager.availableLiquidity(),_liquidity());
        assertEq(manager.flowNonce(),flows);
        assertEq(manager.mode(),mode); assertEq(manager.paused(),paused);
        assertEq(manager.subscriptionFeeBps(),sub); assertEq(manager.redemptionFeeBps(),red);
        assertEq(manager.feeRecipient(),retained ? address(manager) : FEES);
        assertEq(oracle.latest().nav1e18,price); assertEq(oracle.latest().epoch,epoch);
        assertEq(queue.nextId(),entries.length+1);
        for (uint256 i; i < entries.length; ++i) {
            Entry storage e = entries[i]; uint256 id = i+1;
            (FundKitTypes.Request memory q, FundKitTypes.RequestKind k) = queue.getRequest(id);
            assertEq(uint8(k),e.kind); assertEq(uint8(manager.requestKind(id)),e.kind);
            assertEq(q.id,id); assertEq(q.account,actors[e.kind == 0 ? e.receiver : e.payer]);
            assertEq(q.limit,e.limit); assertEq(q.deadline,e.deadline);
            assertEq(uint8(q.status),_status(e)); assertEq(q.amount,e.status == 3 ? 0 : e.original);
            assertEq(manager.requestFeeBps(id),e.fee);
            if (e.kind == 0) {
                assertEq(manager.depositPayer(id),actors[e.payer]);
                assertEq(manager.escrowAssets(id),e.reserve); assertEq(manager.escrowShares(id),0);
                sumAssets += e.reserve;
            } else {
                assertEq(manager.redeemReceiver(id),actors[e.receiver]);
                assertEq(manager.escrowShares(id),e.reserve); assertEq(manager.escrowAssets(id),0);
                sumShares += e.reserve;
            }
        }
        assertEq(sumAssets,assetReserve); assertEq(sumShares,shareReserve);
    }
}

contract ProtocolStatefulInvariantTest is StdInvariant, Test {
    ProtocolStatefulHandler internal handler;
    function setUp() public {
        handler = new ProtocolStatefulHandler();
        address owner = address(handler);
        AccountingAsset asset = new AccountingAsset(6);
        CompliantFundShare.InitParams memory p;
        p.name = "Protocol State"; p.symbol = "STATE"; p.decimals = 18;
        p.owner = owner; p.compliance = address(new ComplianceAllowAll());
        CompliantFundShare share = new CompliantFundShare(p);
        NavOracle oracle = new NavOracle(owner, address(0));
        SettlementQueue queue = new SettlementQueue(owner, address(0));
        FundManager manager = new FundManager(owner, address(asset), address(share), address(oracle),
            address(queue), address(0), address(0), address(0xFEE), 0);
        vm.startPrank(owner);
        queue.setManager(address(manager));
        share.setFundManager(address(manager));
        share.setNavOracle(address(oracle));
        share.setSettlementQueue(address(queue));
        vm.stopPrank();
        handler.initialize(asset,share,manager,queue,oracle);
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = handler.act.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr:address(handler),selectors:selectors}));
    }
    function invariant_modelMatchesEveryModule() public view { handler.assertModel(); }
    function _act(uint8 op,uint8 a,uint8 b,uint256 seed) internal {
        handler.act(op,a,b,seed); handler.assertModel();
    }
    function test_protocolAllActionClassesReachable() public {
        _act(9,0,0,500+1001*300); _act(0,0,1,100e6-1);
        _act(1,1,2,10e18-1); _act(7,1,3,20e18-1);
        _act(8,0,0,0); _act(2,2,3,20e6-1);
        _act(16,0,0,0); _act(17,0,0,0); _act(9,0,0,0);
        _act(4,0,0,0); _act(3,3,2,5e18-1); _act(4,0,0,1);
        _act(2,0,1,10e6-1); _act(5,0,0,2); _act(13,0,0,0); _act(6,0,0,2);
        _act(13,0,0,0); _act(3,1,0,4e18-1); _act(5,0,0,3); _act(6,0,0,3);
        _act(2,0,5,10e6-1); _act(12,0,0,59); _act(6,0,0,4);
        _act(11,0,0,100); _act(14,2,0,100e6-1); _act(15,2,0,0); _act(10,0,0,0);
        _act(8,0,0,0); _act(9,0,0,250+1001*500); _act(0,3,1,10e6-1);
        _act(1,1,2,1e18-1);
        for (uint256 i; i < 18; ++i) assertGt(handler.hits(i),0,"unreached action class");
        for (uint256 i; i < 2; ++i) { assertGt(handler.settled(i),0); assertGt(handler.refunded(i),0); }
        assertGt(handler.expiredRefunds(),0);
    }
    function test_protocolModeChangeWithReserveRejected() public {
        _act(8,0,0,0); _act(2,0,1,10e6-1);
        FundManager manager = handler.manager();
        vm.expectRevert(FundManager.FundManager_InvalidParam.selector);
        vm.prank(address(handler)); manager.setMode(0);
        handler.assertModel();
    }
}
