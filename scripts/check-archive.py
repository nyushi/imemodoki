"""Validate the allowlist and reject local build paths before publication."""
import sys
import zipfile
from pathlib import PurePosixPath

with zipfile.ZipFile(sys.argv[1]) as z:
    for name in z.namelist():
        if name.endswith("/"):
            continue
        path = PurePosixPath(name)
        if ".." in path.parts or not name.startswith("Imemodoki.app/Contents/"):
            raise SystemExit("unexpected path: " + name)
        member = name.removeprefix("Imemodoki.app/Contents/")
        if member not in {"Info.plist", "MacOS/Imemodoki", "_CodeSignature/CodeResources",
                          "Resources/VoiceStart.wav", "Resources/VoiceNoTarget.wav",
                          "Resources/AppIcon.icns", "Resources/ThirdPartyNotices.txt"} and not (
            member.startswith("Resources/") and ".bundle/" in member
        ):
            raise SystemExit("unexpected member: " + member)
        if path.name == "settings.json" or ".sqlite" in name or b"/Users/" in z.read(name):
            raise SystemExit("private data or developer path: " + name)
