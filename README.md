# Xbox One HDD Tool (PowerShell GUI)

Windows PowerShell GUI tool for preparing Xbox One HDD/SSD layouts, copying `OSU1.zip` update payload, and repairing `bootanim.dat`.

## Features

- Create Xbox One disk layout:
  - `Create 500GB`
  - `Create 1TB`
  - `Create 2TB`
  - `Create Custom` (fixed partitions + at least 50GB User Content)
- Copy update files from `OSU1.zip` to System Update partition in required layout:
  - `A/*.xvd`
  - `B/*.xvd`
  - `updater.xvd` in partition root
- Repair boot animation by copying `bootanim.dat` to:
  - `A\bootanim.dat`
  - `B\bootanim.dat`
- Auto-detect `gdisk64.exe` next to script.
- If `gdisk64.exe` is missing, the app can download it automatically after confirmation.

## Requirements

- Windows 10/11
- Run as **Administrator**
- PowerShell 5.1 or PowerShell 7 on Windows
- Internet access only if `gdisk64.exe` must be downloaded

## Safety

- Destructive actions erase target disk data.
- Always verify selected disk number before clicking any `Create ...` button.
- Do not run against system/boot disk.

## Run

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\xbox_disk_prep_gui.ps1
```

The script auto-relaunches itself hidden, so only the GUI window remains visible.

## OSU1 Input

- Use only `OSU1.zip`.
- Point the tool to the zip file with `Browse OSU1` or `Download OSU1`.
- The tool validates required files before copying.

## Notes

- Disk/partition GUIDs are set with `gdisk64.exe`.
- If automatic `gdisk` download fails (proxy/firewall/AV), place `gdisk64.exe` in the same folder as the script and run again.
