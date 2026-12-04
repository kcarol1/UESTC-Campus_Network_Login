"""Offline regressions for LAN/WAN separation; no real credentials or network."""
import contextlib
import io
import unittest
from unittest.mock import Mock, patch

import uestc_srun_cli as s


class RouterSupportTests(unittest.TestCase):
    def test_online_router_address(self):
        client = Mock()
        client.get_jsonp.return_value = {'error': 'ok', 'online_ip': '10.20.1.166'}
        self.assertEqual(s.discover_campus_ip(client), '10.20.1.166')
        client.get_jsonp.assert_called_once_with('/cgi-bin/rad_user_info', [])

    def test_offline_address_from_challenge(self):
        client = Mock()
        client.get_jsonp.side_effect = [
            {'error': 'not_online_error', 'online_ip': '0.0.0.0'},
            {'client_ip': '10.20.1.166', 'challenge': 'unused'},
        ]
        self.assertEqual(s.discover_campus_ip(client), '10.20.1.166')
        client.get_jsonp.assert_called_with('/cgi-bin/get_challenge', [('username', ''), ('ip', '')])

    def test_missing_address_does_not_guess_lan(self):
        client = Mock()
        client.get_jsonp.return_value = {'error': 'not_online_error'}
        with self.assertRaises(s.SRunError):
            s.discover_campus_ip(client)

    def test_invalid_addresses(self):
        for ip in ('::1', '0.0.0.0', '127.0.0.1', '999.1.2.3', '224.0.0.1', '169.254.1.1'):
            with self.subTest(ip=ip), self.assertRaises(s.SRunError):
                s.validate_ipv4(ip)

    def test_login_payload_uses_wan_and_connection_uses_lan(self):
        client = s.PortalClient(s.DEFAULT_SERVER, '192.168.0.156', 8)
        token = '0123456789abcdef0123456789abcdef'
        with patch.object(client, 'get_jsonp', side_effect=[{'challenge': token}, {'error': 'ok'}]) as request:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(s.do_login(client, 'test', 'password', '10.20.1.166', '3'), 0)
            expected = s.make_login_params('test', 'password', '10.20.1.166', '3', token)
            self.assertEqual(request.call_args.args[1], expected)
            self.assertEqual(client._connection().source_address, ('192.168.0.156', 0))

    def test_manual_wan_not_bound_locally(self):
        with patch.object(s, 'load_local_env'), patch.dict(s.os.environ, {}, clear=True), \
             patch.object(s.sys, 'argv', ['cli', 'status', '--ip', '10.20.1.166']), \
             patch.object(s, '_candidate_local_ips', return_value=['192.168.0.156']), \
             patch.object(s, 'discover_campus_ip') as discover, \
             patch.object(s, 'do_status', return_value=0) as status, \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(s.main(), 0)
            client, ip = status.call_args.args
            self.assertEqual(client.bind_ip, '192.168.0.156')
            self.assertEqual(ip, '10.20.1.166')
            discover.assert_not_called()


if __name__ == '__main__':
    unittest.main()
