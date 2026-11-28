"""Bounded reference model, not an EVM proof; checked independently of Foundry."""
import itertools
import unittest


def transition(state, action, signer, threshold):
    votes, revoked, consumed = state
    if consumed:
        return None
    bit = 1 << signer
    if action == "direct":
        if votes & bit:
            return None
        return votes | bit, revoked, False
    if action == "signed":
        if revoked & bit:
            return None
        return votes | bit, revoked, False
    if action == "revoke":
        if not votes & bit and revoked & bit:
            return None
        return votes & ~bit, revoked | bit, False
    if action == "execute":
        if votes.bit_count() < threshold:
            return None
        return 0, 0, True
    raise AssertionError(action)


class GovernanceModelTests(unittest.TestCase):
    def test_exhaustive_three_signer_transitions(self):
        actions = tuple(itertools.product(("direct", "signed", "revoke", "execute"), range(3)))
        for threshold in (1, 2, 3):
            seen = {(0, 0, False)}
            frontier = list(seen)
            while frontier:
                state = frontier.pop()
                votes, revoked, consumed = state
                for action, signer in actions:
                    nxt = transition(state, action, signer, threshold)
                    bit = 1 << signer
                    if consumed:
                        self.assertIsNone(nxt)
                    elif action == "signed" and revoked & bit:
                        self.assertIsNone(nxt)
                    elif action == "execute":
                        self.assertEqual(nxt is not None, votes.bit_count() >= threshold)
                    elif action == "revoke" and nxt is not None:
                        self.assertFalse(nxt[0] & bit)
                        self.assertTrue(nxt[1] & bit)
                    if nxt is None:
                        continue
                    self.assertLessEqual(nxt[0], 7)
                    self.assertLessEqual(nxt[1], 7)
                    if not nxt[2]:
                        self.assertEqual(nxt[1] & revoked, revoked)
                    if nxt not in seen:
                        seen.add(nxt)
                        frontier.append(nxt)
            self.assertEqual(len(seen), 65)

    def test_revoke_before_relay_and_direct_reapproval(self):
        state = transition((0, 0, False), "revoke", 0, 2)
        self.assertIsNone(transition(state, "signed", 0, 2))
        state = transition(state, "direct", 0, 2)
        state = transition(state, "signed", 1, 2)
        self.assertEqual(transition(state, "execute", 2, 2), (0, 0, True))

    def test_old_signed_vote_cannot_restore_threshold(self):
        state = transition((0, 0, False), "signed", 0, 2)
        state = transition(state, "signed", 1, 2)
        state = transition(state, "revoke", 0, 2)
        self.assertIsNone(transition(state, "signed", 0, 2))
        self.assertIsNone(transition(state, "execute", 2, 2))
        state = transition(state, "signed", 2, 2)
        self.assertEqual(transition(state, "execute", 2, 2), (0, 0, True))


if __name__ == "__main__":
    unittest.main()
