Description

Fixes the stuck "Follow the O.R.C. signal towards the Pines" objective in the Signals and Stashes quest.
In my save, I was standing on the mushroom directly above the bugged area before applying the fix. See the video for the exact location.
Installation instructions

Save your game and close Grounded 2.
Temporarily disable Steam Cloud.
Download the script and open PowerShell in your Downloads folder.
Run:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Grounded2-PinesFix-v1.1.ps1"
Select your affected save, type 
DOWNLOAD
, then 
FIX
 to confirm.
Load the repaired save and re-enter the affected area.
Save your progress and re-enable Steam Cloud.
Add 
-CheckOnly
 to the command to test without modifying your save.
Main features

Automatic detection of the broken quest trigger.
Automatic save backup.
Changes only one byte in the decompressed save.
Restores normal quest progression without skipping objectives.
No mod loader or game file modifications.
Requirements

Windows PowerShell 5.1 or later.
Grounded 2 save version 0.6.0.5.
Internet connection to download the open-source ooz decoder.
Tested on my own affected save. Other save versions are not supported.
Credits

Developed by bl3ndi with assistance from ChatGPT.
Thanks to powzix for the open-source ooz decompressor: https://github.com/powzix/ooz
