#!/usr/bin/env python3
"""SMT proof obligations over mathematical integers and selected bitvectors.

Each positive theorem checks assumptions SAT, then assumptions and negated
property UNSAT. Negative controls must be SAT. UNKNOWN is always a failure.
Uses Z3's C API (system libz3 or the lib bundled with z3-solver).
This is not a bytecode verifier. See docs/FORMAL_VERIFICATION.md.
"""
from __future__ import annotations
import ctypes as C
import ctypes.util
import hashlib
import importlib.util
import json
import runpy
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
U = 2**256
M = U - 1
S = 10**36


def load_z3():
    spec = importlib.util.find_spec('z3')
    paths = []
    if spec and spec.origin:
        paths += sorted(Path(spec.origin).parent.joinpath('lib').glob('libz3.so*'))
    system = ctypes.util.find_library('z3')
    if system:
        paths.append(system)
    for path in paths:
        try:
            return C.CDLL(str(path))
        except OSError:
            pass
    raise RuntimeError('Install libz3 or the pinned z3-solver package')


lib = None


def solver_lib():
    global lib
    if lib is None:
        lib = load_z3()
        for name, types, result in [
            ('Z3_mk_config', [], C.c_void_p),
            ('Z3_del_config', [C.c_void_p], None),
            ('Z3_mk_context', [C.c_void_p], C.c_void_p),
            ('Z3_del_context', [C.c_void_p], None),
            ('Z3_eval_smtlib2_string', [C.c_void_p, C.c_char_p], C.c_char_p),
            ('Z3_get_full_version', [], C.c_char_p),
        ]:
            fn = getattr(lib, name)
            fn.argtypes, fn.restype = types, result
    return lib


def solve(program):
    lib = solver_lib()
    cfg = lib.Z3_mk_config()
    ctx = lib.Z3_mk_context(cfg)
    lib.Z3_del_config(cfg)
    try:
        return lib.Z3_eval_smtlib2_string(ctx, program.encode()).decode().strip()
    finally:
        lib.Z3_del_context(ctx)


OBLIGATIONS = []


def theorem(name, variables, assumptions, prop, *, logic='QF_LIA', negative=False, scope='math'):
    prefix = '(set-option :timeout 15000)\n(set-logic ' + logic + ')\n'
    decl = '\n'.join(f'(declare-const {n} Int)' for n in variables.split()) if isinstance(variables, str) else variables[0]
    program = prefix + decl + '\n' + '\n'.join(f'(assert {a})' for a in assumptions)
    # Separate the assumption check from the counterexample query; no vacuous theorems.
    query = program + '\n(check-sat)\n(push)\n(assert (not ' + prop + '))\n(check-sat)\n'
    OBLIGATIONS.append(dict(id=name, scope=scope, expected='sat' if negative else 'unsat', smt=query))


# Full-width CRT reconstruction: product limbs and mulmod residue. hi <= 2^256-2
# follows from x*y <= (2^256-1)^2; residue is (hi+lo) mod (2^256-1).
theorem('MATH-01-crt-high-limb', 'hi lo mm reconstructed',
        [f'(and (<= 0 hi) (< hi {M}) (<= 0 lo) (<= lo {M}))',
         f'(= mm (ite (>= (+ hi lo) {M}) (- (+ hi lo) {M}) (+ hi lo)))',
         f'(= reconstructed (mod (- mm lo (ite (< mm lo) 1 0)) {U}))'],
        '(= reconstructed hi)')
theorem('MATH-02-overflow-threshold', 'hi lo d p',
        [f'(and (<= 0 hi) (< hi {U}) (<= 0 lo) (< lo {U}) (> d 0) (< d {U}))', f'(= p (+ (* hi {U}) lo))'],
        f'(= (>= hi d) (>= p (* d {U})))')
theorem('MATH-03-exact-subtraction-borrow', 'hi lo r hi2 lo2',
        [f'(and (<= 0 hi) (< hi {U}) (<= 0 lo) (< lo {U}) (<= 0 r) (< r {U}))',
         f'(>= (+ (* hi {U}) lo) r)', '(= hi2 (- hi (ite (> r lo) 1 0)))',
         f'(= lo2 (mod (- lo r) {U}))'],
        f'(= (+ (* hi2 {U}) lo2) (- (+ (* hi {U}) lo) r))')
