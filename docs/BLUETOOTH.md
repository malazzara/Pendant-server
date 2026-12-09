# Bluetooth link (pendant ↔ phone app)

When the iPhone app is near, the pendant reaches the server **through the phone** over
Bluetooth LE and switches its own Wi-Fi off to save battery. Away from the phone (or if the
app isn't running), it goes back to Wi-Fi on its own. The server is unchanged: the phone is a
dumb, encrypted pipe to it.

Code: `firmware/pendant/ble_link.cpp` (pendant), `ios/Pendant/Link/PendantLink.swift` (app).

## What goes over it
Everything the pendant does online: check-ins (`/v1/events`, timers, results, find my
pendant), acks, history, notes, talking (`/v1/talk`, 8-bit mu-law audio both ways), reading
a result aloud (`/v1/speak`) and firmware updates (slower than Wi-Fi: a minute or two).
Wi-Fi setup (the PWR button hotspot) still uses Wi-Fi.

## GATT
- Service `7a3c0001-5e8b-4e0c-9d3b-2f1a6c4d8e10`, advertised every 0.5–1 s, name "Pendant".
- `7a3c0002-…` RX: the phone writes (without response).
- `7a3c0003-…` TX: the pendant notifies.
- No Bluetooth pairing: security comes from the shared device token (below).

## Packets
Byte 0 says what follows: `0x00` handshake (plain), `0x01` sealed:
`ciphertext + 16-byte tag`, AES-256-GCM. Nonce (12 bytes) = `[dir, 0, 0, 0, counter u64 LE]`,
dir 1 = phone→pendant, 2 = pendant→phone; each direction counts from 0 per session.

### Handshake (both sides prove they know the device token)
1. phone → `00 'h'` + nonceA (16 random bytes)
2. pendant → `00 'H'` + nonceB (16) + HMAC-SHA256(token, `"pendant-ble-1 P"` ‖ nonceA ‖ nonceB)
3. phone checks it (a pendant that fails is someone else's: skipped), sends
   `00 'a'` + HMAC-SHA256(token, `"pendant-ble-1 A"` ‖ nonceA ‖ nonceB)
4. both: key = HMAC-SHA256(token, `"pendant-ble-1 K"` ‖ nonceA ‖ nonceB)
5. pendant → sealed `'W'` + firmware build. Linked.

### Sealed messages (first byte = type)
| From | Bytes | Meaning |
|---|---|---|
| pendant | `O id` | open a connection to the server |
| phone | `o id ok` | opened (1) or couldn't (0) |
| pendant | `D id data…` | bytes for the server |
| phone | `d id data…` | bytes from the server |
| phone | `c id` | the server closed it (sent after the last `d`) |
| pendant | `C id` | the pendant is done with it |
| pendant | `K id u32` | credits: total bytes of this connection read so far |
| phone | `n` | nudge: something changed, check in now |

The phone keeps at most 32 KB unacknowledged per connection; the pendant buffers 64 KB per
connection. Up to two at a time (a question and a check-in); the pendant sends ordinary
HTTP/1.1 (with its token) through each and the phone passes the bytes to the server over TLS.

### Recovery
- Handshake not finished within 15 s (pendant) / 12 s (phone): the side hangs up and the phone
  connects again. So a stray app that connects can't hold the pendant's only connection.
- A packet that fails its check, or one the pendant couldn't send: hang up and start over
  (the counters would no longer agree).
- A new hello on a live link (iOS relaunched the app) ends the open connections at once.
- A pendant that fails the token check is skipped; the remembered pendant gets two tries.
  Pairing again clears all of that.

## Power
- Link idle: 120–240 ms connection interval, latency 4. While a request or a question is going
  through: 15–30 ms.
- Wi-Fi is turned off 5 s after the link is up (only while idle) and back on when the link
  drops. Wi-Fi modem sleep is now always on (required with Bluetooth, and it saves power).
- After 3 failed requests through the phone in 5 minutes, the pendant uses Wi-Fi for 10 minutes.
  (A server error doesn't count: only the link failing.)
- The Wi-Fi setup hotspot doesn't open by itself within 10 minutes of the phone being linked,
  and if it did open by itself it closes again when the phone links.

## iOS
- Background mode `bluetooth-central` and state restoration: iOS relaunches the app in the
  background when the pendant needs it. A request in flight also asks for background time.
- The pendant's identifier is remembered; a pending connect means iOS links again as soon as it
  is back in range.
- Settings → "Pendant link" shows the state and can turn the link off.
- If you swipe the app away, iOS stops the link until you open it again; the pendant uses Wi-Fi.

## Safe updates
Since this version the pendant keeps a wireless update only after it has reached the server
(`confirmFirmware()`); if the new firmware crashes or restarts before that, the bootloader
goes back to the previous version.
