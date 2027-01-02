#!/usr/bin/env python3
"""Makes the pictures for the App Store from real screens of the iPhone app.

  scripts/store-pictures.py SIMULATOR_ID [en] [pl]

The simulator has to be an iPhone 16 Pro Max, whose screen has the size that the store takes: 1320 x 2868.
It loses the notes of Noter it has, so make one only for this. The texts are in store/pictures.json. The pictures go to dist/store.
"""

import datetime as dt
import html
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SIZE = (1320, 2868)
APP = "co.vstorm.noter.ios"
ENV = {"DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer"} | os.environ


def run(*command: str, **more) -> str:
    return subprocess.run(command, check=True, text=True, capture_output=True, env=ENV | more.pop("env", {}), **more).stdout


def write_notes(folder: pathlib.Path, files: dict[str, list[str]]) -> None:
    """`{+2}` in a text is the day after tomorrow. The first file is the one that changed last."""
    shutil.rmtree(folder, ignore_errors=True)
    today = dt.date.today()
    for age, (name, lines) in enumerate(files.items()):
        text = "\n".join(lines) + "\n"
        for days in range(-3, 15):
            text = text.replace("{%+d}" % days, (today + dt.timedelta(days)).isoformat())
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        changed = time.time() - 60 - age * 2400
        os.utime(path, (changed, changed))


def take_screens(simulator: str, language: str, setup: dict, out: pathlib.Path) -> None:
    data = pathlib.Path(run("xcrun", "simctl", "get_app_container", simulator, APP, "data").strip())
    write_notes(data / "Documents" / setup["folder"], setup["notes"])
    shutil.rmtree(data / "Library/Application Support/Noter", ignore_errors=True)
    run("xcrun", "simctl", "status_bar", simulator, "override", "--time", "9:41", "--batteryLevel", "100", "--batteryState", "discharging", "--cellularBars", "4")
    result = out / "screens.xcresult"
    shutil.rmtree(result, ignore_errors=True)
    run(
        "xcodebuild", "test", "-project", "apple/Noter.xcodeproj", "-scheme", "NoterPhone", "-destination", f"id={simulator}", "ARCHS=arm64",
        "-derivedDataPath", "build/phone", "-skipPackagePluginValidation", "CODE_SIGN_IDENTITY=-", "-only-testing:NoterPhoneUITests/StorePictures", "-resultBundlePath", str(result),
        cwd=ROOT, stdin=subprocess.DEVNULL,
        env={"TEST_RUNNER_NOTER_PICTURES": language, "TEST_RUNNER_NOTER_PICTURES_NOTE": setup["note"], "TEST_RUNNER_NOTER_PICTURES_BOARD": setup["board"]},
    )  # fmt: skip
    files = out / "attachments"
    shutil.rmtree(files, ignore_errors=True)
    run("xcrun", "xcresulttool", "export", "attachments", "--path", str(result), "--output-path", str(files))
    for test in json.loads((files / "manifest.json").read_text()):
        for item in test["attachments"]:
            name = item["suggestedHumanReadableName"].split("_")[0]
            shutil.copy(files / item["exportedFileName"], out / f"{name}.png")


def compose(language: str, slides: list[dict], screens: pathlib.Path, out: pathlib.Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    style = (ROOT / "store/pictures.css").read_text()
    for number, slide in enumerate(slides, 1):
        page = f"""<!doctype html><html lang="{language}"><meta charset="utf-8"><style>{style}</style>
<body class="{slide.get("look", "light")}"><h1>{html.escape(slide["title"]).replace(chr(10), "<br>")}</h1><p>{html.escape(slide["detail"])}</p>
<div class="phone"><img src="{(screens / (slide["screen"] + ".png")).as_uri()}"></div></body></html>"""
        picture = out / f"{number}-{slide['screen']}.png"
        with tempfile.TemporaryDirectory() as folder:
            source = pathlib.Path(folder) / "slide.html"
            source.write_text(page, encoding="utf-8")
            run(CHROME, "--headless=new", "--hide-scrollbars", "--allow-file-access-from-files", f"--user-data-dir={folder}/profile", f"--window-size={SIZE[0]},{SIZE[1]}", f"--screenshot={picture}", source.as_uri())
        # The store refuses pictures with transparency.
        run("magick", str(picture), "-background", "white", "-alpha", "remove", "-alpha", "off", str(picture))
        size = run("magick", "identify", "-format", "%w %h %A", str(picture))
        if size.split()[:2] != [str(SIZE[0]), str(SIZE[1])]:
            sys.exit(f"{picture} has the size {size}")
        print(picture.relative_to(ROOT))


def main() -> None:
    simulator, *languages = sys.argv[1:] or sys.exit(__doc__)
    setup = json.loads((ROOT / "store/pictures.json").read_text())
    for language in languages or list(setup):
        screens = ROOT / "build/store" / language
        screens.mkdir(parents=True, exist_ok=True)
        if not os.environ.get("KEEP_SCREENS"):
            take_screens(simulator, language, setup[language], screens)
        compose(language, setup[language]["slides"], screens, ROOT / "dist/store" / language)


if __name__ == "__main__":
    main()
