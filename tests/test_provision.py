# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Kevin Hagy

import importlib.machinery
import importlib.util
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "host" / "esp32-wifi-provision"
LOADER = importlib.machinery.SourceFileLoader("esp32_wifi_provision", str(SCRIPT))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
assert SPEC is not None
PROVISION = importlib.util.module_from_spec(SPEC)
LOADER.exec_module(PROVISION)


class ProvisionTests(unittest.TestCase):
    def test_run_nmcli_disables_escaping_and_preserves_spaces(self):
        completed = SimpleNamespace(returncode=0, stdout=" leading and trailing \n")
        with mock.patch.object(PROVISION.subprocess, "run", return_value=completed) as run:
            result = PROVISION.run_nmcli("-g", "FIELD", "object", "show")

        self.assertEqual(result, " leading and trailing ")
        self.assertEqual(run.call_args.args[0][:3], ["nmcli", "--escape", "no"])
        self.assertEqual(run.call_args.kwargs["env"]["LC_ALL"], "C")

    def test_active_credentials_preserve_exact_ssid_and_psk(self):
        values = {
            ("-t", "-f", "DEVICE,TYPE,STATE", "device", "status"): "wlan0:wifi:connected\n",
            ("-g", "GENERAL.CONNECTION", "device", "show", "wlan0"): "profile:name",
            ("-g", "GENERAL.CON-UUID", "device", "show", "wlan0"): "uuid-1",
            ("-g", "802-11-wireless.ssid", "connection", "show", "uuid", "uuid-1"): " padded ssid ",
            ("-g", "802-11-wireless-security.key-mgmt", "connection", "show", "uuid", "uuid-1"): "wpa-psk",
            (
                "--show-secrets",
                "-g",
                "802-11-wireless-security.psk",
                "connection",
                "show",
                "uuid",
                "uuid-1",
            ): " pass phrase ",
        }
        with mock.patch.object(PROVISION, "run_nmcli", side_effect=lambda *args: values[args]):
            profile, ssid, psk = PROVISION.active_wifi_credentials()

        self.assertEqual(profile, "profile:name")
        self.assertEqual(ssid, b" padded ssid ")
        self.assertEqual(psk, bytearray(b" pass phrase "))

    def test_open_network_accepts_nmcli_unset_marker(self):
        values = {
            ("-t", "-f", "DEVICE,TYPE,STATE", "device", "status"): "wlan0:wifi:connected\n",
            ("-g", "GENERAL.CONNECTION", "device", "show", "wlan0"): "open-profile",
            ("-g", "GENERAL.CON-UUID", "device", "show", "wlan0"): "open-uuid",
            ("-g", "802-11-wireless.ssid", "connection", "show", "uuid", "open-uuid"): "open-network",
            ("-g", "802-11-wireless-security.key-mgmt", "connection", "show", "uuid", "open-uuid"): "--",
        }
        with mock.patch.object(PROVISION, "run_nmcli", side_effect=lambda *args: values[args]):
            _, _, psk = PROVISION.active_wifi_credentials()

        self.assertEqual(psk, bytearray())

    def test_multiple_active_wifi_devices_require_selector(self):
        status = "wlan0:wifi:connected\nwlan1:wifi:connected\n"
        with mock.patch.object(PROVISION, "run_nmcli", return_value=status):
            with self.assertRaisesRegex(RuntimeError, "--wifi-device"):
                PROVISION.active_wifi_credentials()

    def test_secured_profile_rejects_unset_secret_marker(self):
        values = {
            ("-t", "-f", "DEVICE,TYPE,STATE", "device", "status"): "wlan0:wifi:connected\n",
            ("-g", "GENERAL.CONNECTION", "device", "show", "wlan0"): "secure-profile",
            ("-g", "GENERAL.CON-UUID", "device", "show", "wlan0"): "secure-uuid",
            ("-g", "802-11-wireless.ssid", "connection", "show", "uuid", "secure-uuid"): "ssid",
            ("-g", "802-11-wireless-security.key-mgmt", "connection", "show", "uuid", "secure-uuid"): "wpa-psk",
            (
                "--show-secrets",
                "-g",
                "802-11-wireless-security.psk",
                "connection",
                "show",
                "uuid",
                "secure-uuid",
            ): "--",
        }
        with mock.patch.object(PROVISION, "run_nmcli", side_effect=lambda *args: values[args]):
            with self.assertRaisesRegex(RuntimeError, "not accessible"):
                PROVISION.active_wifi_credentials()

    def test_negative_firmware_response_is_reported(self):
        serial_port = mock.Mock()
        serial_port.read.side_effect = [b"noise", PROVISION.ERR]
        with self.assertRaisesRegex(RuntimeError, "rejected"):
            PROVISION.wait_for_response(serial_port, 1)

    def test_frame_wire_format_is_stable(self):
        frame = PROVISION.build_frame(b"test", bytearray(b"password"))
        self.assertEqual(frame.hex(), "45434647010408007465737470617373776f72649e14e81d")

    def test_psk_is_scrubbed_when_serial_open_fails(self):
        psk = bytearray(b"temporary-secret")
        with (
            mock.patch.object(PROVISION, "active_wifi_credentials", return_value=("profile", b"ssid", psk)),
            mock.patch.object(PROVISION, "open_and_reset", side_effect=OSError("serial unavailable")),
            self.assertRaises(OSError),
        ):
            PROVISION.provision("/dev/does-not-exist")

        self.assertEqual(psk, bytearray(len(psk)))


if __name__ == "__main__":
    unittest.main()
