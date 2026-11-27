# Cabinet → CUUB broker (Windows)

Do this before `setup-kiosk.sh`. WriteMQTTSNTool writes the cabinet's broker
settings over the Relink debug cable. It only runs on Windows; on a Mac use a
Parallels Windows 11 VM (UTM cannot pass the cable through).

| File | What it is |
|---|---|
| `WriteMQTTSNTool_tng_v3.0_boxed-S06.exe` | The supplier's cabinet writer for 6-slot stations |
| `WriteMQTTSNTool_boxed_s08s24s48A06.exe` | The same for tall 24- and 48-slot stations (CS-S24, CS-S48) |
| `CH341SER/` | Driver for the debug cable (CH340 USB-serial), Intel and ARM Windows, for both station sizes |
| `cuub-mqtt-ca.crt` | CUUB broker CA, the same file for every cabinet |
| `supplier-guide.pdf` | The supplier's procedure for 6-slot stations, with screenshots |
| `supplier-guide-24-48.pdf` | The same for tall stations |

## Once per Windows machine

1. **Windows.** Parallels → new Windows 11 VM (on Apple Silicon it downloads
   the ARM version, which is right). No product key needed.
2. **Copy this folder to `C:\cabinet`.** In Windows File Explorer, your Mac
   home folder is `\\Mac\Home`, for example
   `\\Mac\Home\Desktop\cuub-kiosk-kit\cabinet`. Copy it, then paste it on
   `C:\` so the files are in `C:\cabinet`.
3. **Driver.** Start → type `powershell` → right-click **Windows PowerShell**
   → **Run as administrator**, then:

   ```powershell
   pnputil /add-driver C:\cabinet\CH341SER\CH341SER.INF /install
   ```

   It should say the driver package was added. Do not use `SETUP.EXE`; it
   fails on ARM Windows.
4. **Supplier login.** The tool asks for a user name, password and captcha.
   The first login ties that account to this Windows machine, so each
   machine needs its own account from the supplier (Relink). `license
   expired!` means the supplier has to renew the account. Both tools use the
   same login.

## Per station

1. **Cable.** Station powered on. The green CH340 board's switch goes to the
   arrow marked 下载, and its USB plugs into the Mac.
   - **6-slot:** peel the dust film off the USB bay on the bottom of the
     station and plug the cable into the **middle** port.
   - **Tall 24/48-slot:** open the door at the back of the slot column.
     Inside is a green board screwed to the wall; plug the cable into its
     USB-A port (photo on page 2 of `supplier-guide-24-48.pdf`).
2. **Give the cable to Windows.** When Parallels asks where to connect the
   USB device, pick Windows. If it does not ask: Parallels menu **Devices →
   USB & Bluetooth** → the USB Serial / CH340 device.
3. **Find the port.** Device Manager → **Ports (COM & LPT)** → **USB-SERIAL
   CH340 (COMx)**. Remember COMx.
4. **Open the tool.** Run `C:\cabinet\WriteMQTTSNTool_tng_v3.0_boxed-S06.exe`
   (6-slot) or `C:\cabinet\WriteMQTTSNTool_boxed_s08s24s48A06.exe` (tall),
   log in, click **Refresh**, pick COMx, click **Open**. It says
   `open serial port success`.
5. **Back up Relink's settings first.** Click **ReadSN**, both
   **ReadAddress** buttons, **ReadSecurity** and **ReadFile**, then take a
   screenshot of the window. These are what you restore to put the station
   back on Relink. Never write a new SN: the tall-station tool has a
   **WriteSN** button; do not click it.
6. **Write CUUB's settings.**
   - **WriteSecurity:** MQTT User = the station ID that ReadSN shows
     (`CUBT…`). MQTT Pass = dashboard → station page → **Broker login**
     card. MQTT Topic Name and MQTT ClientID = the same station ID (the
     broker only accepts a cabinet's messages under its own ID, and the
     tall-station tool refuses to write if either is empty). MQTT SSL Type
     `2`.
   - **WriteFile:** MQTT CA cert = `C:\cabinet\cuub-mqtt-ca.crt`. Leave the
     device cert and key empty.
   - **WriteAddress** (top row, primary broker): `mqtt.cuub.tech`, port
     `8883`.
7. **Check.** Click each matching **Read** button and compare.
8. **Finish.** Unplug the debug cable, close the back door on a tall
   station, and power-cycle the station (off 10 s, then on). Then run
   `setup-kiosk.sh` on the Mac; it checks first that the cabinet logged in to
   the CUUB broker.
