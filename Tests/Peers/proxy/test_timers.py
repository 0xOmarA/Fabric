"""Unit checks of the listener's server timers: what a sync answer counts as news, token expiry, the rate-limit
bucket, virtual ages and a forwarded answer's ``Date``.

Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python. Nothing here reads or waits on real
time (lint L28): instants are whole milliseconds the test gives.
"""

import json
import unittest

import longpoll
import profiles
from clock import VirtualClock
from rules import RateBucket, RuleError, RuleSet
from tokens import TokenExpiries


class FixedWall:
    """A wall clock that never moves except to enter the next millisecond."""

    def __init__(self, milliseconds):
        self.milliseconds = milliseconds

    def now_milliseconds(self):
        return self.milliseconds

    def enter_next_millisecond(self):
        self.milliseconds += 1
        return self.milliseconds


class LongPollTests(unittest.TestCase):
    def test_only_a_sync_get_with_a_positive_whole_timeout_is_a_long_poll(self):
        # Arrange
        path = "/_matrix/client/v3/sync"

        # Act
        timeouts = [
            longpoll.timeout_of("GET", path, {"timeout": "30000", "since": "s1"}),
            longpoll.timeout_of("GET", path, {"timeout": "0"}),
            longpoll.timeout_of("GET", path, {}),
            longpoll.timeout_of("GET", path, {"timeout": "soon"}),
            longpoll.timeout_of("POST", path, {"timeout": "30000"}),
            longpoll.timeout_of("GET", "/_matrix/client/v3/sync/other", {"timeout": "30000"}),
        ]

        # Assert
        self.assertEqual(timeouts, [30000, None, None, None, None, None])

    def test_answer_with_only_a_token_counts_and_empty_sections_is_no_news(self):
        # Arrange
        quiet = {
            "next_batch": "s2",
            "device_one_time_keys_count": {"signed_curve25519": 50},
            "device_unused_fallback_key_types": ["signed_curve25519"],
            "rooms": {"join": {}, "invite": {}},
            "presence": {"events": []},
            "account_data": {"events": []},
            "to_device": {"events": []},
            "device_lists": {"changed": [], "left": []},
        }
        quiet_room = {
            "next_batch": "s3",
            "rooms": {
                "join": {
                    "!r:x": {"timeline": {"events": [], "limited": False}, "unread_notifications": {"notification_count": 0}}
                }
            },
        }

        # Act
        verdicts = [longpoll.has_news(quiet), longpoll.has_news(quiet_room)]

        # Assert
        self.assertEqual(verdicts, [False, False])

    def test_every_kind_of_news_counts(self):
        # Arrange
        event = {"type": "m.room.message", "content": {}}
        answers = [
            {"rooms": {"join": {"!r:x": {"timeline": {"events": [event]}}}}},
            {"rooms": {"join": {"!r:x": {"ephemeral": {"events": [event]}}}}},
            {"rooms": {"invite": {"!r:x": {"invite_state": {"events": [event]}}}}},
            {"rooms": {"leave": {"!r:x": {"state": {"events": [event]}}}}},
            {"presence": {"events": [event]}},
            {"account_data": {"events": [event]}},
            {"to_device": {"events": [event]}},
            {"device_lists": {"changed": ["@u:x"]}},
            {"device_lists": {"left": ["@u:x"]}},
            {"org.example.unknown": {"anything": 1}},
            {"rooms": ["not", "an", "object"]},
        ]

        # Act
        verdicts = [longpoll.has_news({"next_batch": "s", **answer}) for answer in answers]

        # Assert
        self.assertEqual(verdicts, [True] * len(answers))

    def test_upstream_query_keeps_the_client_parameters_and_sets_since_and_timeout(self):
        # Arrange
        client = {"since": "s1", "timeout": "30000", "filter": "f", "set_presence": "online"}

        # Act
        continued = longpoll.upstream_query(client, "s2", 90000)
        initial = longpoll.upstream_query({"timeout": "30000"}, None, 0)

        # Assert
        self.assertEqual(continued, {"filter": "f", "set_presence": "online", "since": "s2", "timeout": "90000"})
        self.assertEqual(initial, {"timeout": "0"})

    def test_empty_answer_keeps_the_client_since_and_its_other_members(self):
        # Arrange
        document = {"next_batch": "s9", "device_one_time_keys_count": {"signed_curve25519": 3}}

        # Act
        payload = longpoll.with_next_batch(document, "s1")

        # Assert
        self.assertEqual(json.loads(payload), {"next_batch": "s1", "device_one_time_keys_count": {"signed_curve25519": 3}})


