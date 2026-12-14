# BikeSyncTrainer

Open `BikeSyncTrainer.xcworkspace` at the repository root and select the **BikeSyncTrainer** scheme. The workspace uses modern Xcode build locations so Swift Package Manager can resolve the existing project's pinned dependency. The SwiftUI app and its embedded Watch companion build independently of the older Qt targets. The native targets require iOS or iPadOS 17 and watchOS 10 or later.

## First ride

1. Add a rider and select their name. Each launch opens the rider picker. The people button in Ride setup returns to the picker and disconnects devices.
2. Tap a device, then **Scan via Bluetooth**. A KICKR or compatible FTMS trainer supplies power, cadence when advertised and resistance control when supported. Use **Free ride** to ride with live equipment without Peloton. On first connection, begin pedaling and choose **Set level** to establish a known resistance. Use the shifting buttons on compatible Zwift Ride handlebars for one-step changes or hold the on-screen plus and minus controls to repeat. If two controllers appear, try the type 8 receiver first.
3. For heart rate, pair a Bluetooth strap directly to the iPad or iPhone. On a paired iPhone you can instead select **Use Apple Watch**, then open BikeSync on the Watch and press **Start**. Stop the Watch session separately. There is no Watch relay to iPad.
4. For class sync, connect Peloton or set up the [QZ bridge](#qz-bridge). Leave BikeSyncTrainer visible beside the Peloton app in an iPad multitasking window or play the class on another device. An in-progress cycling workout opens the dashboard automatically and keeps the screen awake while active. Inactive windows pause polling and release automatic control.
5. Check the target against the video before enabling the lock. **Sync class time** adjusts the elapsed time if you skip the intro, pause or seek in the video. The class clock uses Peloton's workout start and cue offsets, so changes in video position are not detected automatically.
6. Lock starts at the midpoint. The plus and minus controls change your relative position, including outside the range. For example, 55 in 40–60 becomes 35 in 20–40 and 50 in 20–60. For single-value targets, adjustments carry as an absolute offset between single-value targets. Ranges retain the last proportional choice. Output stays within 0–100 on the Peloton scale and uses the trainer's supported brake range. The displayed resistance is a requested setting, not a reading from the brake. Unlocking stops future changes. A lost connection to Peloton, stale trainer data or a stop in pedaling releases the lock. After recovery, check the target and enable the lock again. Use the antenna menu to pair devices during a live ride, or **Resume class** if you ended the dashboard while the class was still active. A trainer may keep its last setting when you end a ride.

**Practice ride** uses simulated data only. It alternates between 40–60 and 20–40 every 15 seconds. Practice never sends trainer commands.

## Peloton configuration

Use a Peloton-authorized public OAuth client configured for the third-party API. A developer can supply `PELOTON_CLIENT_ID` in Xcode build settings or through the legacy `PELOTON_SECRET_KEY` variable used as a client ID by `src/peloton.h`. The app also accepts the public ID during setup. Never enter a client secret. Configure `PELOTON_REDIRECT_URI` to match the registered HTTPS callback. The default mirrors the existing QZ integration. This repository does not supply a client registration.

The native client follows `src/WebPelotonAuth.qml` and `src/peloton.cpp`. It uses a nonpersistent web view, intercepts the callback, validates OAuth state and exchanges a PKCE-protected code. It reads the latest workout, workout details and instructor cues, with target metrics and performance graph fallbacks. Classes without supported targets remain manual. Peloton playback stays in the Peloton app.

## QZ bridge

If you already use QZ (qdomyos-zwift) with your own Peloton login, BikeSyncTrainer can read class targets from it over your local network. It needs no Peloton client registration in BikeSyncTrainer. QZ keeps the login. BikeSyncTrainer only reads class progress and is still the only app that pairs with and controls the KICKR and other hardware. It never sends commands, setting changes or credentials to QZ. The bridge is off by default and set separately for each rider.

### Setup

1. Run QZ on a separate phone, tablet or computer on the same trusted Wi-Fi, signed in to Peloton in QZ. Keep QZ open and awake during the ride.
2. In QZ settings, turn on **Fake Device (Bike)** and restart QZ when asked. Turn on **Continuous Moving** too. QZ only moves through a class while its device is moving, and the fake bike has no speed of its own.
3. Don't connect QZ to the trainer, and don't pick QZ's virtual bike in BikeSyncTrainer's device list. If QZ reports a named device instead of the fake bike, BikeSyncTrainer won't use its targets. QZ reports some real devices without a name too, so the lock is available only after QZ confirms that Fake Device (Bike) is on and the running bike has the fake bike's empty Bluetooth identifier (`00:00:00:00:00:00`, or a null UUID on iOS). Without that, targets are shown but the lock stays off. Restart QZ after changing the setting.
4. In BikeSyncTrainer, open **Ride setup → QZ bridge → Set up**. Choose **QZ Fitness WebSocket** under **Nearby** and allow Local Network access when asked. QZ's built-in server picks a new port at each launch, and Bonjour finds the current one. To enter an address yourself, enable QZ's `user_QZWS (WebServer)` under **Settings → Template Settings**, set a port (6666 by default) and restart QZ. Then enter QZ's private IPv4 address and that port. BikeSyncTrainer accepts only private, link-local, loopback or `.local` addresses.
5. Start the class the way you normally do with QZ. When QZ reports progress through a class with Peloton resistance or cadence targets, the dashboard opens. Check the target and enable the lock as usual.

Turning the bridge on pauses direct Peloton polling for that rider, and turning it off resumes it. Only one source supplies targets at a time, and changing the source ends a live class. Manual, Free and Practice rides work as before.

### What the bridge reads

BikeSyncTrainer connects to `ws://<QZ address>:<port>/`. For a service found under **Nearby**, it saves the service name and, at each connection, resolves it with a plain TCP connection that sends nothing. It then connects by URL to the resolved address, which must be a private IPv4 address. It reads the `workout` push QZ sends every second (`training_row_index`, `training_row_elapsed`, device type, connection and pause state, device name, workout name and start date). It also sends two read-only requests and nothing else:

- `{"msg":"gettrainingprogram"}`. QZ answers with the loaded rows. BikeSyncTrainer uses `duration_s`, `lower/upper_requested_peloton_resistance`, `lower/upper_cadence`, `openEnded` and `waitForLap` from these rows.
- `{"msg":"getsettings","content":{"keys":["applewatch_fakedevice"]}}`. QZ answers with that one setting, **Fake Device (Bike)**. Its answer only enables the lock.

The other fields in QZ's messages are discarded. Both requests repeat every 10 seconds, and sooner when the workout name or start date changes, so a replaced class is detected. Rows and the setting are trusted for 20 seconds after QZ last confirmed them. QZ sends every answer to all connected clients. BikeSyncTrainer accepts only one answer per open request, within 5 seconds and for the same class. Answers for a saved file another client opened, empty row lists, settings answers without the Fake Device key and unrequested answers are ignored. Rows and the setting are read again after standby, after QZ's start prompt, when the row index goes back and when QZ loses its device, even if the class title is the same. Requests still open when the row index goes back are dropped. See `src/templateinfosenderbuilder.cpp` and `docs/40_web_socket_api.md`.

QZ sets the class clock. Its Peloton timeline starts at the first instructor cue, so use QZ's Peloton offset if targets are early or late. **Sync class time** isn't available for bridged classes. A target changes only when QZ moves to the next row. QZ's elapsed time within a row keeps counting during a pause, so BikeSyncTrainer holds the current row until QZ advances. Rows without a fixed length, which wait for a lap or another transition, have no place on the class clock. While QZ is on one, no target applies.

### Safety

The lock is released, and stays off until you enable it again, when:

- no fresh `workout` push arrives for 3 seconds, including when pushes resume after such a gap
- the connection drops
- QZ is paused
- QZ is loading or changing a class
- QZ hasn't confirmed the class rows or Fake Device (Bike) in the last 20 seconds
- QZ is on a row without a fixed length
- QZ isn't using a bike
- QZ reports a named device

The lock is released once. Changes you make by hand afterwards are kept. A locked level still waiting for the trainer's acknowledgment is dropped if, when the trainer is ready, the class source is no longer current or the class has moved to another target. This also applies to direct Peloton sync. In the states above, the dashboard hides the current and next targets of a QZ class until QZ reports a current position again. Trainer and pulse readings, and the ride statistics built from them, keep updating while QZ's class clock is held.

QZ standby, QZ's unanswered "start this Peloton workout?" prompt, a finished class, or a class without Peloton targets, such as power zone or non-cycling classes, ends the dashboard. A replaced class starts fresh with the lock off and sends no trainer commands until you lock again. The bridge connects only while BikeSyncTrainer is active. It disconnects when the app moves to the background and retries every few seconds while active. **Retry now** reconnects immediately.

### Limits

- QZ's local server has no password or encryption, and any device on the network can read it. Its API also accepts control commands from other clients. Use the bridge only on a network you trust. Guest networks that isolate clients block it.
- If QZ runs on the same iPad, iPadOS can suspend it in the background, which stops updates. Run QZ on another device.
- On macOS, Qt reports a zero Bluetooth address for every Bluetooth LE device, so with QZ on a Mac the identifier check can't tell the fake bike from an unnamed real one. Keep QZ disconnected from the trainer.
- **Nearby** needs QZ to have a private IPv4 address on the network. IPv6-only networks aren't supported.
- iPadOS asks for Local Network permission. If it's denied, discovery and connections fail until you allow it in Settings → Privacy & Security → Local Network.
- QZ must already have loaded the class. BikeSyncTrainer doesn't start, stop or change anything in QZ.

## Data on shared devices

Riders are convenience profiles. Anyone with device access can open any profile. Name, optional details and the rider's QZ bridge address are saved in a protected local file excluded from backups. Deleting a rider removes their bridge setting. Access and refresh tokens are stored individually by rider in this device's Keychain. Use **Disconnect** to remove a Peloton login. The pencil beside a name lets you edit or delete the profile and remove its login. If an unreadable rider file needs to be archived, the app keeps a recovery copy on the device. If a reinstall or archival leaves logins without matching riders, **Remove old Peloton logins** clears those credentials after confirmation. Local deletion does not revoke the provider's authorization or delete an external account.

Heart rate, device identifiers, ride metrics and class details are used in memory. The Watch uses HealthKit for an indoor cycling session and sends pulse readings to its paired iPhone through WatchConnectivity. The app discards its workout builder when stopped. It does not write a second ride to Apple Health. Heart zones are approximate visual indicators. The app estimates maximum pulse using 220 minus age or 185 bpm when age is unknown. The Watch uses fixed display thresholds of 110, 130, 150 and 170 bpm. No analytics, cloud profile sync, Strava uploads or other legacy integrations are enabled in this target.

## Checks

From the repository root, run `swift test --package-path BikeSyncTrainer` for the core suite. On macOS it includes the QZ bridge tests. They decode QZ-shaped `workout`, `R_gettrainingprogram` and `R_getsettings` messages and check timing, staleness, pause, device, Fake Device confirmation, rows without a fixed length, expiry, restart, class-change and rate-limit handling. They also run the real WebSocket client against a loopback server on an ephemeral `127.0.0.1` port, both by URL and through the resolve-then-URL path used for **Nearby** services, and check that the only messages sent are the two read requests. Bonjour itself isn't used in these tests. No network access or external tools are needed. Use Product → Test in the workspace with a dedicated iOS simulator for the UI test. It exercises rider creation, selection, the 55 → 35 lock transition, switching, relaunch and deletion. It attaches screenshots to the test result. Avoid real rider data on the test device.

Before distribution, verify the signing team and bundle identifiers, Peloton registration, live sign-in and playback timing, a live QZ bridge session against a real QZ build with a Fake Device (Bike) and Local Network permission, connected both through Bonjour and by manual address, physical trainer resistance and command acknowledgments, actual handlebar firmware, chest strap and Watch delivery. Simulators and test fixtures cannot establish those results.
