"""The frame-counter picture shared with Fabric's synthetic video (ES E7).

Fabric draws and reads the same layout in ``Sources/FabricCallMedia/Capture/FrameCounterCode.swift``: the
frame is split into 8 columns and 6 horizontal bands; bands 0 and 1 hold a 16-bit counter, most significant bit
first, row by row, as white (bit set) or black (bit clear) cells; bands 2 and 3 hold the complements; bands 4
and 5 are grey. Positions are fractions of the frame size, so a frame that the sender's bandwidth adaptation
scaled down still reads, and the complement bands reject a picture that is not a counter.
"""

COLUMNS = 8
BANDS = 6
CODED_BANDS = 4
CELLS = COLUMNS * CODED_BANDS
THRESHOLD = 128

WHITE = 235
BLACK = 16
GREY = 128


def cells(counter):
    """The 32 cell values of ``counter``: its bits from the most significant down, then their complements."""
    bits = [bool(counter & (1 << (15 - index))) for index in range(16)]
    return bits + [not bit for bit in bits]


def reading(values):
    """The counter the cells carry, or None when the complement bands disagree."""
    if len(values) != CELLS:
        return None
    bits, complement = values[:16], values[16:]
    if any(bit == other for bit, other in zip(bits, complement)):
        return None
    counter = 0
    for bit in bits:
        counter = (counter << 1) | int(bit)
    return counter


def band_of_row(y, height):
    return min(BANDS - 1, y * BANDS // height)


def column_span(column, width):
    return column * width // COLUMNS, (column + 1) * width // COLUMNS


def centre(index, width, height):
    column, band = index % COLUMNS, index // COLUMNS
    return (2 * column + 1) * width // (2 * COLUMNS), (2 * band + 1) * height // (2 * BANDS)


def luma_plane(counter, width, height, stride):
    """The Y plane bytes (``stride`` bytes per row) of a frame showing ``counter``."""
    values = cells(counter)
    padding = bytes(stride - width)
    grey_row = bytes([GREY]) * width + padding
    band_rows = []
    for band in range(CODED_BANDS):
        row = bytearray()
        for column in range(COLUMNS):
            start, end = column_span(column, width)
            row += bytes([WHITE if values[band * COLUMNS + column] else BLACK]) * (end - start)
        band_rows.append(bytes(row) + padding)
    rows = []
    for y in range(height):
        band = band_of_row(y, height)
        rows.append(band_rows[band] if band < CODED_BANDS else grey_row)
    return b"".join(rows)


def read_luma(data, width, height, stride):
    """The counter a Y plane shows (mean of a 3 x 3 patch at each cell centre), or None."""
    if width < 2 * COLUMNS or height < 2 * BANDS or stride < width:
        return None
    values = []
    for index in range(CELLS):
        x, y = centre(index, width, height)
        total = sum(data[(y + dy) * stride + x + dx] for dy in (-1, 0, 1) for dx in (-1, 0, 1))
        values.append(total // 9 > THRESHOLD)
    return reading(values)
