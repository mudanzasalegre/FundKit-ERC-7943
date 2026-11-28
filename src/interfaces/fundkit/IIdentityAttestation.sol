// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";
import {FundKitTypes} from "./FundKitTypes.sol";

interface IIdentityAttestation is IFundKitModule {
    function register(
        address account,
        FundKitTypes.PackedIdentity calldata payload,
        uint256 deadline,
        bytes calldata signature
    ) external;

    function identityOf(address account) external view returns (FundKitTypes.PackedIdentity memory);
    function nonce(address account, uint32 providerId) external view returns (uint256);
}