class TokenExpiryTests(unittest.TestCase):
    def test_access_token_answers_401_from_its_instant_on_with_the_logout_kind(self):
        # Arrange
        expiries = TokenExpiries()
        expiries.expire_access("soft", 1_000, True)
        expiries.expire_access("hard", 1_000, False)
        whoami = "/_matrix/client/v3/account/whoami"

        # Act
        before = expiries.rejection("GET", whoami, "soft", b"", 999)
        soft = expiries.rejection("GET", whoami, "soft", b"", 1_000)
        hard = expiries.rejection("GET", whoami, "hard", b"", 5_000)
        other = expiries.rejection("GET", whoami, "other", b"", 5_000)
        anonymous = expiries.rejection("GET", whoami, None, b"", 5_000)

        # Assert
        self.assertIsNone(before)
        self.assertEqual((soft["errcode"], soft["soft_logout"]), ("M_UNKNOWN_TOKEN", True))
        self.assertEqual((hard["errcode"], hard["soft_logout"]), ("M_UNKNOWN_TOKEN", False))
        self.assertIsNone(other)
        self.assertIsNone(anonymous)

    def test_issued_access_tokens_expire_their_lifetime_after_the_answer_that_issued_them(self):
        # Arrange
        expiries = TokenExpiries()
        whoami = "/_matrix/client/v3/account/whoami"
        expiries.issued(200, json.dumps({"access_token": "before"}).encode(), 0)
        expiries.expire_issued(60_000, True)

        # Act
        expiries.issued(200, json.dumps({"access_token": "first", "refresh_token": "r"}).encode(), 1_000)
        expiries.issued(401, json.dumps({"access_token": "refused"}).encode(), 1_000)
        expiries.issued(200, b"not json", 1_000)
        alive = expiries.rejection("GET", whoami, "first", b"", 60_999)
        expired = expiries.rejection("GET", whoami, "first", b"", 61_000)
        earlier = expiries.rejection("GET", whoami, "before", b"", 99_000)
        refused = expiries.rejection("GET", whoami, "refused", b"", 99_000)

        # Assert
        self.assertIsNone(alive)
        self.assertEqual((expired["errcode"], expired["soft_logout"]), ("M_UNKNOWN_TOKEN", True))
        self.assertIsNone(earlier)
        self.assertIsNone(refused)
        with self.assertRaises(RuleError):
            expiries.expire_issued(0, True)

    def test_refresh_passes_with_an_expired_access_token_and_fails_with_an_expired_refresh_token(self):
        # Arrange
        expiries = TokenExpiries()
        expiries.expire_access("access", 0, True)
        expiries.expire_refresh("refresh", 2_000, False)
        path = "/_matrix/client/v3/refresh"

        # Act
        fresh = expiries.rejection("POST", path, "access", json.dumps({"refresh_token": "refresh"}).encode(), 1_999)
        expired = expiries.rejection("POST", path, "access", json.dumps({"refresh_token": "refresh"}).encode(), 2_000)
        another = expiries.rejection("POST", path, None, json.dumps({"refresh_token": "another"}).encode(), 9_000)
        malformed = expiries.rejection("POST", path, None, b"not json", 9_000)

        # Assert
        self.assertIsNone(fresh)
        self.assertEqual((expired["errcode"], expired["soft_logout"]), ("M_UNKNOWN_TOKEN", False))
        self.assertIsNone(another)
        self.assertIsNone(malformed)

    def test_expiry_needs_a_token_and_a_boolean_logout(self):
        # Arrange
        expiries = TokenExpiries()

        # Act
        with self.assertRaises(RuleError) as no_token:
            expiries.expire_access("", 0, True)
        with self.assertRaises(RuleError) as no_flag:
            expiries.expire_refresh("refresh", 0, "yes")

        # Assert
        self.assertIn("token", str(no_token.exception))
        self.assertIn("soft_logout", str(no_flag.exception))


