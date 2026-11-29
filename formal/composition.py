"""External-treasury and failure-transition specifications, not full EVM refinement."""
def register(theorem):
    scope = "cross-module-transition-model"
    base = ["(and (>= payer 0) (>= receiver 0) (>= vault 0) (>= manager reserve) (>= reserve 0) (>= feeAccount 0))"]
    cash = "payer receiver vault manager reserve feeAccount"
    theorem("XMOD-01-external-deposit-reserve", cash+" x", base+["(and (> x 0) (<= x payer))"],
        "(and (= (- (+ manager x) (+ reserve x)) (- manager reserve)) (= (+ (- payer x) receiver vault (+ manager x) feeAccount) (+ payer receiver vault manager feeAccount)))",scope=scope)
    theorem("XMOD-02-external-deposit-settlement",cash+" x fee paid",base+[
        "(and (> x 0) (<= x reserve) (<= 0 fee) (<= fee x))","(or (= paid 0) (= paid fee))"],
        "(and (>= (- manager x) (- reserve x)) (>= (+ vault x (- paid)) 0) (= (+ payer receiver (+ vault x (- paid)) (- manager x) (+ feeAccount paid)) (+ payer receiver vault manager feeAccount)))",scope=scope)
    theorem("XMOD-03-external-redemption",cash+" gross fee paid net",base+[
        "(and (> gross 0) (<= gross vault) (<= 0 fee) (< fee gross))","(= net (- gross fee))","(or (= paid 0) (= paid fee))"],
        "(and (>= (- vault net paid) 0) (= (+ payer (+ receiver net) (- vault net paid) manager (+ feeAccount paid)) (+ payer receiver vault manager feeAccount)))",scope=scope)
    theorem("XMOD-04-external-cash-refund",cash+" x",base+["(and (> x 0) (<= x reserve))"],
        "(and (>= (- manager x) (- reserve x)) (= (+ (+ payer x) receiver vault (- manager x) feeAccount) (+ payer receiver vault manager feeAccount)))",scope=scope)
    theorem("XMOD-05-frozen-balance-bound","balance frozen amount free",[
        "(and (>= balance 0) (>= frozen 0) (> amount 0))","(= free (ite (> balance frozen) (- balance frozen) 0))","(<= amount free)"],
        "(and (>= (- balance amount) frozen) (>= (- balance amount) 0))",scope=scope)
    # A committed settlement must satisfy every independent gate, not just any one.
    flags="eligible custody nav liquidity hook committed"
    binary="(and "+" ".join("(or (= "+x+" 0) (= "+x+" 1))" for x in flags.split())+")"
    theorem("XMOD-06-conjunctive-settlement",flags,[binary,
        "(= committed (ite (and (= eligible 1) (= custody 1) (= nav 1) (= liquidity 1) (= hook 1)) 1 0))",
        "(= committed 1)"],"(and (= eligible 1) (= custody 1) (= nav 1) (= liquidity 1) (= hook 1))",scope=scope)
    theorem("NEG-07-external-escrow-as-liquidity",cash+" gross",base+[
        "(> reserve 0)","(and (> gross 0) (<= gross (+ vault reserve)))"],"(>= (- vault gross) 0)",negative=True,scope="negative-control")
    theorem("NEG-08-ignore-frozen-balance","balance frozen amount",[
        "(and (> frozen 0) (<= frozen balance) (> amount 0) (<= amount balance))"],"(>= (- balance amount) frozen)",negative=True,scope="negative-control")
