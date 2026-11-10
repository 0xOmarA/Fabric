"""Unit checks of the ``older-server`` profile (``profiles.py``, CR-W14-15): ``/versions`` and ``/capabilities``
answered as an older server answers them, every other answer left as the server sent it, and a profile of the wrong
shape refused.

Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python. Nothing here reads or waits on real
time (lint L28): each check rewrites a document it gives.
"""

import types
import unittest

import profiles

FULL_VERSIONS = {
    "versions": ["r0.6.1", "v1.1", "v1.6", "v1.11", "v1.12"],
    "unstable_features": {"org.matrix.msc3030": True, "org.matrix.msc3266": True},
}

FULL_CAPABILITIES = {
    "capabilities": {
        "m.change_password": {"enabled": True},
        "m.room_versions": {"default": "10", "available": {"10": "stable", "12": "stable"}},
        "m.set_displayname": {"enabled": True},
        "m.get_login_token": {"enabled": True},
        "m.profile_fields": {"enabled": True},
    }
}


def context(path, method="GET"):
    """A request of ``method`` on ``path``, as rule matching and profiles read it."""
    return types.SimpleNamespace(method=method, path=path, spec=None)


def rewritten(profile, path, document, method="GET"):
    profiles.validate(profile)
    return profiles.rewrite_document([profile], context(path, method), document)


class OlderServerTests(unittest.TestCase):
    def test_versions_list_only_v1_1_and_no_unstable_feature_by_default(self):
        # Arrange
        profile = {"name": "older-server"}

        # Act
        answer = rewritten(profile, "/_matrix/client/versions", dict(FULL_VERSIONS))

        # Assert
        self.assertEqual(answer, {"versions": ["v1.1"], "unstable_features": {}})

    def test_versions_list_the_profiles_versions(self):
        # Arrange
        profile = {"name": "older-server", "versions": ["r0.6.1", "v1.1"]}

        # Act
        answer = rewritten(profile, "/_matrix/client/versions", dict(FULL_VERSIONS))

        # Assert
        self.assertEqual(answer["versions"], ["r0.6.1", "v1.1"])
        self.assertEqual(answer["unstable_features"], {})

    def test_capabilities_keep_only_those_of_v1_1_on_v3_and_r0(self):
        # Arrange
        profile = {"name": "older-server"}

        # Act
        answers = [
            rewritten(profile, f"/_matrix/client/{version}/capabilities", {"capabilities": dict(FULL_CAPABILITIES["capabilities"])})
            for version in ("v3", "r0")
        ]

        # Assert
        for answer in answers:
            self.assertEqual(sorted(answer["capabilities"]), ["m.change_password", "m.room_versions"])
            self.assertEqual(answer["capabilities"]["m.room_versions"], FULL_CAPABILITIES["capabilities"]["m.room_versions"])

    def test_capabilities_keep_the_profiles_capabilities(self):
        # Arrange
        profile = {"name": "older-server", "capabilities": []}

        # Act
        answer = rewritten(profile, "/_matrix/client/v3/capabilities", {"capabilities": dict(FULL_CAPABILITIES["capabilities"])})

        # Assert
        self.assertEqual(answer, {"capabilities": {}})

    def test_other_answers_pass_unchanged(self):
        # Arrange
        profile = {"name": "older-server"}
        sync = {"next_batch": "s1", "rooms": {"join": {}}}
        versions_shaped = {"versions": ["v1.12"]}

        # Act
        synced = rewritten(profile, "/_matrix/client/v3/sync", dict(sync))
        posted = rewritten(profile, "/_matrix/client/versions", dict(versions_shaped), method="POST")
        nested = rewritten(profile, "/_matrix/client/v3/rooms/!r:x/capabilities", {"capabilities": {"m.get_login_token": {}}})

        # Assert
        self.assertEqual(synced, sync)
        self.assertEqual(posted, versions_shaped)
        self.assertEqual(nested, {"capabilities": {"m.get_login_token": {}}})

    def test_a_profile_of_the_wrong_shape_is_refused(self):
        # Arrange
        shapes = [
            {"name": "older-server", "versions": []},
            {"name": "older-server", "versions": "v1.1"},
            {"name": "older-server", "versions": [1]},
            {"name": "older-server", "capabilities": "m.change_password"},
        ]

        # Act
        refused = []
        for shape in shapes:
            try:
                profiles.validate(shape)
            except profiles.ProfileError:
                refused.append(shape)

        # Assert
        self.assertEqual(refused, shapes)


if __name__ == "__main__":
    unittest.main()
