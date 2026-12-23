"""Makes every CryptKeep icon size from icon/source-icon.png.

    python icon/make_icons.py        (from the repo root; needs Pillow, numpy)

The shapes follow app_related/tauri2/app_icon_guidelines.txt: full square for
Windows, iOS and the web, Apple's rounded shape with a shadow for the Mac, and
an adaptive picture with room round the lock for Android.
"""
import glob
import json
import os

import numpy as np
from PIL import Image, ImageFilter

SRC = Image.open('icon/source-icon.png').convert('RGB')


def square(size):
    return SRC.resize((size, size), Image.LANCZOS)


# Windows: the exe's icon, and the picture `dart run msix:create` cuts the
# tiles from.
SRC.convert('RGBA').save('windows/runner/resources/app_icon.ico',
                         sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
SRC.convert('RGBA').save('windows/runner/resources/app_icon_white.png')

# iOS: every file keeps its size. No transparency allowed.
for f in glob.glob('ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png'):
    square(Image.open(f).width).save(f)

# Mac: 820 body on 1024, superellipse, soft shadow.
y, x = np.mgrid[0:4096, 0:4096]
inside = (np.abs((x - 2047.5) / 1640) ** 5 + np.abs((y - 2047.5) / 1640) ** 5) <= 1
mask = Image.fromarray((inside * 255).astype('uint8')).resize((1024, 1024), Image.LANCZOS)
body = Image.new('RGBA', (1024, 1024))
body.paste(square(820), (102, 102))
body.putalpha(mask)
shadow = Image.new('RGBA', (1024, 1024))
shade = Image.new('L', (1024, 1024))
shade.paste(mask, (0, 10))
shadow.putalpha(shade.filter(ImageFilter.GaussianBlur(13)).point(lambda v: int(v * .34)))
mac = Image.alpha_composite(shadow, body)
for f in glob.glob('macos/Runner/Assets.xcassets/AppIcon.appiconset/*.png'):
    s = Image.open(f).width
    mac.resize((s, s), Image.LANCZOS).save(f)

# Android: launchers show the middle two thirds of the foreground, so the
# background is carried on round the picture until the whole lock fits.
PAD = 338
a = np.pad(np.asarray(SRC), ((PAD, PAD), (PAD, PAD), (0, 0)), mode='edge')
wide = Image.fromarray(a)
soft = wide.filter(ImageFilter.GaussianBlur(24))
soft.paste(SRC, (PAD, PAD))
for name, s in {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}.items():
    d = f'android/app/src/main/res/mipmap-{name}'
    square(s).save(f'{d}/ic_launcher.png')
    n = s * 108 // 48
    soft.resize((n, n), Image.LANCZOS).save(f'{d}/ic_launcher_foreground.png')

# Inside the app: the purchase pages.
square(320).save('assets/icon.png')

# Web app and browser extension.
square(32).save('web/favicon.png')
for s in (192, 512):
    square(s).save(f'web/icons/Icon-{s}.png')
    soft.resize((s, s), Image.LANCZOS).save(f'web/icons/Icon-maskable-{s}.png')
for s in (48, 192, 512):
    square(s).save(f'browser-extension/icons/icon{s}.png')
print('done')
