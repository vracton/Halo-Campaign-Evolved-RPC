<div align="center">
  <h1>Halo: Campaign Evolved Rich Presence</h1>
  <p>A simple app that shows what you are doing in Halo: Campaign Evolved in your Discord status.</p>
  <img src="assets/app.png" width="65%" alt="Application Screenshot" />
  <img src="assets/status.png" width="48%" alt="Discord Status Example" />
</div>

## Features

- **Automatic Mission Detection:** Uses OpenXBL activity to automatically show your current campaign mission or when you are in the menus.
- **Rich Presence:** Shows your current mission and play time in your Discord status.
- **Extra Info:** *(Optional)* A lightweight UE4SS Lua mod adds your current objective, weapon, vehicle, or turret to your Rich Presence.
- **Automatic Fallback:** The app continues to show mission information through OpenXBL when the optional Lua mod is not installed or detected.
- **Set & Forget:** Minimize the app to your system tray and let it update your Rich Presence automatically while you play.
- **OpenXBL:** Update frequency is optimized to preserve your free API limits.

## Setup Guide

1. Launch the application (download from [releases](https://github.com/vracton/Halo-Campaign-Evolved-RPC/releases/))
2. Create api key at [xbl.io](https://xbl.io/)
3. Paste api key into OpenXBL Input field
4. *(Optional)* To show additional info, like the current objective, weapon, vehicle, or turret, you will have to install a seperate application.
    - Download and install [UE4SS](https://www.nexusmods.com/halocampaignevolved/mods/9), following the instructions there.
    - Download and install the [Lua mod](https://github.com/vracton/Halo-Campaign-Evolved-RPC/releases/) into your UE4SS `Mods` folder.
    - Make sure `Broadcast extra info` is enabled in the app settings.
5. Launch Halo: Campaign Evolved

## Reporting Issues
To report issues (yes, there will likely be some - this is an early release), please open an [issue](https://github.com/vracton/Halo-Campaign-Evolved-RPC/issues) or DM `vracto` on Discord.

(also if you know how to get a colon in the activity name on Discord, please let me know)

## Acknowledgements

- **1Stalk** - for developing a [similar mod](https://github.com/1Stalk/Forza-Horizon-Discord-Rich-Presence) for Forza Horizon games, which I used as a reference for this project.
