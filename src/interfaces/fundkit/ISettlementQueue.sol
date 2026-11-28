// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";
import {FundKitTypes} from "./FundKitTypes.sol";

interface ISettlementQueue is IFundKitModule {
    event RequestCreated(
        uint256 indexed id,
        FundKitTypes.RequestKind kind,
        address indexed account,
        uint256 amount,
        uint256 limit,
        uint64 deadline
    );
    event RequestCanceled(uint256 indexed id);
    event RequestProcessed(uint256 indexed id, uint256 fillAmount, bool fullyProcessed);

    function requestDeposit(address account, uint256 assets, uint256 minSharesOut, uint64 deadline)
        external
        returns (uint256 id);
    function requestRedeem(address account, uint256 shares, uint256 minAssetsOut, uint64 deadline)
        external
        returns (uint256 id);

    function cancel(uint256 id) external;

    // batchProcess para backoffice (gas-opt). `fillAmount` depende del kind.
    function batchProcess(uint256[] calldata ids, uint256[] calldata fillAmounts, bool[] calldata finalize)
        external;

    function getRequest(uint256 id)
        external
        view
        returns (FundKitTypes.Request memory r, FundKitTypes.RequestKind kind);

    function processSingle(uint256 id, uint256 fillAmount, bool finalize) external;
}
