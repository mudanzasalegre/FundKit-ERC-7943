// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IFundKitModule} from "./IFundKitModule.sol";
import {FundKitTypes} from "./FundKitTypes.sol";

interface IComplianceModule is IFundKitModule {
    // MUST: view, no revert (recomendado; el token además hace fail-closed).
    function canTransact(address account) external view returns (bool);
    function canTransfer(address from, address to, uint256 amount) external view returns (bool);

    // OPTIONAL (UX): reason code sin filtrar PII
    function transferStatus(address from, address to, uint256 amount)
        external
        view
        returns (bool ok, FundKitTypes.BlockReason reason);

    // Mutables: actualizan contadores/caps (pueden revertir).
    function onTransfer(address from, address to, uint256 amount) external;
    function onMint(address to, uint256 amount) external;
    function onBurn(address from, uint256 amount) external;
    function onForcedTransfer(address from, address to, uint256 amount) external;
}
