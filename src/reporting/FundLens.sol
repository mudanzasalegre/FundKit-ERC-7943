// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {FundManager} from "../fund/FundManager.sol";
import {FundKitTypes} from "../interfaces/fundkit/FundKitTypes.sol";
import {INavOracle} from "../interfaces/fundkit/INavOracle.sol";
import {ICustodyOracle} from "../interfaces/fundkit/ICustodyOracle.sol";

interface ILensShare {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function getFrozenTokens(address account) external view returns (uint256);
    function canSend(address account) external view returns (bool);
    function canReceive(address account) external view returns (bool);
}

/// @notice Stateless reporting helper; NAV-derived AUM is an estimate, not an on-chain solvency assertion.
contract FundLens {
    struct State {
        uint256 supply;
        FundKitTypes.NavData nav;
        FundKitTypes.CustodyData custody;
        uint256 navImpliedAssets;
        uint256 availableLiquidity;
        uint256 escrowAssets;
        uint256 escrowShares;
        bool navUsable;
        bool custodyFresh;
        bool paused;
        bool subscriptionsOpen;
        uint8 mode;
    }

    function snapshot(address managerAddress) external view returns (State memory s) {
        FundManager m = FundManager(managerAddress);
        s.supply = ILensShare(m.shareToken()).totalSupply();
        s.escrowAssets = m.totalEscrowAssets();
        s.escrowShares = m.totalEscrowShares();
        s.availableLiquidity = m.availableLiquidity();
        s.paused = m.paused();
        s.mode = m.mode();
        s.subscriptionsOpen = m.subscriptionsOpen();
        try INavOracle(m.navOracle()).latest() returns (FundKitTypes.NavData memory n) {
            s.nav = n;
        } catch {}
        if (s.nav.nav1e18 != 0) {
            try m.assetsAtNav(s.supply, s.nav.nav1e18) returns (uint256 a) {
                s.navImpliedAssets = a;
            } catch {}
        }
        try m.navForFees() returns (FundKitTypes.NavData memory n) {
            s.navUsable = n.nav1e18 != 0;
        } catch {}
        address custody = m.custodyOracle();
        if (custody != address(0)) {
            try ICustodyOracle(custody).latest() returns (FundKitTypes.CustodyData memory c) {
                s.custody = c;
            } catch {}
            try ICustodyOracle(custody).isFresh(m.custodyMaxAgeSeconds()) returns (bool f) {
                s.custodyFresh = f;
            } catch {}
        }
    }

    function investor(address shareAddress, address account)
        external
        view
        returns (uint256 balance, uint256 frozen, uint256 unfrozen, bool canSend, bool canReceive)
    {
        ILensShare share = ILensShare(shareAddress);
        balance = share.balanceOf(account);
        frozen = share.getFrozenTokens(account);
        unfrozen = frozen >= balance ? 0 : balance - frozen;
        canSend = share.canSend(account);
        canReceive = share.canReceive(account);
    }
}
