# FundKit — ERC-7943

Independent financial RWA tokenization toolkit: regulated fund shares, NAV and custody attestations, settlement, governance, SDK and API. No relationship to uAgri.

## Status: 2.2.0-rc.2 candidate bootstrap

This repository contains the new Glamsterdam policy modules, RPC and runtime checks, Solidity regression tests, and a deterministic importer for the complete previous release. It is not yet the full imported source tree or a production release.

### Import the complete kit

Clone this repo. Place the original **FundKit-2.1.0-rc.1.zip** outside the checkout. Run Python 3.10+:

```bash
python scripts/import_fundkit.py /path/to/FundKit-2.1.0-rc.1.zip
python scripts/import_fundkit.py /path/to/FundKit-2.1.0-rc.1.zip --apply
python ci/check_release.py
git add -A
git commit -m "Import FundKit 2.2.0-rc.2 candidate"
git push origin main
```

The first invocation is a dry run. It checks the original release manifest and exact source anchors, without writing to your checkout. The second only copies after staging successfully; review the changes before committing. There is no forced push and no blockchain transaction.

### Run standalone tests before importing

```bash
node --test sdk/test/glamsterdam-policy.test.js sdk/test/runtime-code.test.js sdk/test/fork-readiness.test.mjs
```

### Validation

After import, the full CI workflow runs the SDK/API tests, Cancun/Osaka/Amsterdam matrix, and Slither. The existing 2.1 security triage intentionally cannot approve modified source; a fresh review is required.

See [Glamsterdam readiness](docs/GLAMSTERDAM.md). Do not handle real assets until a full build, all execution tests and an independent audit have been completed.