# Exact four-bit seed of the production modular inverse for every odd d.
theorem('MATH-04-inverse-seed', ('(declare-const d (_ BitVec 4))',),
        ['(= ((_ extract 0 0) d) #b1)'], '(= (bvmul d (bvxor (bvmul #x3 d) #x2)) #x1)', logic='QF_BV')
# Algebraic induction: e=1-d*x; next error squares. Starting with divisibility by
# 16, six iterations lift the congruence to 256 bits. EVM wraps modulo 2^256.
theorem('MATH-05-newton-error-squares', 'd x', [],
        '(= (- 1 (* d x (- 2 (* d x)))) (* (- 1 (* d x)) (- 1 (* d x))))', logic='QF_NIA')
theorem('MATH-06-inverse-lift-factorization', 'e k m', ['(= e (* m k))'],
        '(= (* e e) (* m m k k))', logic='QF_NIA')

# Fee numerator is between zero and 10000*assets for configured bps. Model
# Euclidean division explicitly rather than treating machine multiplication as exact.
theorem('FIN-01-fee-bounded', 'a b fee r',
        ['(>= a 0)', '(and (>= b 0) (<= b 10000))', '(>= fee 0)', '(and (>= r 0) (< r 10000))', '(= (* a b) (+ (* 10000 fee) r))'],
        '(and (<= fee a) (>= (- a fee) 0))', logic='QF_NIA')
# These fixed-rate identities complete the corresponding MathSymbolicTest
# bytecode-equivalence checks over every uint32 asset input. The product bounds
# establish that the harness's uint256 multiplication is exact, not modular.
theorem('FIN-05-fee-quarter', 'a', [f'(and (<= 0 a) (< a {2**32}))'],
        f'(and (<= 0 (* a 2500)) (< (* a 2500) {U}) (= (div (* a 2500) 10000) (div a 4)))')
theorem('FIN-06-fee-full-rate', 'a', [f'(and (<= 0 a) (< a {2**32}))'],
        f'(and (<= 0 (* a 10000)) (< (* a 10000) {U}) (= (div (* a 10000) 10000) a))')
theorem('FIN-02-conversion-round-trip', 'a s nav minted paid r1 r2',
        ['(and (>= a 0) (> s 0) (> nav 0) (>= minted 0) (>= paid 0))',
         '(and (<= 0 r1) (< r1 nav) (<= 0 r2) (< r2 s))',
         '(= (* a s) (+ (* minted nav) r1))', '(= (* minted nav) (+ (* paid s) r2))'],
        '(<= paid a)', logic='QF_NIA')
theorem('FIN-03-fee-ceiling', 'fee scale supply q r c',
        ['(and (>= fee 0) (> scale 0) (> supply 0) (>= q 0) (<= 0 r) (< r supply))',
         '(= (* fee scale) (+ (* q supply) r))', '(= c (+ q (ite (= r 0) 0 1)))'],
        '(and (>= (* c supply) (* fee scale)) (< (- (* c supply) (* fee scale)) supply))', logic='QF_NIA')
theorem('FIN-04-fixed-request-fee', 'a rate original current q r',
        ['(and (>= a 0) (<= 0 original) (<= original 10000) (<= 0 current) (<= current 10000))',
         '(= rate original)', '(= (* a rate) (+ (* q 10000) r))', '(and (<= 0 r) (< r 10000))'],
        '(= q (div (* a original) 10000))', logic='QF_NIA')

# Abstract state transitions; guards mirror FundManager. Internal treasury,
# exact non-rebasing tokens, successful transaction, fees paid externally.
theorem('ACC-01-deposit-reservation', 'b e a', ['(and (>= b e) (>= e 0) (> a 0))'],
        '(and (>= (+ b a) (+ e a)) (= (- (+ b a) (+ e a)) (- b e)))', scope='state-model')
theorem('ACC-02-redeem-reserve', 'b e gross fee',
        ['(and (>= b e) (>= e 0) (>= gross fee) (>= fee 0) (<= gross (- b e)))'],
        '(and (>= (- b (- gross fee) fee) e) (= (- b (- gross fee) fee) (- b gross)))', scope='state-model')
theorem('ACC-03-refund-reserve', 'b e a', ['(and (>= b e) (>= e a) (> a 0))'],
        '(and (>= (- b a) (- e a)) (= (- (- b a) (- e a)) (- b e)))', scope='state-model')
