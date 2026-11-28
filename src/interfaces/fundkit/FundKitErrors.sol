// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

library FundKitErrors {
    error FundKit_NotAuthorized();
    error FundKit_InvalidModule();
    error FundKit_InvalidApiVersion();
    error FundKit_InvalidMode();
    error FundKit_Paused();
    error FundKit_StaleNAV();
    error FundKit_CustodyNotFresh();
    error FundKit_BadSignature();
}
