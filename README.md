# ESP32 USB-Serial Wi-Fi Adapter for Linux

Turn a classic ESP32 development board into a Linux Wi-Fi network adapter using the board's existing USB-to-UART bridge and standard PPP.

This project was built and tested with an ESP32-D0WD-V3 board and its CP2102 bridge. It is useful for a Linux machine with no working network adapter, or as a cheap serial fallback link.

> This is not a native USB Ethernet device. The CP2102 exposes a serial port, Linux runs `pppd`, and the resulting network interface is normally `ppp0`.

## Architecture

```text
Linux host                          Classic ESP32                    Wi-Fi AP
192.168.11.2                        192.168.11.1
    ppp0 <-- USB / CP2102 / PPP --> UART0 + lwIP NAPT <-- 2.4 GHz Wi-Fi --> Internet
                       921600 baud
```

The ESP32 joins Wi-Fi as a station. ESP-IDF NAPT forwards IPv4 traffic between the PPP interface and Wi-Fi.

## What is included

- ESP-IDF firmware built through PlatformIO
- Espressif `eppp_link` PPP server over UART
- Runtime Wi-Fi provisioning from the host's active NetworkManager profile
- Wi-Fi credentials stored in ESP32 NVS, not compiled into the firmware
- Linux `pppd` peer configuration
- A persistent systemd service
- A host installation script with CP2102 auto-detection

## Tested configuration

- Classic ESP32-D0WD-V3, 4 MB flash
- Silicon Labs CP2102 USB-to-UART bridge
- ESP-IDF 6.0.1 through PlatformIO `espressif32@7.0.1`
- UART/PPP at 921600 baud, 8N1, no hardware flow control
- Arch Linux and Ubuntu 24.04 hosts

Other classic ESP32 boards may work if UART0 is connected to a compatible USB-to-UART bridge. Native-USB ESP32-S2/S3/C3 boards are different hardware and are not the target of this repository.

## Requirements

### Firmware build

- [PlatformIO Core](https://platformio.org/install/cli)
- A supported classic ESP32 development board
- A USB data cable

### Linux PPP host

- `pppd`
- systemd
- Bash and Python 3 for the installer

### Provisioning machine

- NetworkManager and `nmcli`
- Python 3 with `pyserial`

The provisioning machine and final PPP host may be different systems.

Common packages when one machine performs both roles:

```bash
# Arch Linux
sudo pacman -S ppp python-pyserial networkmanager

# Debian / Ubuntu
sudo apt install ppp python3-serial network-manager
```

## Build and flash

Connect the ESP32, then run:

```bash
pio run
pio run --target upload --upload-port /dev/ttyUSB0
```

The firmware disables the normal ESP-IDF UART console because UART0 becomes the provisioning and PPP transport.

## Install the Linux host files

The installer can auto-detect a single connected CP2102 device. Review the checkout and run the installer only from a trusted release or clone. Before making system changes, it copies the payloads into a root-owned staging directory and validates them.

```bash
sudo ./host/install.sh
```

Or provide the stable serial path explicitly:

```bash
sudo ./host/install.sh --device /dev/serial/by-id/YOUR_CP2102_DEVICE
```

It installs:

- `/usr/local/sbin/esp32-wifi-provision`
- `/etc/ppp/peers/esp32-wifi`
- `/etc/systemd/system/esp32-wifi-ppp.service`

The installer does not start the service by default, and it stops an active instance during reinstallation. This keeps the serial port available for provisioning.

## Provision Wi-Fi

Connect a Linux provisioning machine to the Wi-Fi network that the ESP32 should use. The helper reads its active NetworkManager profile, resets the ESP32, and transfers the SSID and PSK over the local serial link. This may be a different machine from the final PPP host, so a target with no working Wi-Fi can be provisioned elsewhere and then moved.

On the final host after running the installer:

```bash
sudo systemctl stop esp32-wifi-ppp.service
sudo esp32-wifi-provision
sudo systemctl enable --now esp32-wifi-ppp.service
```

If more than one Wi-Fi adapter is connected, choose the source profile by device:

```bash
sudo esp32-wifi-provision --wifi-device wlan0
```

On a separate provisioning machine, run the helper directly from the checkout instead:

```bash
sudo ./host/esp32-wifi-provision
```

Then move the provisioned board to the final host, run the installer there, and start PPP without provisioning again:

```bash
sudo systemctl enable --now esp32-wifi-ppp.service
```

The provisioning frame is length-checked and protected with CRC32. See [docs/provisioning-protocol.md](docs/provisioning-protocol.md) for the wire format and security boundary.

## Verify the link

```bash
ip -brief address show ppp0
ping -c 3 -I ppp0 192.168.11.1
curl --interface ppp0 --connect-timeout 15 https://1.1.1.1/cdn-cgi/trace
```

Expected PPP addresses:

- Linux host: `192.168.11.2`
- ESP32 peer: `192.168.11.1`

These fixed link addresses must not overlap the ESP32's Wi-Fi uplink subnet. If the access point uses `192.168.11.0/24`, change both `EPPP_DEFAULT_SERVER_IP` / `EPPP_DEFAULT_CLIENT_IP` in `components/eppp_link/include/eppp_link.h` and the matching pair in `host/esp32-wifi.pppd` before building and installing.

The included peer configuration installs a default route with metric `900`. A lower-metric Ethernet or Wi-Fi route remains preferred, so the adapter acts as a fallback when another connection already exists.

## Troubleshooting

### The service is active but `ppp0` does not exist

Check whether the stable serial device is present and whether another process owns it:

```bash
systemctl status esp32-wifi-ppp.service
journalctl -u esp32-wifi-ppp.service -n 50 --no-pager
```

Re-run the installer with the correct `--device` path if the USB bridge changed.

### Provisioning says the serial device is busy

Stop PPP before provisioning:

```bash
sudo systemctl stop esp32-wifi-ppp.service
sudo esp32-wifi-provision
sudo systemctl start esp32-wifi-ppp.service
```

### Raw IP works but DNS does not

Configure DNS for the PPP interface using your distribution's normal resolver. With `systemd-resolved`:

```bash
sudo resolvectl dns ppp0 1.1.1.1 8.8.8.8
sudo resolvectl default-route ppp0 yes
```

### Outbound traffic works but inbound SSH does not

NAPT provides outbound connectivity and does not automatically create an inbound port mapping. It is not a firewall, though: a Wi-Fi LAN peer with an explicit route to `192.168.11.2` through the ESP32's station address may reach the Linux PPP host. Keep a host firewall enabled. For deliberate inbound access, prefer an overlay network or reverse SSH tunnel.

## Limitations and security

- IPv4 only
- 2.4 GHz Wi-Fi on the classic ESP32
- Serial throughput is lower than native USB Ethernet or a normal Wi-Fi adapter
- The provisioning link is local and unencrypted
- Wi-Fi credentials are stored in ESP32 NVS, which is not encrypted by this project
- Anyone with physical access to an unprotected board may be able to read its flash
- The default design provides outbound NAPT, not a firewall or general inbound port-forwarding policy
- The fixed `192.168.11.1` / `.2` PPP addresses must not overlap the Wi-Fi uplink subnet

Do not publish generated `sdkconfig` files, flash dumps, NVS partitions, or credentials.

## Upstream component

`components/eppp_link` is based on Espressif's [`esp-protocols`](https://github.com/espressif/esp-protocols) commit `62cc0482b2ea077a0e1a25e306c2bd4e64fea258`, component version 1.1.5. This repository carries small documented UART error-handling and reconnect hardening patches. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

Apache License 2.0. See [LICENSE](LICENSE).