theorem('ACC-04-process-deposit', 'b e a fee', ['(and (>= b e) (>= e a) (> a 0) (<= 0 fee) (<= fee a))'],
        '(and (>= (- b fee) (- e a)) (= (- (- b fee) (- e a)) (+ (- b e) (- a fee))))', scope='state-model')
theorem('ACC-05-share-escrow', 'a b escrow supply x',
        ['(and (>= a x) (> x 0) (>= b 0) (>= escrow 0) (= supply (+ a b escrow)))'],
        '(= supply (+ (- a x) b (+ escrow x)))', scope='state-model')
theorem('ACC-06-share-burn', 'a b escrow supply x',
        ['(and (>= a 0) (>= b 0) (>= escrow x) (> x 0) (= supply (+ a b escrow)))'],
        '(= (- supply x) (+ a b (- escrow x)))', scope='state-model')
theorem('ACC-07-share-refund', 'a b escrow supply x',
        ['(and (>= a 0) (>= b 0) (>= escrow x) (> x 0) (= supply (+ a b escrow)))'],
        '(= supply (+ (+ a x) b (- escrow x)))', scope='state-model')
theorem('ACC-08-no-double-refund', 'e claimed remaining', ['(> e 0)', '(= claimed e)', '(= remaining (- e claimed))'],
        '(not (> remaining 0))', scope='state-model')
# Status encoding local to the model: 1 pending, 2 processed, 3 canceled, 4 expired.
theorem('ACC-09-terminal-settlement', 'status amount nextStatus nextAmount',
        ['(= status 1)', '(> amount 0)', '(= nextStatus 2)', '(= nextAmount 0)'],
        '(not (and (= nextStatus 1) (> nextAmount 0)))', scope='state-model')
theorem('ACC-10-no-mode-change-with-reserves', 'a s mode targetMode allowed',
        ['(and (>= a 0) (>= s 0) (distinct mode targetMode))', '(= allowed (ite (and (= a 0) (= s 0)) 1 0))', '(= allowed 1)'],
        '(and (= a 0) (= s 0))', scope='state-model')

# Reward global dust branch mirrors _distributionIncrement. The previous carry
# may exceed current supply after burn; divide it before adding bounded residues.
theorem('YIELD-01-remainder-carry', 's rf rc carry r',
        ['(and (> s 0) (<= 0 rf) (< rf s) (<= 0 rc) (< rc s))',
         '(= carry (ite (>= rf (- s rc)) 1 0))', '(= r (ite (= carry 1) (- rf (- s rc)) (+ rf rc)))'],
        '(and (<= 0 r) (< r s) (= (+ (* carry s) r) (+ rf rc)))', logic='QF_NIA')
theorem('YIELD-02-global-numerator-conserved', 's qf qc rf rc carry r f c',
        ['(and (> s 0) (<= 0 qf) (<= 0 qc) (<= 0 rf) (< rf s) (<= 0 rc) (< rc s))',
         '(= f (+ (* qf s) rf))', '(= c (+ (* qc s) rc))',
         '(= carry (ite (>= rf (- s rc)) 1 0))', '(= r (ite (= carry 1) (- rf (- s rc)) (+ rf rc)))'],
        '(= (+ f c) (+ (* (+ qf qc carry) s) r))', logic='QF_NIA')
theorem('YIELD-03-account-fraction-conserved', 'whole f old q r',
        [f'(and (>= whole 0) (<= 0 f) (< f {S}) (<= 0 old) (< old {S}))',
         f'(= q (+ whole (div (+ f old) {S})))', f'(= r (mod (+ f old) {S}))'],
        f'(and (<= 0 r) (< r {S}) (= (+ (* q {S}) r) (+ (* whole {S}) f old)))')
theorem('YIELD-04-transfer-no-retroactive-reward', 'a b delta x',
        ['(and (>= a x) (>= x 0) (>= b 0) (>= delta 0))'],
        '(= (+ (* a delta) (* b delta)) (+ (* (- a x) delta) (* (+ b x) delta)))', logic='QF_NIA')
theorem('YIELD-05-claim-conservation', 'funded paid liability amount',
        ['(and (>= funded 0) (>= paid 0) (>= liability amount) (>= amount 0) (<= (+ paid liability) funded))'],
        '(<= (+ (+ paid amount) (- liability amount)) funded)', scope='state-model')

