"""Row D6's nio peer command: leaves key verification to the EI driver alone.

nio's Olm machine runs its own legacy SAS on every `m.key.verification.*` to-device event it syncs. When the other side
(the Mac) sends `m.key.verification.start` and later `m.key.verification.mac`, nio builds a SAS it never accepted and
fails an assertion (`sas.py` `receive_mac_event`: `assert self.chosen_mac_method`) inside the sync, so no sync of the
peer completes again. The EI driver (Tests/Peers/EI/ext_ei_verify.py) speaks every verification message itself and
captures the raw events through nio's to-device callback, which still fires.

ext_d6_ignore_nio_sas  {}  stop nio's Olm machine from handling verification events on this (logged-in) peer.
"""


async def ext_d6_ignore_nio_sas(peer, args):
    peer.client.olm.handle_key_verification = lambda event: None
    return {}


def register(peer):
    peer.commands["ext_d6_ignore_nio_sas"] = ext_d6_ignore_nio_sas