class RateBucketTests(unittest.TestCase):
    def test_burst_passes_then_each_interval_admits_one_and_a_refusal_takes_nothing(self):
        # Arrange
        bucket = RateBucket(1_000, 2)

        # Act
        outcomes = [bucket.take(0), bucket.take(0), bucket.take(0), bucket.take(400), bucket.take(1_000), bucket.take(1_000)]

        # Assert
        self.assertEqual(outcomes, [None, None, 1_000, 600, None, 1_000])

    def test_idle_bucket_fills_up_to_its_burst_and_no_further(self):
        # Arrange
        bucket = RateBucket(500, 3)
        bucket.take(0)

        # Act
        outcomes = [bucket.take(60_000) for _ in range(4)]

        # Assert
        self.assertEqual(outcomes, [None, None, None, 500])

    def test_rule_set_gives_each_rate_limit_rule_its_own_bucket_and_refuses_bad_parameters(self):
        # Arrange
        rules = RuleSet()

        # Act
        rules.add({}, {"kind": "rate_limit", "interval_milliseconds": 1_000, "burst": 1}, None)
        rules.add({}, {"kind": "rate_limit", "interval_milliseconds": 1_000, "burst": 1}, None)
        faults = rules.take_matching(_Context())
        with self.assertRaises(RuleError):
            rules.add({}, {"kind": "rate_limit", "interval_milliseconds": 0, "burst": 1}, None)
        with self.assertRaises(RuleError):
            rules.add({}, {"kind": "rate_limit", "interval_milliseconds": 1_000, "burst": True}, None)

        # Assert
        self.assertEqual([fault["bucket"].take(0) for fault in faults], [None, None])


class VirtualAgeTests(unittest.TestCase):
    def test_ages_of_nested_events_come_from_the_clock_and_missing_ages_stay_missing(self):
        # Arrange
        wall = FixedWall(10_000)
        clock = VirtualClock(wall=wall)
        sent_first = wall.milliseconds
        clock.advance(70)
        sent_second = wall.milliseconds
        clock.advance(5)
        document = {
            "rooms": {
                "join": {
                    "!r:x": {
                        "timeline": {
                            "events": [
                                {"origin_server_ts": sent_first, "unsigned": {"age": 1}},
                                {
                                    "origin_server_ts": sent_second,
                                    "unsigned": {
                                        "age": 1,
                                        "redacted_because": {"origin_server_ts": sent_second, "unsigned": {"age": 9}},
                                    },
                                },
                                {"origin_server_ts": sent_first, "unsigned": {}},
                            ]
                        }
                    }
                }
            }
        }

        # Act
        aged = profiles.virtual_ages(document, clock)

        # Assert
        events = aged["rooms"]["join"]["!r:x"]["timeline"]["events"]
        self.assertEqual(events[0]["unsigned"]["age"], 75_000)
        self.assertEqual(events[1]["unsigned"]["age"], 5_000)
        self.assertEqual(events[1]["unsigned"]["redacted_because"]["unsigned"]["age"], 5_000)
        self.assertEqual(events[2]["unsigned"], {})

    def test_skewed_age_shifts_the_virtual_date(self):
        # Arrange
        profile = [{"name": "skewed-age", "date_shift_seconds": -300}]

        # Act
        shifted = profiles.rewrite_date_header(profile, "Thu, 01 Jan 2026 00:10:00 GMT")
        unchanged = profiles.rewrite_date_header([], "Thu, 01 Jan 2026 00:10:00 GMT")

        # Assert
        self.assertEqual(shifted, "Thu, 01 Jan 2026 00:05:00 GMT")
        self.assertIsNone(unchanged)


