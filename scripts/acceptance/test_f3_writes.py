"""Row F3's Read Only check takes its write tools from the catalogue and builds their calls from each tool's input schema
(`rows_f3.write_tools`, `rows_f3.write_attempts`). The tools here are made up, so no list of the real catalogue's names
is written in a test (row F7)."""

from __future__ import annotations

import unittest

import rows_f3
from kit import Fail

CATALOG = [
    {"name": "read_notes", "annotations": {"readOnlyHint": True}, "inputSchema": {"properties": {}, "required": []}},
    {"name": "post_note", "annotations": {"readOnlyHint": False},
     "inputSchema": {"properties": {"conversation": {"type": "string"}, "markdown": {"type": "string"},
                                    "wait_seconds": {"type": "integer"}}, "required": ["conversation", "markdown"]}},
    {"name": "answer_call", "annotations": {"readOnlyHint": False},
     "inputSchema": {"properties": {"room": {"type": "string"}, "answer": {"type": "string", "enum": ["yes", "no"]}},
                     "required": ["room", "answer"]}},
    {"name": "drop_job", "annotations": {"readOnlyHint": False},
     "inputSchema": {"properties": {"operation": {"type": "string"}}, "required": ["operation"]}},
    {"name": "unannotated", "inputSchema": {"properties": {}, "required": []}},
]


class WriteToolsTests(unittest.TestCase):
    def test_the_write_tools_are_those_the_catalogue_marks_not_read_only(self) -> None:
        self.assertEqual([t["name"] for t in rows_f3.write_tools(CATALOG)], ["answer_call", "drop_job", "post_note"])

    def test_a_call_per_conversation_and_per_listed_value_with_wait_seconds_where_the_tool_has_it(self) -> None:
        by_name = {t["name"]: t for t in CATALOG}
        post = rows_f3.write_attempts(by_name["post_note"], ["!a", "!b"], "@dave", "words", "op_x")
        answer = rows_f3.write_attempts(by_name["answer_call"], ["!a", "!b"], "@dave", "words", "op_x")
        drop = rows_f3.write_attempts(by_name["drop_job"], ["!a", "!b"], "@dave", "words", "op_x")
        self.assertEqual(post, [{"wait_seconds": 10, "conversation": "!a", "markdown": "words"},
                                {"wait_seconds": 10, "conversation": "!b", "markdown": "words"}])
        self.assertEqual(answer, [{"room": "!a", "answer": "yes"}, {"room": "!a", "answer": "no"},
                                  {"room": "!b", "answer": "yes"}, {"room": "!b", "answer": "no"}])
        self.assertEqual(drop, [{"operation": "op_x"}])

    def test_a_required_property_without_a_rule_fails_the_row(self) -> None:
        tool = {"name": "odd", "annotations": {"readOnlyHint": False},
                "inputSchema": {"properties": {"colour": {"type": "string"}}, "required": ["colour"]}}
        with self.assertRaises(Fail):
            rows_f3.write_attempts(tool, ["!a"], "@dave", "words", "op_x")


if __name__ == "__main__":
    unittest.main()
