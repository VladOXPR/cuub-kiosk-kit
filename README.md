# CUUB kiosk kit

Moves a station from Relink to CUUB. `cabinet/` points the cabinet at the CUUB
broker from a Windows VM. `setup-kiosk.sh` then sets up the kiosk tablet:
installs the CUUB pilot app, removes Relink, configures Android, and checks
the kiosk, the card reader and the cabinet in cuub-api. Everything is in this
folder except the Google Cloud CLI, Parallels (Windows), and a supplier login
for the cabinet tool.

## Once per computer

1. Get this folder: unzip `cuub-kiosk-kit.zip`, or clone the private repo
   `git clone https://github.com/VladOXPR/cuub-kiosk-kit.git`.
2. Install the Google Cloud CLI: <https://cloud.google.com/sdk/docs/install>
   (with Homebrew: `brew install --cask google-cloud-sdk`).

## Once per day

```bash
gcloud auth login
```

Use a Google account with access to the `keyextract-482721` project.

## Cabinet (Windows, before the script)

`cabinet/` holds WriteMQTTSNTool, the debug-cable driver, the broker CA and
the supplier's guide. [`cabinet/README.md`](cabinet/README.md) has the steps:
set up the Windows VM once, then for each station back up Relink's settings,
write CUUB's, and power-cycle.

## Per station

1. The cabinet must already be on the CUUB broker (written with
   WriteMQTTSNTool and power-cycled, see above). The script checks this first.
   The cabinet goes online through the tablet's mobile data, so the script
   first sets the T-Mobile IoT APN on the tablet and checks it has internet.
   For a station new to CUUB it first adds the station's broker password and
   puts it on the gateway allowlist. Adding it to the allowlist restarts the
   gateway, which pauses rents and returns at every station for about 30
   seconds, so set up new stations when rents are quiet. Your Google account
   needs SSH and sudo on the `mqtt` VM for this.
2. Plug the tablet into the computer by USB.
3. Open Terminal and run the script. You can type `bash ` and drag
   `setup-kiosk.sh` into the window:

   ```bash
   bash /path/to/cuub-kiosk-kit/setup-kiosk.sh
   ```

4. Do what it asks:
   - **"Tablet dropped off USB"**: unplug and replug the cable.
   - **At the end**: unplug the computer from the tablet, plug the M2 card
     reader into the tablet, and power-cycle the station. It waits until the
     cabinet and the reader are both online.
5. When it prints `=== CUBT… done ===`, do one test rent and return.

Running it again on the same tablet is safe.

## If it stops

It prints `STOP:` with what to do. The common ones:

| Message | What to do |
|---|---|
| `gcloud could not read the API token` | Run `gcloud auth login`, then the script again. |
| `Plug in one USB station…` | No tablet (or more than one) on USB. Check the cable. |
| `the tablet has no mobile internet …` | Check the SIM is seated and active. The line above it shows the SIM's carrier code; only T-Mobile IoT (310260 / 311882) gets its APN set automatically. |
| `could not reach the broker VM to enroll …` | Your account lacks SSH/sudo on the `mqtt` VM. Ask an admin to run the script once for that station. |
| `cuub-api has no MQTT password for …` | The station is missing or incomplete in cuub-api. Check it in the dashboard. |
| `the cabinet never logged in to mqtt.cuub.tech` | Re-check the cabinet's broker settings, power-cycle, run again. |
| `the cabinet has not answered since the power-cycle` | Power-cycle the station again. The cabinet goes online through the tablet's serial cable and mobile data. |

## Undo

With the tablet plugged in: `bash /path/to/cuub-kiosk-kit/reset-to-relink.sh`.
It puts Relink back from the copy saved in `relink-backup/` when the station
was set up from this folder.

## Notes

- Runs on macOS (Apple Silicon or Intel). Linux works the same, but adb needs
  USB permission for the tablet (a udev rule). Not Windows.
- `kit-info.txt` says which app version and build this folder carries.
- The app in `apk/` contains the kiosk API token, like every pilot tablet.
  Share this folder the way you would hand over a tablet, not publicly.
