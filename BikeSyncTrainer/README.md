# BikeSyncTrainer

Open `BikeSyncTrainer.xcworkspace` at the repository root and select the **BikeSyncTrainer** scheme. The workspace uses modern Xcode build locations so Swift Package Manager can resolve the existing project's pinned dependency. The SwiftUI app and its embedded Watch companion build independently of the older Qt targets. The native targets require iOS or iPadOS 17 and watchOS 10 or later.

## First ride

1. Add a rider and select their name. Each launch opens the rider picker. The people button in Ride setup returns to the picker and disconnects devices.
2. Tap a device, then **Scan via Bluetooth**. A KICKR or compatible FTMS trainer supplies power, cadence when advertised and resistance control when supported. Use **Free ride** to ride with live equipment without Peloton. On first connection, begin pedaling and choose **Set level** to establish a known resistance. Use the shifting buttons on compatible Zwift Ride handlebars for one-step changes or hold the on-screen plus and minus controls to repeat. If two controllers appear, try the type 8 receiver first.
3. For heart rate, pair a Bluetooth strap directly to the iPad or iPhone. On a paired iPhone you can instead select **Use Apple Watch**, then open BikeSync on the Watch and press **Start**. Stop the Watch session separately. There is no Watch relay to iPad.
4. For class sync, connect Peloton. Leave BikeSyncTrainer visible beside the Peloton app in an iPad multitasking window or play the class on another device. An in-progress cycling workout opens the dashboard automatically and keeps the screen awake while active. Inactive windows pause polling and release automatic control.
5. Check the target against the video before enabling the lock. **Sync class time** adjusts the elapsed time if you skip the intro, pause or seek in the video. The class clock uses Peloton's workout start and cue offsets, so changes in video position are not detected automatically.
6. Lock starts at the midpoint. The plus and minus controls change your relative position, including outside the range. For example, 55 in 40–60 becomes 35 in 20–40 and 50 in 20–60. For single-value targets, adjustments carry as an absolute offset between single-value targets. Ranges retain the last proportional choice. Output stays within 0–100 on the Peloton scale and uses the trainer's supported brake range. The displayed resistance is a requested setting, not a reading from the brake. Unlocking stops future changes. A lost connection to Peloton, stale trainer data or a stop in pedaling releases the lock. After recovery, check the target and enable the lock again. Use the antenna menu to pair devices during a live ride, or **Resume class** if you ended the dashboard while the class was still active. A trainer may keep its last setting when you end a ride.

**Practice ride** uses simulated data only. It alternates between 40–60 and 20–40 every 15 seconds. Practice never sends trainer commands.

## Peloton configuration

Use a Peloton-authorized public OAuth client configured for the third-party API. A developer can supply `PELOTON_CLIENT_ID` in Xcode build settings or through the legacy `PELOTON_SECRET_KEY` variable used as a client ID by `src/peloton.h`. The app also accepts the public ID during setup. Never enter a client secret. Configure `PELOTON_REDIRECT_URI` to match the registered HTTPS callback. The default mirrors the existing QZ integration. This repository does not supply a client registration.

The native client follows `src/WebPelotonAuth.qml` and `src/peloton.cpp`. It uses a nonpersistent web view, intercepts the callback, validates OAuth state and exchanges a PKCE-protected code. It reads the latest workout, workout details and instructor cues, with target metrics and performance graph fallbacks. Classes without supported targets remain manual. Peloton playback stays in the Peloton app.

## Data on shared devices

Riders are convenience profiles. Anyone with device access can open any profile. Name and optional details are saved in a protected local file excluded from backups. Access and refresh tokens are stored individually by rider in this device's Keychain. Use **Disconnect** to remove a Peloton login. The pencil beside a name lets you edit or delete the profile and remove its login. If an unreadable rider file needs to be archived, the app keeps a recovery copy on the device. If a reinstall or archival leaves logins without matching riders, **Remove old Peloton logins** clears those credentials after confirmation. Local deletion does not revoke the provider's authorization or delete an external account.

Heart rate, device identifiers, ride metrics and class details are used in memory. The Watch uses HealthKit for an indoor cycling session and sends pulse readings to its paired iPhone through WatchConnectivity. The app discards its workout builder when stopped. It does not write a second ride to Apple Health. Heart zones are approximate visual indicators. The app estimates maximum pulse using 220 minus age or 185 bpm when age is unknown. The Watch uses fixed display thresholds of 110, 130, 150 and 170 bpm. No analytics, cloud profile sync, Strava uploads or other legacy integrations are enabled in this target.

## Checks

From the repository root, run `swift test --package-path BikeSyncTrainer` for the core suite. Use Product → Test in the workspace with a dedicated iOS simulator for the UI test. It exercises rider creation, selection, the 55 → 35 lock transition, switching, relaunch and deletion. It attaches screenshots to the test result. Avoid real rider data on the test device.

Before distribution, verify the signing team and bundle identifiers, Peloton registration, live sign-in and playback timing, physical trainer resistance and command acknowledgments, actual handlebar firmware, chest strap and Watch delivery. Simulators and test fixtures cannot establish those results.
