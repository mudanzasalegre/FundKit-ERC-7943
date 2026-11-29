import unittest
from protocol_evidence import SUITE, verify_stateful_log


def valid_log():
    # Synthetic parser fixture; never presented as actual Foundry execution.
    return ("Ran 3 tests for " + SUITE + "\n"
            "[PASS] invariant_modelMatchesEveryModule() (runs: 512, calls: 65536, reverts: 0)\n"
            "[PASS] test_protocolAllActionClassesReachable() (gas: 123)\n"
            "[PASS] test_protocolModeChangeWithReserveRejected() (gas: 123)\n"
            "Suite result: ok. 3 passed; 0 failed; 0 skipped; finished in 1s\n").encode()


class ProtocolEvidenceTests(unittest.TestCase):
    def test_complete_strict_campaign(self):
        self.assertEqual(verify_stateful_log(valid_log())["calls"],65536)

    def test_failed_missing_or_substituted_campaign(self):
        raw = valid_log()
        for changed in (raw.replace(b"reverts: 0",b"reverts: 1"),
                        raw.replace(b"runs: 512",b"runs: 1"),
                        raw.replace(b"calls: 65536",b"calls: 65535"),
                        raw.replace(SUITE.encode(),b"Other.t.sol:Other"),
                        raw.replace(b"test_protocolAllActionClassesReachable",b"test_wrong"),
                        raw + b"[PASS] test_protocolAllActionClassesReachable()\n",
                        raw.replace(b"0 skipped",b"1 skipped"),
                        raw + b"Compiler run failed\n"):
            with self.subTest(changed=changed[-80:]),self.assertRaises(ValueError):
                verify_stateful_log(changed)


from protocol_evidence import CROSS_SUITE, CROSS_NAMES, verify_cross_module_log


def cross_log():
    # Synthetic fixture, not EVM execution evidence.
    rows = ["[PASS] "+n+"() (gas: 123)" for n in sorted(CROSS_NAMES) if not n.startswith("testFuzz")]
    rows.append("[PASS] testFuzz_crossModuleDepositFaultRecovery(uint8,uint64) (runs: 2048, μ: 123, ~: 123)")
    return ("Ran 9 tests for "+CROSS_SUITE+"\n"+"\n".join(rows)+
            "\nSuite result: ok. 9 passed; 0 failed; 0 skipped; finished in 1s\n").encode()


class CrossModuleEvidenceTests(unittest.TestCase):
    def test_complete_fault_campaign(self):
        self.assertEqual(verify_cross_module_log(cross_log())["fuzzRuns"], 2048)

    def test_incomplete_or_substituted_fault_campaign(self):
        raw = cross_log()
        for altered in (raw.replace(b"runs: 2048", b"runs: 2047"),
                        raw.replace(CROSS_SUITE.encode(), b"Other.t.sol:Other"),
                        raw.replace(b"test_crossEscrowCannotBeFrozen", b"test_other"),
                        raw+b"[PASS] test_crossEscrowCannotBeFrozen()\n",
                        raw.replace(b"0 skipped", b"1 skipped"),
                        raw+b"[FAIL] test_other()\n"):
            with self.assertRaises(ValueError): verify_cross_module_log(altered)