# Guard models for the access and lifecycle logic. These are specification checks;
# actual function authorization is tested independently in Foundry.
theorem('SEC-01-owner-bound-redemption', 'caller holder allowed',
        ['(= allowed (ite (= caller holder) 1 0))', '(= allowed 1)'],
        '(= caller holder)', scope='state-model')
theorem('SEC-02-guardian-no-double-consumption', 'status nextStatus',
        ['(= status 1)', '(= nextStatus 2)'], '(distinct nextStatus 1)', scope='state-model')
theorem('SEC-03-timelock-time-bound', 'now ready allowed',
        ['(> ready 0)', '(= allowed (ite (>= now ready) 1 0))', '(= allowed 1)'],
        '(>= now ready)', scope='state-model')
theorem('SEC-04-high-water-monotonic', 'old net next',
        ['(and (>= old 0) (>= net 0))', '(= next (ite (> net old) net old))'],
        '(>= next old)', scope='state-model')

theorem('SEC-05-recipient-required-with-escrow', 'a s sub red cleared allowed',
        ['(and (>= a 0) (>= s 0) (>= sub 0) (>= red 0))', '(= cleared 1)',
         '(= allowed (ite (and (= a 0) (= s 0) (= sub 0) (= red 0)) 1 0))', '(= allowed 1)'],
        '(and (= a 0) (= s 0) (= sub 0) (= red 0))', scope='state-model')
theorem('YIELD-06-fraction-addition-fits-uint256', 'f r',
        [f'(and (<= 0 f) (< f {S}) (<= 0 r) (< r {S}))'], f'(< (+ f r) {U})')

# Countermodels: these should be SAT, demonstrating guards and rounding matter.
theorem('NEG-01-unreserved-redemption', 'b e gross', ['(and (> e 0) (>= b e) (> gross 0) (<= gross b))'],
        '(>= (- b gross) e)', negative=True, scope='negative-control')
theorem('NEG-02-round-up-mint', 'a s n m paid', ['(and (> a 0) (> s 0) (> n 0))', '(= m (div (+ (* a s) (- n 1)) n))', '(= paid (div (* m n) s))'],
        '(<= paid a)', negative=True, logic='QF_NIA', scope='negative-control')
theorem('NEG-03-double-refund', 'b e a', ['(and (= b e) (>= e a) (> a 0))'],
        '(>= (- b a a) (- e a))', negative=True, scope='negative-control')


# Exact source-bound extension; runpy also works when the packet verifier loads this file.
runpy.run_path(str(ROOT / "formal/protocol.py"))["register"](theorem)
runpy.run_path(str(ROOT / "formal/composition.py"))["register"](theorem)

def main():
    lib = solver_lib()
    report = {'solver': lib.Z3_get_full_version().decode(), 'scope': 'abstract arithmetic/state obligations; not full EVM equivalence', 'obligations': [], 'source_sha256': {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((ROOT/'src').rglob('*.sol'))}}
    folder = ROOT / 'reports' / 'formal'; folder.mkdir(parents=True, exist_ok=True)
    smt = folder / 'smt'; smt.mkdir(exist_ok=True)
    failures = 0
    for o in OBLIGATIONS:
        start = time.monotonic(); actual = solve(o['smt']).splitlines(); expected = ['sat', o['expected']]
        passed = actual == expected
        # Explicit solver scripts make the result independently replayable.
        (smt/(o['id']+'.smt2')).write_text(o['smt']+'(exit)\n')
        report['obligations'].append({**{k:v for k,v in o.items() if k!='smt'},'result':actual,'passed':passed,'milliseconds':round((time.monotonic()-start)*1000,2),'query_sha256':hashlib.sha256(o['smt'].encode()).hexdigest(), **({'counterexample':solve(o['smt']+'(get-model)\n')} if passed and o['expected']=='sat' else {})})
        print(('PASS' if passed else 'FAIL'),o['id'],actual,flush=True)
        failures += not passed
    report['passed'] = len(OBLIGATIONS)-failures; report['failed'] = failures
    (folder/'proof-results.json').write_text(json.dumps(report,indent=2)+'\n')
    print(f"{report['passed']}/{len(OBLIGATIONS)} obligations and negative controls passed.")
    return int(bool(failures))

if __name__ == '__main__':
    sys.exit(main())
