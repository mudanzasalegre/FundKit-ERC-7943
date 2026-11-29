"""Compositional transition lemmas for the bounded protocol reference ledger.
Mathematical integers unless marked QF_BV. These are specification theorems,
not a proof that arbitrary EVM executions refine the specification.
"""


def register(theorem):
    # a,b: two participating asset accounts; o: all other investor assets.
    # t: treasury, f: external fee receiver, e: pending deposit reserve.
    cash = "a b o t f e"
    inv = "(and (>= a 0) (>= b 0) (>= o 0) (>= f 0) (>= t e) (>= e 0))"
    base = [inv]
    scope = "protocol-transition-model"
    theorem("PROTO-01-instant-deposit", cash+" x fee p", base+[
        "(and (> x 0) (<= x a) (<= 0 fee) (<= fee x))",
        "(or (= p 0) (= p fee))"],
        "(and (>= (- a x) 0) (>= (+ t x (- p)) e) (= (+ (- a x) b o (+ t x (- p)) (+ f p)) (+ a b o t f)))", scope=scope)
    theorem("PROTO-02-deposit-reserve", cash+" x", base+["(and (> x 0) (<= x a))"],
        "(and (>= (- a x) 0) (>= (+ t x) (+ e x)) (= (- (+ t x) (+ e x)) (- t e)) (= (+ (- a x) b o (+ t x) f) (+ a b o t f)))", scope=scope)
    theorem("PROTO-03-deposit-settlement", cash+" x fee p", base+[
        "(and (> x 0) (<= x e) (<= 0 fee) (<= fee x))", "(or (= p 0) (= p fee))"],
        "(and (>= (- t p) (- e x)) (>= (- e x) 0) (= (+ a b o (- t p) (+ f p)) (+ a b o t f)) (= (- (- t p) (- e x)) (+ (- t e) (- x p))))", scope=scope)
    theorem("PROTO-04-deposit-refund", cash+" x", base+["(and (> x 0) (<= x e))"],
        "(and (>= (- t x) (- e x)) (>= (- e x) 0) (= (- (- t x) (- e x)) (- t e)) (= (+ (+ a x) b o (- t x) f) (+ a b o t f)))", scope=scope)
    theorem("PROTO-05-redemption-routing", cash+" gross fee p net", base+[
        "(and (> gross 0) (<= gross (- t e)) (<= 0 fee) (< fee gross))",
        "(= net (- gross fee))", "(or (= p 0) (= p fee))"],
        "(and (>= (- t net p) e) (>= net 0) (= (+ a (+ b net) o (- t net p) (+ f p)) (+ a b o t f)))", scope=scope)
    shares = "h k others esc supply"
    sinv = "(and (>= h 0) (>= k 0) (>= others 0) (>= esc 0) (= supply (+ h k others esc)))"
    theorem("PROTO-06-share-transfer", shares+" x", [sinv,"(and (> x 0) (<= x h))"],
        "(and (>= (- h x) 0) (= (+ (- h x) (+ k x) others esc) supply))", scope=scope)
    theorem("PROTO-07-redemption-reserve", shares+" x", [sinv,"(and (> x 0) (<= x h))"],
        "(and (>= (- h x) 0) (= (+ (- h x) k others (+ esc x)) supply))", scope=scope)
    theorem("PROTO-08-redemption-burn", shares+" x", [sinv,"(and (> x 0) (<= x esc))"],
        "(and (>= (- esc x) 0) (>= (- supply x) 0) (= (+ h k others (- esc x)) (- supply x)))", scope=scope)
    theorem("PROTO-09-redemption-refund", shares+" x", [sinv,"(and (> x 0) (<= x esc))"],
        "(and (>= (- esc x) 0) (= (+ (+ h x) k others (- esc x)) supply))", scope=scope)
    theorem("PROTO-10-deposit-issuance", shares+" minted", [sinv,"(> minted 0)"],
        "(= (+ h (+ k minted) others esc) (+ supply minted))", scope=scope)
    theorem("PROTO-11-reserve-isolation", "total first second others", [
        "(and (> first 0) (> second 0) (>= others 0))", "(= total (+ first second others))"],
        "(and (= (- total first) (+ second others)) (>= (- total first) second))", scope=scope)
    # Two requests by distinct payers; settle one, refund the other. The original
    # reserve e is preserved, fee destination may be external or internal.
    theorem("PROTO-12-interleaved-deposits", cash+" x y fee p", base+[
        "(and (> x 0) (<= x a) (> y 0) (<= y b) (<= 0 fee) (<= fee x))",
        "(or (= p 0) (= p fee))"],
        "(and (>= (- (+ t x y) p y) e) (= (+ (- a x) (+ (- b y) y) o (- (+ t x y) p y) (+ f p)) (+ a b o t f)))", scope=scope)

    # q1/q2 are exact Euclidean quotients of two numerators. For fees the
    # denominator is 10000; for 6/18 decimal redemptions it is 10^30.
    for name, d in (("FIN-07-split-fee-floor",10000),("FIN-08-split-redemption-floor",10**30)):
        theorem(name,"n1 n2 q1 q2 r1 r2 q",[
            f"(and (>= q1 0) (>= q2 0) (<= 0 r1) (< r1 {d}) (<= 0 r2) (< r2 {d}))",
            f"(= n1 (+ (* q1 {d}) r1))",f"(= n2 (+ (* q2 {d}) r2))",f"(= q (div (+ n1 n2) {d}))"],
            "(and (>= q (+ q1 q2)) (<= q (+ q1 q2 1)))")

    # Three-bit masks are an abstract finite voting model, not EIP-712 validation.
    decl = ("(declare-const votes (_ BitVec 3))\n(declare-const veto (_ BitVec 3))\n(declare-const bit (_ BitVec 3))",)
    bit = "(or (= bit #b001) (= bit #b010) (= bit #b100))"
    theorem("GOV-01-veto-monotone", decl, [bit],
        "(= (bvand (bvor veto bit) veto) veto)",logic="QF_BV",scope=scope)
    theorem("GOV-02-revocation-isolated", decl,[bit],
        "(and (= (bvand (bvand votes (bvnot bit)) bit) #b000) (= (bvor (bvand votes (bvnot bit)) (bvand votes bit)) votes) (= (bvand (bvor veto bit) bit) bit))",logic="QF_BV",scope=scope)
    theorem("GOV-03-revoke-then-relay", decl,[bit],
        "(= (ite (= (bvand (bvor veto bit) bit) #b000) (bvor (bvand votes (bvnot bit)) bit) (bvand votes (bvnot bit))) (bvand votes (bvnot bit)))",logic="QF_BV",scope=scope)
    theorem("NEG-04-double-fee-debit",cash+" x fee",base+[
        "(and (> fee 0) (<= (* 2 fee) x) (<= x a))"],
        "(= (+ (- a x) b o (+ t x (- (* 2 fee))) (+ f fee)) (+ a b o t f))",negative=True,scope="negative-control")
    theorem("NEG-05-refund-wrong-payer","payer beneficiary x",["(and (> x 0) (>= payer x) (>= beneficiary 0))"],
        "(and (= (- payer x) payer) (= (+ beneficiary x) beneficiary))",negative=True,scope="negative-control")
    theorem("NEG-06-unguarded-relay",decl,[bit],
        "(= (bvand (bvor (bvand votes (bvnot bit)) bit) bit) #b000)",logic="QF_BV",negative=True,scope="negative-control")
