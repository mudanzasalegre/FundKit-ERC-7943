// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

interface IFundManager {
    // 0 INSTANT, 1 QUEUED
    function mode() external view returns (uint8);

    function settlementAsset() external view returns (address);
    function shareToken() external view returns (address);

    // Instant mode
    function deposit(uint256 assets, address receiver, uint256 minSharesOut)
        external
        returns (uint256 sharesOut);
    function redeem(uint256 shares, address receiver, address owner, uint256 minAssetsOut)
        external
        returns (uint256 assetsOut);

    // Queued mode
    function requestDeposit(uint256 assets, address receiver, uint256 minSharesOut, uint64 deadline)
        external
        returns (uint256 requestId);
    function requestRedeem(uint256 shares, address receiver, uint256 minAssetsOut, uint64 deadline)
        external
        returns (uint256 requestId);

    // Backoffice processing (queued)
    function processDeposit(uint256 requestId, uint256 sharesOut, bytes32 ref) external;
    function processRedeem(uint256 requestId, uint256 assetsOut, bytes32 ref) external;
}
