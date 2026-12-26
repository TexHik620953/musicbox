"""Regenerate platform icons from assets/musicbox.png with Python and Pillow."""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter


app = Path(__file__).resolve().parents[1]
res = app / 'android/app/src/main/res'
logo = Image.open(app / 'assets/musicbox.png').convert('RGBA')
sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]


def scaled(size):
    icon = logo.resize((size, size), Image.Resampling.LANCZOS)
    if size <= 48:
        icon = icon.filter(ImageFilter.UnsharpMask(radius=0.8, percent=75))
    return icon


def save(image, path):
    path.parent.mkdir(exist_ok=True, parents=True)
    image.save(path, optimize=True)


scaled(256).save(
    app / 'windows/runner/resources/app_icon.ico',
    sizes=[(n, n) for n in sizes],
    append_images=[scaled(n) for n in sizes[:-1]],
)

# Android uses a 108 dp canvas. Keep the mark inside the central 66 dp
# safe circle so launcher masks and parallax never clip the music box.
foreground = Image.new('RGBA', (432, 432))
foreground.alpha_composite(scaled(240), (96, 96))
save(foreground, res / 'drawable-xxxhdpi/musicbox_foreground.png')


def tile(round_icon):
    canvas = Image.new('RGBA', (768, 768), '#201632')
    alpha = Image.new('L', canvas.size)
    ImageDraw.Draw(alpha).rounded_rectangle((0, 0, 767, 767),
                                           384 if round_icon else 176, fill=255)
    canvas.putalpha(alpha)
    side = 624 if round_icon else 672
    canvas.alpha_composite(scaled(side), ((768 - side) // 2,) * 2)
    return canvas


for rounded in (False, True):
    base = tile(rounded)
    name = 'ic_launcher_round.png' if rounded else 'ic_launcher.png'
    for density, size in [('mdpi', 48), ('hdpi', 72), ('xhdpi', 96),
                          ('xxhdpi', 144), ('xxxhdpi', 192)]:
        save(base.resize((size, size), Image.Resampling.LANCZOS),
             res / f'mipmap-{density}' / name)
