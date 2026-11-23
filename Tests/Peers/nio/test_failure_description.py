"""Unit checks of the nio peer's failure description (``describe_failure``): an exception the peer did not raise on
purpose names the line that raised it, so a bare ``assert`` inside nio (``Sas.receive_mac_event`` asserts on a state
its own SAS never reached) reaches the harness as its source line instead of an empty message; an exception with text
keeps the text first; a ``PeerError``, raised on purpose, keeps its own description unchanged.

Run by FabricToolingTests (``NioPeerUnitCheckTests``) with the shared venv's Python. Nothing here waits or touches
anything outside the process.
"""

import unittest

from peer import PeerError, describe_failure


def failing_assert():
    """Fails as nio's SAS does at a MAC it cannot check: a bare assert on a value that is not there."""
    established = None
    assert established


def failing_with_text():
    """Fails with an exception that carries its own text."""
    raise ValueError("bad key")


class FailureDescriptionChecks(unittest.TestCase):
    def raised(self, function):
        """The exception ``function`` raises, with its traceback, as the peer host catches it."""
        try:
            function()
        except Exception as error:  # noqa: BLE001 - the check is about any exception
            return error
        self.fail(f"{function.__name__} raised nothing")

    def test_a_bare_assert_names_its_file_line_function_and_source(self):
        described = describe_failure(self.raised(failing_assert))

        self.assertEqual(described["kind"], "AssertionError")
        self.assertRegex(
            described["message"], r"^raised at test_failure_description\.py:\d+ in failing_assert: assert established$")

    def test_an_exception_with_text_keeps_the_text_first(self):
        described = describe_failure(self.raised(failing_with_text))

        self.assertEqual(described["kind"], "ValueError")
        self.assertRegex(
            described["message"],
            r"^bad key \(raised at test_failure_description\.py:\d+ in failing_with_text: raise ValueError\(")

    def test_a_peer_error_keeps_its_own_description(self):
        def failing():
            raise PeerError("matrix", "Forbidden", errcode="M_FORBIDDEN", status=403)

        described = describe_failure(self.raised(failing))

        self.assertEqual(described, {"kind": "matrix", "message": "Forbidden", "errcode": "M_FORBIDDEN", "status": 403})


if __name__ == "__main__":
    unittest.main()
