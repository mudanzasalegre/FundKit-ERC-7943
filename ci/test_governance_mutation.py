import copy
import unittest
from governance_mutation import CASES, mutated, build_report, verify_report
from mutation_campaign import single_test_witness
from release_bundle import ROOT, MANIFEST
from test_mutation_campaign import single_log


def fixture_logs():
    logs = {}
    for ident, _, _, _, suite, test, reason in CASES:
        logs[ident + ".baseline.log"] = single_log(suite, test)
        logs[ident + ".log"] = single_log(suite, test, reason)
    return logs


class GovernanceMutationTests(unittest.TestCase):
    def setUp(self):
        paths = {MANIFEST, "ci/governance_mutation.py", "ci/mutation_campaign.py", *(c[1] for c in CASES)}
        self.ctx = {"source": {p:(ROOT/p).read_bytes() for p in paths}, "commit":"a"*40, "tree":"b"*40}
        self.logs = fixture_logs()

    def test_unique_anchors(self):
        for case in CASES:
            raw = self.ctx["source"][case[1]]
            self.assertEqual(mutated(raw, case), raw.replace(case[2], case[3], 1))
            with self.assertRaises(ValueError): mutated(raw + case[2], case)

    def test_exact_report_and_negative_controls(self):
        report = build_report(self.ctx, self.logs.__getitem__)
        self.assertEqual(report["killed"], 10)
        verify_report(report, self.logs.__getitem__, self.ctx)
        for key, value in (("killed", 3), ("sourceCommit", "c"*40), ("productionApproved", True)):
            with self.assertRaises(ValueError): verify_report({**report, key:value}, self.logs.__getitem__, self.ctx)
        altered = copy.deepcopy(report)
        altered["mutations"][0]["mutatedSha256"] = "0"*64
        with self.assertRaises(ValueError): verify_report(altered, self.logs.__getitem__, self.ctx)

    def test_unrelated_failures_wrong_suite_and_missing_baseline_rejected(self):
        ident, _, _, _, suite, test, reason = CASES[0]
        for raw, code in ((single_log(suite, test, "panic: overflow"),1),
                          (single_log("test/Fake.t.sol:Fake", test, reason),1),
                          (single_log(suite, test),0), (b"Compiler run failed",1),
                          (single_log(suite, test, reason),-9)):
            with self.assertRaises(ValueError): single_test_witness(raw, code, suite, test, reason)
        self.logs[ident + ".baseline.log"] = single_log(suite, test, reason)
        with self.assertRaises(ValueError): build_report(self.ctx, self.logs.__getitem__)
