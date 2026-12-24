"""Run after `flutter create` + file copy, before `flutter build`.
1) paints Android's own launch screen navy (no more black screen)
2) adds the Nastaliq calligraphy font used by the splash title"""
import pathlib
import re
import urllib.request

NAVY = "#051C4E"
FONT_URL = ("https://raw.githubusercontent.com/google/fonts/main/ofl/"
            "notonastaliqurdu/NotoNastaliqUrdu%5Bwght%5D.ttf")

res = next(pathlib.Path(".").glob("**/android/app/src/main/res"))
project = res.parents[4]


def write(path, text):
    f = res / path
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text('<?xml version="1.0" encoding="utf-8"?>\n' + text, encoding="utf-8")


def styles(parent, launch_extra=""):
    return f"""<resources>
    <style name="LaunchTheme" parent="{parent}">
        <item name="android:windowBackground">@drawable/launch_background</item>{launch_extra}
    </style>
    <style name="NormalTheme" parent="{parent}">
        <item name="android:windowBackground">@color/splash_navy</item>
    </style>
</resources>
"""


write("values/splash_colors.xml",
      f'<resources>\n    <color name="splash_navy">{NAVY}</color>\n</resources>\n')
background = """<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/splash_navy" />
</layer-list>
"""
write("drawable/launch_background.xml", background)
write("drawable-v21/launch_background.xml", background)
# Android 12+ always draws an icon: use an empty one
write("drawable/splash_empty.xml",
      '<shape xmlns:android="http://schemas.android.com/apk/res/android">\n'
      '    <solid android:color="#00000000" />\n</shape>\n')
extra = """
        <item name="android:windowSplashScreenBackground">@color/splash_navy</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_empty</item>"""
light = "@android:style/Theme.Light.NoTitleBar"
dark = "@android:style/Theme.Black.NoTitleBar"
write("values/styles.xml", styles(light))
write("values-night/styles.xml", styles(dark))
write("values-v31/styles.xml", styles(light, extra))
write("values-night-v31/styles.xml", styles(dark, extra))

# calligraphy font
pubspec = project / "pubspec.yaml"
text = pubspec.read_text(encoding="utf-8")
if "SplashNastaliq" not in text:
    font = project / "assets/fonts/SplashNastaliq.ttf"
    font.parent.mkdir(parents=True, exist_ok=True)
    urllib.request.urlretrieve(FONT_URL, font)
    lines = text.split("\n")
    i = next(n for n, line in enumerate(lines) if line.split("#")[0].rstrip() == "  fonts:")
    j = next(n for n in range(i + 1, len(lines)) if lines[n].lstrip().startswith("- family:"))
    pad = lines[j][: lines[j].index("-")]
    lines[j:j] = [f"{pad}- family: SplashNastaliq",
                  f"{pad}  fonts:",
                  f"{pad}    - asset: assets/fonts/SplashNastaliq.ttf"]
    pubspec.write_text("\n".join(lines), encoding="utf-8")
print("splash patched:", project)

# the name shown under the icon on the phone
manifest = project / "android/app/src/main/AndroidManifest.xml"
xml = manifest.read_text(encoding="utf-8")
xml, n = re.subn(r'(<application\b[^>]*?android:label=")[^"]*(")',
                 r"\g<1>قورئانی پیرۆز\g<2>", xml, count=1, flags=re.S)
if n != 1:
    raise SystemExit("android:label not found in AndroidManifest.xml")
manifest.write_text(xml, encoding="utf-8")
print("app name: قورئانی پیرۆز")
