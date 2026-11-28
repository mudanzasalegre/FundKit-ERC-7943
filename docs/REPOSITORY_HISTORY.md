# Repository history and main consolidation

`main` is the canonical development branch for FundKit 3.0. The consolidation baseline was **`3.0.0-rc.3`**, an engineering candidate that was not approved for production. Subsequent hardening begins on `main`; see the current package manifest and release status. Consolidation is tracked in [pull request #8](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/8).

## Preserved integration history

Before consolidation, `main` pointed to [`56818924356a9f35f8d12b70cf1d61dd5658ac19`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/56818924356a9f35f8d12b70cf1d61dd5658ac19). The nine integration branch heads below form a single ancestry chain. Each earlier head is an ancestor of the latest reviewed candidate, and the former `main` head is also an ancestor of that candidate. There are no commits unique to an earlier integration branch that would need a separate implementation merge.

The table records the branch heads **before the consolidation documentation update**. It is an immutable provenance index, not a claim that the deleted branch names remain resolvable.

| Historical branch | Recorded head | Pull request |
| --- | --- | --- |
| `integration/2.2.0-rc.3` | [`623df6f0e8c38926df714b5d6f289cf25db63f60`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/623df6f0e8c38926df714b5d6f289cf25db63f60) | [#1](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/1) |
| `integration/2.3.0-rc.1` | [`0e6cd56d7baf370e9c6967591cd7bf8eca2f1dd7`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/0e6cd56d7baf370e9c6967591cd7bf8eca2f1dd7) | [#2](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/2) |
| `integration/2.4.0-rc.1` | [`9b4b00c7522d4a2316d508049dc1805469de310f`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/9b4b00c7522d4a2316d508049dc1805469de310f) | [#3](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/3) |
| `integration/2.5.0-rc.1` | [`3feaf0960d810e53b39c761c63cbc62323f05f9b`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/3feaf0960d810e53b39c761c63cbc62323f05f9b) | [#4](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/4) |
| `integration/2.6.0-rc.1` | [`cec9e4688c4f1dfb546593f4abf13caceefb946e`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/cec9e4688c4f1dfb546593f4abf13caceefb946e) | [#5](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/5) |
| `integration/2.7.0-rc.1` | [`ca5342f3444aa60ee135eb9f56ccde767a451bd6`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/ca5342f3444aa60ee135eb9f56ccde767a451bd6) | [#6](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/6) |
| `integration/3.0.0-rc.1` | [`9163752bfcef565dd758e95ad025525c6b6da7b5`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/9163752bfcef565dd758e95ad025525c6b6da7b5) | Continued by [#7](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/7) |
| `integration/3.0.0-rc.2` | [`5f7c966a8c132978ee085c20226a5c5d6182f51b`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/5f7c966a8c132978ee085c20226a5c5d6182f51b) | [#7](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/7) |
| `integration/3.0.0-rc.3` | [`2bf0930b2f160517e80d556c8b372de5faf0a5b5`](https://github.com/mudanzasalegre/FundKit-ERC-7943/commit/2bf0930b2f160517e80d556c8b372de5faf0a5b5) | [#8](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/8) |

## Consolidation rules

1. Merge the latest candidate into `main` using a regular merge commit, preserving the original commits and their parent relationships.
2. Run all five engineering workflows on the resulting `main` commit. Previous successful runs remain evidence for their original commit only.
3. Verify that every recorded branch head is reachable from the new `main` before deleting its branch reference. The original commits remain in `main` history and are linked above.
4. Close superseded pull requests if GitHub has not marked them as merged, recording that their changes were incorporated through #8. A closed historical PR is not a missing implementation.
5. Remove the integrated branch references after the ancestry and verification checks. Future work starts from `main` on new task branches.

The final merge SHA and PR disposition are recorded in [#8](https://github.com/mudanzasalegre/FundKit-ERC-7943/pull/8). The live [branch list](https://github.com/mudanzasalegre/FundKit-ERC-7943/branches) and [main workflow runs](https://github.com/mudanzasalegre/FundKit-ERC-7943/actions?query=branch%3Amain) show the current repository state. This document does not attempt to include its own future commit hash.

## Evidence and release status

The last verified pre-consolidation candidate is `2bf0930b2f160517e80d556c8b372de5faf0a5b5`, with tree `d3041136f32fc7152136c47e1dd964bdebdd8a21`. Its five successful push workflows are linked in [Release status](RELEASE_STATUS.md). Its evidence cannot certify a later commit, even if the later change consists mainly of documentation.

For any current review, pin the full commit SHA and use the matching successful workflow runs and verified audit packet described in [Evidence closure](EVIDENCE_CLOSURE.md). Checked-in older reports retain their original provenance and scope.

Merging the engineering candidate into `main` does not assert an independent audit opinion, a completed public fund lifecycle, production authorization, or a stable `3.0.0` release. Those decisions require the separately documented evidence and approvals.
