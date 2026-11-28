# FundKit — ERC-7943

Independent financial RWA tokenization toolkit: regulated fund shares, NAV and custody attestations, settlement, governance, SDK and API.

## Repository status

This is the initial repository bootstrap for **2.2.0-rc.2 Glamsterdam Readiness**. It includes the standalone RPC pricing probe, runtime bytecode check and their regression tests. The complete FundKit source distribution must still be imported. This initial tree is not a deployable release.

```bash
node --test sdk/test/fork-readiness.test.mjs sdk/test/runtime-code.test.js
```

The RPC probe only makes read-only requests and checks the state-creation gas pricing family. It cannot certify full fork support or financial security.

## Release gate

The full release requires a clean build, financial and permission tests on Cancun, Osaka and Amsterdam, mined-receipt integration evidence on a correctly configured Amsterdam execution engine, fresh security triage, and independent security review. Do not use this bootstrap or any unaudited candidate to manage real assets.

FundKit is independent of uAgri.
