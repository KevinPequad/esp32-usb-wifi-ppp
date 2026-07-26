# Provisioning Protocol

Wi-Fi credentials are provisioned over UART0 at 115200 baud before the firmware switches UART0 to PPP at 921600 baud.

## Device marker

While waiting for provisioning, the ESP32 periodically sends:

```text
ESP32-WIFI-DONGLE PROVISION 1\n
```

If credentials already exist in NVS, the provisioning window lasts approximately 3.5 seconds after reset. If no credentials exist, the ESP32 waits until a valid frame is received.

## Host frame

All integer fields are unsigned bytes except the CRC32.

```text
Offset  Size  Field
0       4     ASCII magic: ECFG
4       1     Protocol version: 1
5       1     SSID length: 1..32
6       1     PSK length: 0..64
7       1     Reserved: 0
8       N     UTF-8 SSID bytes
8+N     M     UTF-8 PSK bytes
8+N+M   4     Little-endian CRC32
```

The CRC32 is the standard reflected IEEE CRC-32 used by Python's `binascii.crc32`. It covers the four-byte header beginning with the protocol version plus the SSID and PSK payload. It does not cover the `ECFG` magic.

On success, the ESP32 stores the SSID and PSK in the `wifi_dongle` NVS namespace and replies:

```text
ESP32-WIFI-DONGLE OK\n
```

On a validation or storage failure, it replies:

```text
ESP32-WIFI-DONGLE ERR\n
```

## Security boundary

CRC32 detects transmission errors. It does not provide encryption or authentication.

The intended boundary is a physically connected USB cable controlled by the Linux host. Credentials travel in plaintext over the local UART and are stored in plaintext NVS unless ESP-IDF flash/NVS encryption is separately enabled. Do not expose the serial device to untrusted users during provisioning.
