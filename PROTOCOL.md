# The Alpicool fridge Bluetooth protocol

Portable 12V compressor fridges sold as Alpicool, Vevor, Brass Monkey and a dozen other brands share one controller board and one Bluetooth protocol. This is what it does, verified against real hardware (a Vevor unit reporting itself as `WT-0001`).

The protocol itself was reverse-engineered by the owner community. This document adds what those efforts don't record: the behaviours that only show up when you talk to a real fridge from a real phone.

## Hardware traps

Read these first. Each one costs a day if you find it yourself.

**The fridge advertises a service it does not implement.** The real unit advertises service `1812` and nothing else. The `1234` service it actually speaks is only visible *after* you connect. A service-filtered scan (`scanForPeripherals(withServices: [1234])`) therefore finds nothing, forever. Scan unfiltered, match on the advertised name (`WT-0001` and friends), and verify the service after connecting.

**Bind is optional, and some units never acknowledge it.** The bind command exists so a fridge can confirm which phone it belongs to, and the fridge beeps when it arrives. But a query works perfectly without ever binding, and on real hardware the bind acknowledgement may not come at all. Do not gate your connection flow on a bind response.

**Subscribe before you write.** Enabling notifications is asynchronous. If you write a command the moment you call `setNotifyValue(true)`, the fridge answers before you are listening and the reply is lost — you will see the fridge react (it beeps) while your app times out. Wait for the subscription to be confirmed.

**A connected fridge stops advertising.** iOS keeps Bluetooth connections alive at the system level even after your app quits. A fridge the system already holds will never appear in a scan. Ask for already-connected peripherals as well as scanning.

**"Dual zone" often means one controllable zone.** Many two-compartment fridges (the Vevor NLD series, for example) have one compressor and one thermostat: the second compartment is passive, has no sensor, and simply runs warmer. Its status frame carries a single zone block. Genuinely dual-zone units (the NLS series) report a second block. Branch on what the frame contains, not on what the marketing says.

**A zone 2 block does not prove there is a zone 2.** The Alpicool C15 has one compartment but reports the block anyway, with a zone 2 temperature of `0x80` (-128). Treat that as "no sensor" and hide the zone, but keep sending the block back in set frames.

## Transport

| | |
|---|---|
| Service | `00001234-0000-1000-8000-00805f9b34fb` |
| Write characteristic | `00001235-…` — commands, write with response |
| Notify characteristic | `00001236-…` — responses and status |

## Framing

```
FE FE | len | payload | checksum
```

- `FE FE` — preamble.
- `len` — one byte, `payload length + 2` (it counts the checksum, not the header).
- `checksum` — 16-bit big-endian sum of every preceding byte. Some units reply with twice that sum; accept both.

Notifications can split a frame across packets. Buffer until `len` is satisfied.

## Commands

The first payload byte is the command.

| Code | Command | Payload |
|---|---|---|
| `0` | Bind | — |
| `1` | Query | — |
| `2` | Set | the full settings block |
| `4` | Reset | — |
| `5` | Set zone 1 target | one signed byte |
| `6` | Set zone 2 target | one signed byte |

Bind and Query, as accepted by real hardware:

```
bind    fe fe 03 00 01 ff
query   fe fe 03 01 02 00
```

## Query response

A real single-zone unit, powered on, holding -4 °C against a -3 °C target on mains power:

```
fe fe 15 01 00 01 00 00 fd 14 ec 02 00 00 00 00 00 00 fc 64 0e 04 05 84
```

Payload layout (offset 0 is the command byte; the table below is relative to the byte *after* it):

| Offset | Meaning |
|---|---|
| 0 | controls locked |
| 1 | powered on |
| 2 | run mode — `0` max, `1` eco |
| 3 | battery protection — `0` low, `1` mid, `2` high |
| 5 | highest settable temperature (signed) |
| 6 | lowest settable temperature (signed) |
| 8 | soft-start delay, minutes |
| 9 | temperature unit — `0` Celsius, `1` Fahrenheit |
| 15 | battery charge, percent |
| 16, 17 | battery voltage: whole volts, tenths |
| 4, 7, 10–14 | zone 1: target, hysteresis, four calibration offsets, current temperature |
| 18, 21–26 | zone 2, only when the payload is 28 bytes or longer |

All temperatures are signed bytes, **in whatever unit the fridge is currently set to**. Changing the unit changes the meaning of every subsequent reading, including the settable bounds. Tag your stored readings with the unit they were recorded in.

## Set

The Set command carries the entire settings block, so read the current state, change one field, and write it all back. Never build a Set from zeroed defaults.

Single-zone payload, in order after the command byte: locked, powered, run mode, battery protection, zone 1 target, highest settable, lowest settable, hysteresis, soft-start delay, unit, then zone 1's four calibration offsets.

Dual-zone payload appends zone 2's target, two pad bytes, its hysteresis, its four calibration offsets, and three trailing pad bytes. The zone 2 target comes **before** its pad bytes — putting it after is an easy mistake, and the fridge silently reads zero.

## The settings menu

These are the `E`-codes on the fridge's own panel, and the same values the Set command carries.

| | Meaning | Range | Default |
|---|---|---|---|
| E1 | Lowest settable temperature | -40 °C … E2 | -20 °C |
| E2 | Highest settable temperature | E1 … 40 °C | +20 °C |
| E3 | Temperature return (hysteresis) — how far it drifts above target before the compressor restarts | 1–10 °C | 3 °C |
| E4 | Soft-start delay | 0–10 min | 2 min |
| E5 | Temperature unit | C or F | C |
| E6–E8 | Calibration offsets by temperature band: displayed = measured + offset | -10 … +10 °C | 0 |

A fourth calibration byte exists in the frame that no manufacturer documentation describes. It reads zero on real hardware. Preserve it; don't expose it.

## Battery protection

The fridge cuts the compressor when its supply voltage falls, so a car fridge cannot flatten the battery you need to start the engine.

| Level | 12 V: cut off / restart | 24 V: cut off / restart |
|---|---|---|
| Low | 9.6 V / 10.9 V | 21.3 V / 22.7 V |
| Mid | 10.1 V / 11.4 V | 22.3 V / 23.7 V |
| High | 11.1 V / 12.4 V | 24.3 V / 25.7 V |

Use High on a starter battery, Low or Mid on shore power or a leisure battery.

## Prior work

The protocol was reverse-engineered by the fridge-owner community, and this package would not exist without it:

- [klightspeed/BrassMonkeyFridgeMonitor](https://github.com/klightspeed/BrassMonkeyFridgeMonitor) — Python, covers dual-zone
- [johnelliott/alpicoold](https://github.com/johnelliott/alpicoold) — Go, plus a [write-up](https://johnelliott.org/blog/reverse-engineering-a-bluetooth-fridge/)
- [jakub-hajek/alpicool-esp32-mqtt](https://github.com/jakub-hajek/alpicool-esp32-mqtt) — C++/ESP32
