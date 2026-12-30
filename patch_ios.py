#!/usr/bin/env python3
"""Patches the iOS project made by `flutter create --platforms=ios`
(run: python3 patch_ios.py app).  Safe to run twice.

What it does (the iOS counterpart of patch_android.py):
  1. Info.plist: microphone / speech / location texts, background audio, app name
  2. iOS 15 as the minimum version (Podfile, Xcode project, AppFrameworkInfo.plist)
  3. pubspec.yaml: lists assets/adhan_ios/
  4. adhan clips: every muezzin mp3 -> a 29-second mono .wav (iOS notification sounds
     may not be longer than 30 s and cannot be mp3) in assets/adhan_ios/
  5. app icon (optional): app_icon_1024.png -> every AppIcon size
"""
import array
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else 'app')
MIN_IOS = '15.0'


def warn(msg):
    print('::warning::' + msg)


# ---------------------------------------------------------------- 1. Info.plist
ip = root / 'ios/Runner/Info.plist'
with ip.open('rb') as f:
    pl = plistlib.load(f)

pl['CFBundleDisplayName'] = 'Quran Kurdish'
pl['NSMicrophoneUsageDescription'] = (
    'مایکرۆفۆن پێویستە بۆ ئەوەی مامۆستای هۆشمەند گوێی لە خوێندنەوەکەت بێت '
    'و هەڵەکانت ڕاست بکاتەوە.')
pl['NSSpeechRecognitionUsageDescription'] = (
    'ناسینەوەی دەنگ بۆ پشکنینی خوێندنەوەی قورئان بەکاردێت.')
pl['NSLocationWhenInUseUsageDescription'] = (
    'شوێنی تۆ پێویستە بۆ دیاریکردنی قیبلە و کاتەکانی نوێژ.')
# Quran audio keeps playing with the screen locked / app in the background
modes = set(pl.get('UIBackgroundModes', []))
modes.add('audio')
pl['UIBackgroundModes'] = sorted(modes)
# no export-compliance question at every upload
pl['ITSAppUsesNonExemptEncryption'] = False
with ip.open('wb') as f:
    plistlib.dump(pl, f)
print('Info.plist patched')

# ------------------------------------------------------- 2. minimum iOS version
pf = root / 'ios/Podfile'
if pf.exists():
    t = pf.read_text(encoding='utf-8')
    line = "platform :ios, '%s'" % MIN_IOS
    if re.search(r'^\s*#?\s*platform :ios.*$', t, re.M):
        t = re.sub(r'^\s*#?\s*platform :ios.*$', line, t, count=1, flags=re.M)
    else:
        t = line + '\n' + t
    # every pod must also be built for at least this version
    if 'IPHONEOS_DEPLOYMENT_TARGET' not in t and 'flutter_additional_ios_build_settings(target)' in t:
        t = t.replace(
            'flutter_additional_ios_build_settings(target)',
            'flutter_additional_ios_build_settings(target)\n'
            '    target.build_configurations.each do |config|\n'
            "      if config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'].to_f < %s\n"
            "        config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '%s'\n"
            '      end\n'
            '    end' % (MIN_IOS, MIN_IOS), 1)
    pf.write_text(t, encoding='utf-8')
    print('Podfile: iOS', MIN_IOS)
else:
    warn('ios/Podfile not found')

proj = root / 'ios/Runner.xcodeproj/project.pbxproj'
if proj.exists():
    t = proj.read_text(encoding='utf-8')
    t = re.sub(r'IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;',
               'IPHONEOS_DEPLOYMENT_TARGET = %s;' % MIN_IOS, t)
    proj.write_text(t, encoding='utf-8')
afi = root / 'ios/Flutter/AppFrameworkInfo.plist'
if afi.exists():
    t = afi.read_text(encoding='utf-8')
    t = re.sub(r'(<key>MinimumOSVersion</key>\s*<string>)[0-9.]+(</string>)',
               r'\g<1>%s\g<2>' % MIN_IOS, t)
    afi.write_text(t, encoding='utf-8')

# --------------------------------------------------------------- 3. pubspec.yaml
ps = root / 'pubspec.yaml'
t = ps.read_text(encoding='utf-8')
if 'assets/adhan_ios/' not in t:
    if '    - assets/audio/' in t:
        t = t.replace('    - assets/audio/',
                      '    - assets/audio/\n    - assets/adhan_ios/', 1)
    else:
        warn('could not add assets/adhan_ios/ to pubspec.yaml')
    ps.write_text(t, encoding='utf-8')
out_dir = root / 'assets/adhan_ios'
out_dir.mkdir(parents=True, exist_ok=True)
(out_dir / '.keep').write_text('', encoding='utf-8')