class AnswerDateTests(unittest.TestCase):
    """The ``Date`` of a forwarded answer named in lowercase, as aiohttp's pure-Python parser hands on tuwunel's."""

    SERVED = "Fri, 02 Jan 2026 03:04:05 GMT"

    def test_served_lowercase_date_stays_alone_and_unchanged_without_profiles(self):
        # Arrange
        clock = VirtualClock(wall=FixedWall(1_767_225_600_000))
        headers = {"Content-Type": "application/json", "date": self.SERVED}

        # Act
        profiles.rewrite_answer_date(headers, [], "server", clock)

        # Assert
        self.assertEqual(headers, {"Content-Type": "application/json", "date": self.SERVED})

    def test_skewed_age_shifts_the_served_lowercase_date_and_replaces_it(self):
        # Arrange
        clock = VirtualClock(wall=FixedWall(1_767_225_600_000))
        headers = {"Content-Type": "application/json", "date": self.SERVED}
        profile = [{"name": "skewed-age", "date_shift_seconds": 70}]

        # Act
        profiles.rewrite_answer_date(headers, profile, "server", clock)

        # Assert
        self.assertEqual(headers, {"Content-Type": "application/json", "Date": "Fri, 02 Jan 2026 03:05:15 GMT"})

    def test_virtual_clock_date_replaces_the_served_lowercase_date(self):
        # Arrange
        clock = VirtualClock(wall=FixedWall(1_767_225_600_000))
        clock.advance(20)
        headers = {"Content-Type": "application/json", "date": self.SERVED}

        # Act
        profiles.rewrite_answer_date(headers, [], "virtual_clock", clock)

        # Assert
        self.assertEqual(headers, {"Content-Type": "application/json", "Date": "Thu, 01 Jan 2026 00:00:20 GMT"})

    def test_repeated_date_sends_the_listener_clock_date_before_the_served_one(self):
        # Arrange
        clock = VirtualClock(wall=FixedWall(1_767_225_600_000))
        clock.advance(20)
        headers = {"Content-Type": "application/json", "date": self.SERVED}

        # Act
        profiles.rewrite_answer_date(headers, [{"name": "repeated-date"}], "server", clock)

        # Assert
        self.assertEqual(
            headers, {"Content-Type": "application/json", "Date": f"Thu, 01 Jan 2026 00:00:20 GMT, {self.SERVED}"})


    def test_no_date_removes_the_served_date_and_adds_none(self):
        # Arrange
        clock = VirtualClock(wall=FixedWall(1_767_225_600_000))
        served = {"Content-Type": "application/json", "date": self.SERVED}
        virtual = {"Content-Type": "application/json", "Date": self.SERVED}

        # Act
        profiles.rewrite_answer_date(served, [{"name": "no-date"}], "server", clock)
        profiles.rewrite_answer_date(virtual, [{"name": "no-date"}], "virtual_clock", clock)

        # Assert
        self.assertEqual(served, {"Content-Type": "application/json"})
        self.assertEqual(virtual, {"Content-Type": "application/json"})


class RuleRemovalTests(unittest.TestCase):
    def test_rule_set_holds_a_used_up_rule_until_it_is_removed(self):
        # Arrange
        rules = RuleSet()
        identifier = rules.add({}, {"kind": "rewrite", "rules": []}, 1)
        faults = rules.take_matching(_Context())
        used_up = rules.holds(faults[0])

        # Act
        rules.remove(identifier)

        # Assert
        self.assertTrue(used_up)
        self.assertFalse(rules.holds(faults[0]))


class _Context:
    method = "GET"
    path = "/_matrix/media/v3/upload"
    since = "absent"
    token = None
    query = {}


if __name__ == "__main__":
    unittest.main()
