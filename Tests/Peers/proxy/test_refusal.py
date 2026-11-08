"""Unit checks of a refusing listener's port holder (``_PortHolder``): while it holds the port, a connection to the port
is refused, no other socket binds the port, and a listener can listen on it again.

Run by FabricToolingTests (``ProxyUnitCheckTests``) with the shared venv's Python. The sockets are loopback sockets of
the check's own; nothing reads or waits on real time (lint L28): a loopback connect is answered by the kernel at once.
"""

import errno
import socket
import unittest

from fault_proxy import _PortHolder


class PortHolderChecks(unittest.TestCase):
    def listening(self, port=0):
        """A listening socket on ``127.0.0.1:port`` that lets a holder share its port, as a listener's is."""
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(listener.close)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        listener.bind(("127.0.0.1", port))
        listener.listen(16)
        return listener

    def held(self):
        """The port of a listening socket that a holder took before the socket closed, and the holder."""
        listener = self.listening()
        port = listener.getsockname()[1]
        holder = _PortHolder(port)
        self.addCleanup(holder.close)
        listener.close()
        return port, holder

    def client(self):
        client = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(client.close)
        return client

    def test_a_connection_to_a_held_port_is_refused(self):
        port, _ = self.held()

        with self.assertRaises(ConnectionRefusedError):
            self.client().connect(("127.0.0.1", port))

    def test_a_held_port_is_bound_by_no_other_socket(self):
        port, _ = self.held()
        other = self.client()

        with self.assertRaises(OSError) as raised:
            other.bind(("127.0.0.1", port))
        self.assertEqual(raised.exception.errno, errno.EADDRINUSE)

    def test_a_listener_listens_on_the_held_port_again_and_takes_its_connections(self):
        port, holder = self.held()

        listener = self.listening(port)
        holder.close()
        client = self.client()
        client.connect(("127.0.0.1", port))
        accepted, _ = listener.accept()
        self.addCleanup(accepted.close)

        self.assertEqual(client.getpeername(), ("127.0.0.1", port))
        self.assertEqual(accepted.getpeername(), client.getsockname())


if __name__ == "__main__":
    unittest.main()
