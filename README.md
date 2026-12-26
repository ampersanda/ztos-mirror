# ztOS Mirror

Shows the screen of a [ztOS](https://ztos.ampersanda.dev) phone in a window on a Mac. A click or a drag on the picture is a finger on the phone.

Free. For macOS 13 or later.

**[Download ztOS-Mirror.dmg](https://github.com/ampersanda/ztos-mirror/releases/latest/download/ztOS-Mirror.dmg)**, open it and double-click the icon. The app puts itself in Applications.

> [!WARNING]
> Experimental, as the ports of ztOS are. You use it at your own risk.

## How to use it

1. Plug the phone into the Mac with a USB cable.
2. Open ztOS Mirror. The address `172.16.42.1` is the phone over the cable.
3. Write the user and the password of the phone and press Connect. A new ztOS has the user `alarm` with the password `alarm`. For a phone that takes keys only, leave the password empty: the app uses the keys in `~/.ssh`, or the key file you choose at **SSH key**.

The phone needs `wayvnc` (`sudo pacman -S wayvnc`).

## What it does

- **Touch.** Click or drag with the mouse. The wheel, or two fingers on the trackpad, scrolls.
- **Record.** File > Start Recording (⌘R) writes an .mp4 to `Movies/ztOS Mirror`.
- **Screenshot.** ⌘S saves a .png to `Pictures/ztOS Mirror`. ⇧⌘C copies one.
- **Frame rate.** View > Show Frame Rate puts the frames a second in the title. The limit is 15, 30 or 60. A phone sends frames only when its screen changes, and a slow phone sends fewer than the limit: a Mi Max 2 gives about 8 a second while a list scrolls.
- **Phone keys.** Back (⌘[), Start (⇧⌘H), wake the screen or turn it off, in the Phone menu.
- **Window.** Keep on Top (⌘T), Actual Size (⌘1), Half Size (⌘2).

## How it works

The app starts the Mac's own `ssh` to the phone. Through that link it starts `wayvnc` on the phone, which listens only on the phone itself, and reads its picture. Touches go the same way, to the control pipe of the ztOS shell. Nothing leaves the cable except to the phone, and everything stops when the window closes.

The first time, the app remembers the phone's SSH key. After you flash the phone again, choose **Forget Saved Phones** in the app's menu.

## Build

Needs Xcode and [xcodegen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open ztOSMirror.xcodeproj
```

`scripts/release.sh` makes the notarized disk image.

## Licence

GPL-3.0.