# ---------------------------------------------------------------- 4. adhan clips
SECS, FADE = 29, 3  # iOS plays a notification sound for 30 s at most


def make_clip(src_mp3: Path, dst: Path):
    tmp = Path(tempfile.mkdtemp()) / 'x.wav'
    subprocess.run(['afconvert', '-f', 'WAVE', '-d', 'LEI16@22050', '-c', '1',
                    str(src_mp3), str(tmp)], check=True)
    with wave.open(str(tmp), 'rb') as w:
        ch, sw, fr = w.getnchannels(), w.getsampwidth(), w.getframerate()
        total_in = w.getnframes()
        n = min(total_in, SECS * fr)
        data = w.readframes(n)
    if sw != 2:
        raise RuntimeError('unexpected sample width %d' % sw)
    a = array.array('h')
    a.frombytes(data)
    if sys.byteorder == 'big':
        a.byteswap()
    if total_in > n:  # cut: fade the end out so it does not click
        frames = len(a) // ch
        f = min(FADE * fr, frames)
        for i in range(frames - f, frames):
            g = (frames - i) / f
            for c in range(ch):
                a[i * ch + c] = int(a[i * ch + c] * g)
    if sys.byteorder == 'big':
        a.byteswap()
    with wave.open(str(dst), 'wb') as o:
        o.setnchannels(ch)
        o.setsampwidth(2)
        o.setframerate(fr)
        o.writeframes(a.tobytes())


sources = []
src_dir = os.environ.get('ADHAN_SRC')
for d in [Path(src_dir)] if src_dir else []:
    if d.is_dir():
        sources += sorted(d.glob('adhan*.mp3')) + sorted(d.glob('azan*.mp3'))
for cand in sorted(Path('.').glob('adhan*.mp3')) + sorted(Path('.').glob('azan*.mp3')):
    if cand.stem not in {s.stem for s in sources}:
        sources.append(cand)

if not shutil.which('afconvert'):
    warn('afconvert not found (this must run on macOS) - no adhan clips made')
elif not sources:
    warn('no adhan*.mp3 found - iOS adhan notifications will use the phone sound')
else:
    done = []
    for s in sources:
        try:
            make_clip(s, out_dir / (s.stem + '.wav'))
            done.append(s.stem)
        except Exception as e:  # one bad file must not stop the build
            warn('adhan clip failed for %s: %s' % (s.name, e))
    print('adhan clips made: %d (%s)' % (len(done), ', '.join(done)))
    # muezzins that the app lists but that have no file
    main_dart = root / 'lib/main.dart'
    if main_dart.exists():
        listed = re.findall(r"\['(adhan_[a-z0-9_]+)',", main_dart.read_text(encoding='utf-8'))
        missing = [m for m in listed if m not in done]
        if missing:
            warn('muezzins listed in the app but without an mp3: ' + ', '.join(missing))

# ------------------------------------------------------------------ 5. app icon
icon = Path('app_icon_1024.png')
iconset = root / 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
if icon.exists() and iconset.exists():
    try:
        import json
        from PIL import Image
        base = Image.open(icon).convert('RGBA')
        bg = Image.new('RGB', base.size, (255, 255, 255))  # the App Store wants no alpha
        bg.paste(base, mask=base.split()[3])
        cj = json.loads((iconset / 'Contents.json').read_text(encoding='utf-8'))
        n = 0
        for im in cj['images']:
            if 'filename' not in im:
                continue
            px = round(float(im['size'].split('x')[0]) * int(im['scale'].rstrip('x')))
            bg.resize((px, px), Image.LANCZOS).save(iconset / im['filename'])
            n += 1
        print('app icon: %d sizes written' % n)
    except Exception as e:
        warn('app icon not made: %s' % e)
else:
    warn('app_icon_1024.png not in the repository - the iOS app keeps the default Flutter icon')

# ---------------------------------------------- 6. opening screen: navy, not white
ls = root / 'ios/Runner/Base.lproj/LaunchScreen.storyboard'
if ls.exists():
    t = ls.read_text(encoding='utf-8')
    navy = ('<color key="backgroundColor" red="0.031" green="0.129" blue="0.310" '
            'alpha="1" colorSpace="custom" customColorSpace="sRGB"/>')
    t, n = re.subn(r'<color key="backgroundColor"[^>]*/>', navy, t)
    if n:
        ls.write_text(t, encoding='utf-8')
        print('opening screen: navy')
    else:
        warn('LaunchScreen background colour not found')
else:
    warn('LaunchScreen.storyboard not found')
