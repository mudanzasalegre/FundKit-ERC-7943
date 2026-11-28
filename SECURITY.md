# FundKit security policy

FundKit is an **unaudited integration candidate**. Do not deploy it with real assets, reuse mainnet keys, or treat passing tests as regulatory approval. Report suspected vulnerabilities privately to the repository maintainer using GitHub private vulnerability reporting if enabled; otherwise arrange a private contact with the maintainer. Do not post secrets, exploit transactions or investor data in public issues.

The supported review boundary includes exact, non-rebasing tokens with truthful balance getters, reviewed modules, correctly configured governance, independently validated NAV/custody/identity providers and trusted operational RPC/database authorities. Read-only views can expose transient intra-transaction state and must not be used as independent collateral price feeds. No automatic signing or financial intervention is provided by the operations layer.

The release gate checks pinned source, static-analysis dispositions, regression tests and build artifacts. An independent audit of exact code and configuration, public testnet lifecycle, operational security/load review, legal structuring and explicit operator approval are still required for production. See docs/AUDIT_RELEASE_ENGINEERING.md.
