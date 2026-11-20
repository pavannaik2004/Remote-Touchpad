"""QR code rendering for the Home page's connect card."""

from __future__ import annotations

import qrcode
from PySide6.QtCore import Qt
from PySide6.QtGui import QImage, QPixmap


def qr_pixmap(text: str, size: int) -> QPixmap:
    """Render *text* as a black-on-white QR code, ``size`` × ``size`` pixels.

    Scaled with nearest-neighbour so the modules stay crisp.
    """
    qr = qrcode.QRCode(border=2, error_correction=qrcode.constants.ERROR_CORRECT_M)
    qr.add_data(text)
    qr.make(fit=True)
    img = qr.make_image(fill_color="black", back_color="white").get_image().convert("RGB")
    data = img.tobytes("raw", "RGB")
    qimg = QImage(data, img.width, img.height, img.width * 3, QImage.Format.Format_RGB888)
    # .copy() detaches from the Python bytes buffer before it is freed.
    pm = QPixmap.fromImage(qimg.copy())
    return pm.scaled(size, size, Qt.AspectRatioMode.IgnoreAspectRatio,
                     Qt.TransformationMode.FastTransformation)
