"""Reusable Pillow 13.0.0 + Office/fpdf2 compatibility smoke probe for WASI engine.

Exercises:
  1. Built-in PIL._imaging and pure-Python PIL version parity (13.0.0)
  2. RGBA + PNG in-memory round-trip (BytesIO)
  3. JPEG in-memory round-trip + EXIF orientation transpose (80x40 -> 40x80)
  4. Crop & LANCZOS resize
  5. All 7 upstream-fixed + 2 newly adapted Arrow PyCapsule C methods
  6. PNG & JPEG embedding/reopening in python-docx, python-pptx, openpyxl, fpdf2 + pypdf
"""
import sys

if "/packages" not in sys.path:
    sys.path.insert(0, "/packages")

from io import BytesIO
from zipfile import ZipFile
import PIL
from PIL import Image, ImageOps, _imaging as core
from docx import Document
from pptx import Presentation
from openpyxl import Workbook, load_workbook
from openpyxl.drawing.image import Image as SheetImage
from fpdf import FPDF
from pypdf import PdfReader

# 1. Exact built-in and Python package version match
assert PIL.__version__ == "13.0.0", f"PIL.__version__={PIL.__version__}"
assert core.PILLOW_VERSION == "13.0.0", f"core.PILLOW_VERSION={core.PILLOW_VERSION}"
print("PASS: version match 13.0.0")

# 2. RGBA + PNG in-memory round-trip
rgba = Image.new("RGBA", (80, 40), (20, 115, 80, 180))
rgba.putpixel((0, 0), (255, 0, 0, 255))
png_buf = BytesIO()
rgba.save(png_buf, format="PNG")
png_bytes = png_buf.getvalue()
assert png_bytes.startswith(b"\x89PNG\r\n\x1a\n")
rgba_re = Image.open(BytesIO(png_bytes))
assert rgba_re.mode == "RGBA" and rgba_re.size == (80, 40)
assert rgba_re.getpixel((0, 0)) == (255, 0, 0, 255)
assert rgba_re.getpixel((10, 10)) == (20, 115, 80, 180)
print("PASS: RGBA + PNG in-memory round-trip")

# 3. JPEG in-memory round-trip + EXIF orientation transpose
rgb = Image.new("RGB", (80, 40), (20, 115, 80))
for x in range(10):
    for y in range(10):
        rgb.putpixel((x, y), (240, 20, 20))
exif = Image.Exif()
exif[274] = 6  # Orientation: Rotate 90 CW (top-left moves to top-right)
jpg_buf = BytesIO()
rgb.save(jpg_buf, format="JPEG", quality=92, exif=exif.tobytes())
jpg_bytes = jpg_buf.getvalue()
assert jpg_bytes.startswith(b"\xff\xd8\xff")
jpg_re = Image.open(BytesIO(jpg_bytes))
assert jpg_re.mode == "RGB" and jpg_re.size == (80, 40)
assert jpg_re.getexif().get(274) == 6
transposed = ImageOps.exif_transpose(jpg_re)
assert transposed.size == (40, 80), f"expected (40, 80), got {transposed.size}"
tr_px = transposed.getpixel((35, 5))
assert tr_px[0] > 180 and tr_px[1] < 80, f"unexpected rotated pixel {tr_px}"
print("PASS: JPEG + EXIF orientation transpose (80x40 -> 40x80)")

# 4. Crop & resize
cropped = rgba.crop((10, 5, 50, 25))
assert cropped.size == (40, 20)
resized = cropped.resize((20, 10), Image.Resampling.LANCZOS)
assert resized.size == (20, 10)
print("PASS: crop & LANCZOS resize")

# 5. Exercise all 7 previously adapted C methods + 2 newly adapted Arrow PyCapsule methods
c_im = core.new("RGBA", (16, 16))
assert isinstance(c_im.isblock(), int)
bands = c_im.split()
assert len(bands) == 4
assert bands[3].getextrema() == (0, 0)
assert len(bands[3].getprojection()) == 2
assert c_im.chop_invert().size == (16, 16)
p_im = core.new("P", (4, 4))
assert p_im.getpalettemode() == "RGB"
enc = core.zip_encoder("RGBA", "RGBA", 6)
enc.setimage(c_im, (0, 0, 16, 16))
fd_buf = BytesIO()
enc.setfd(fd_buf)
err_n, err_c = enc.encode_to_pyfd()
assert isinstance(err_n, int) and isinstance(err_c, int)
assert type(c_im.__arrow_c_schema__()).__name__ == "PyCapsule"
assert type(c_im.__arrow_c_array__()).__name__ == "PyCapsule"
print("PASS: all adapted C methods (7 upstream-fixed + 2 Arrow PyCapsule)")

# 6. Pinned fpdf2, python-docx, python-pptx, openpyxl PNG & JPEG embedding and reopening
for fmt, raw_bytes in (("png", png_bytes), ("jpeg", jpg_bytes)):
    docx_buf = BytesIO()
    doc = Document()
    doc.add_picture(BytesIO(raw_bytes))
    doc.save(docx_buf)
    docx_buf.seek(0)
    assert len(Document(docx_buf).inline_shapes) == 1
    docx_buf.seek(0)
    with ZipFile(docx_buf) as z:
        entry, = [k for k in z.namelist() if k.startswith("word/media/")]
        assert Image.open(BytesIO(z.read(entry))).size == (80, 40)

    pptx_buf = BytesIO()
    prs = Presentation()
    prs.slides.add_slide(prs.slide_layouts[6]).shapes.add_picture(BytesIO(raw_bytes), 0, 0)
    prs.save(pptx_buf)
    pptx_buf.seek(0)
    assert Presentation(pptx_buf).slides[0].shapes[0].image.size == (80, 40)
    pptx_buf.seek(0)
    with ZipFile(pptx_buf) as z:
        entry, = [k for k in z.namelist() if k.startswith("ppt/media/")]
        assert Image.open(BytesIO(z.read(entry))).size == (80, 40)

    xlsx_buf = BytesIO()
    wb = Workbook()
    wb.active.add_image(SheetImage(BytesIO(raw_bytes)), "B2")
    wb.save(xlsx_buf)
    xlsx_buf.seek(0)
    assert load_workbook(xlsx_buf).active["B2"].value is None
    xlsx_buf.seek(0)
    with ZipFile(xlsx_buf) as z:
        entry, = [k for k in z.namelist() if k.startswith("xl/media/")]
        assert Image.open(BytesIO(z.read(entry))).size == (80, 40)

    pdf = FPDF()
    pdf.add_page()
    pdf.image(BytesIO(raw_bytes), x=20, y=20, w=30)
    pdf_bytes = bytes(pdf.output())
    image, = PdfReader(BytesIO(pdf_bytes)).pages[0].images
    assert image.image.size == (80, 40)
    print(f"PASS: {fmt} embedded and reopened in docx, pptx, xlsx, and fpdf2")

print("ALL_PILLOW13_COMPAT_SMOKE_OK")
