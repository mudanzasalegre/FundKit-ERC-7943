import re
import unittest
from mutation_campaign import (CASES, BASELINE_TESTS, mutated, baseline_record, mutation_record,
                               verify_report, build_report, MANAGER, ECONOMIC_SUITE, ECONOMIC_REASONS)
from release_bundle import ROOT, MANIFEST


def single_log(suite, test, reason=None):
    row = ("[PASS] " if reason is None else "[FAIL: " + reason + "] ") + test + "() (gas: 123)"
    result = "ok. 1 passed; 0 failed" if reason is None else "FAILED. 0 passed; 1 failed"
    return ("Ran 1 test for " + suite + "\n" + row + "\nSuite result: " + result + "; 0 skipped;\n").encode()


def fixture_logs():
    logs = {"baseline.log": ("Ran 7 tests for " + ECONOMIC_SUITE + "\n" +
            "\n".join("[PASS] " + n + "()" for n in BASELINE_TESTS) +
            "\nSuite result: ok. 7 passed; 0 failed; 0 skipped;\n").encode()}
    for case in CASES:
        logs[case[0] + ".log"] = single_log(ECONOMIC_SUITE, case[3], ECONOMIC_REASONS[case[0]])
    return logs


class MutationCampaignTests(unittest.TestCase):
    def setUp(self):
        self.original = (ROOT / MANAGER).read_bytes()
        self.source = {MANAGER:self.original, MANIFEST:b"fixture", "ci/mutation_campaign.py":b"fixture"}
        self.ctx = {"source":self.source,"commit":"a"*40,"tree":"b"*40}
        self.logs = fixture_logs()

    def test_each_mutation_has_unique_anchor_and_changes_exactly_one_occurrence(self):
        for case in CASES:
            data = mutated(self.original, case)
            self.assertNotEqual(data, self.original)
            self.assertEqual(data, self.original.replace(case[1], case[2], 1))
        with self.assertRaises(ValueError): mutated(b"no anchor", CASES[0])

    def test_compile_failure_timeout_or_surviving_mutant_is_not_killed(self):
        case = CASES[0]
        for log,code in [(b"Compiler run failed",1),(self.logs[case[0]+".log"],-9),
                         (("[PASS] "+case[3]+"()\n0 failed").encode(),0),
                         (b"[FAIL] test_unrelated()\n0 passed; 1 failed; 0 skipped",1)]:
            with self.subTest(log=log,code=code),self.assertRaises(ValueError):
                mutation_record(self.original,case,log,code)

    def test_report_checks_exact_source_log_hashes_and_expected_case_set(self):
        baseline = baseline_record(self.logs["baseline.log"],0)
        rows = [mutation_record(self.original,c,self.logs[c[0]+".log"],1) for c in CASES]
        report = build_report(self.source,self.ctx["commit"],self.ctx["tree"],baseline,rows)
        verify_report(report,self.logs.__getitem__,self.ctx)
        for patch in [{"sourceCommit":"c"*40},{"mutations":rows[:-1]},{"killed":0},
                      {"mutations":[{**rows[0],"mutatedSha256":"0"*64},*rows[1:]]}]:
            with self.subTest(patch=patch),self.assertRaises(ValueError):
                verify_report({**report,**patch},self.logs.__getitem__,self.ctx)
        self.logs[CASES[0][0]+".log"] += b"tampered\n"
        with self.assertRaises(ValueError): verify_report(report,self.logs.__getitem__,self.ctx)

    def test_foundry_repeated_failure_summary_is_not_an_extra_execution(self):
        case = CASES[0]
        row = ("[FAIL: assertion failed: 200000000 != 100000000] "+case[3]+"()\n").encode()
        actual = ("Ran 1 test for " + ECONOMIC_SUITE + "\n").encode() + row + b"Suite result: FAILED. 0 passed; 1 failed; 0 skipped;\n"
        summary = b"\nFailing tests:\nEncountered 1 failing test in suite\n" + row
        result = mutation_record(self.original,case,actual+summary,1)
        self.assertEqual(result["status"],"killed")
        with self.assertRaises(ValueError):
            mutation_record(self.original,case,actual+summary.replace(case[3].encode(),b"test_unrelated"),1)
        with self.assertRaises(ValueError):
            mutation_record(self.original,case,actual+row+summary,1)
        with self.assertRaises(ValueError):
            mutation_record(self.original,case,actual+summary+row,1)

    def test_wrong_suite_or_unrelated_assertion_never_counts_as_kill(self):
        case = CASES[0]
        log = self.logs[case[0] + ".log"]
        for raw in (log.replace(ECONOMIC_SUITE.encode(), b"test/Other.t.sol:Other"),
                    log.replace(ECONOMIC_REASONS[case[0]].encode(), b"panic: arithmetic underflow"),
                    log + b"Suite result: ok. 1 passed; 0 failed; 0 skipped;\n"):
            with self.assertRaises(ValueError): mutation_record(self.original, case, raw, 1)

    def test_selector_matches_foundry_signatures_without_matching_prefixes(self):
        from mutation_campaign import match_pattern
        for case in CASES:
            name = case[3]
            pattern = match_pattern(name)
            self.assertIsNotNone(re.fullmatch(pattern, name + "()"))
            self.assertIsNotNone(re.fullmatch(pattern, name))
            self.assertIsNone(re.fullmatch(pattern, name + "Extra()"))
        with self.assertRaises(ValueError):
            match_pattern("unknown")

    def test_baseline_cannot_pass_with_missing_or_skipped_test(self):
        with self.assertRaises(ValueError):
            baseline_record(self.logs["baseline.log"].replace(b"7 passed",b"6 passed"),0)


if __name__ == "__main__":
    unittest.main()
