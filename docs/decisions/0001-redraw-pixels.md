# 0001: Redraw pixels instead of editing metadata out

Date: 2026-10-08
Status: accepted

## Context

The goal is that a cleaned image contains nothing but the picture. Metadata
lives in many places, and new places keep appearing:

- JPEG: APP0 to APP15 segments (JFIF, EXIF, XMP and extended XMP, ICC, MPF,
  Photoshop/IPTC, FlashPix, vendor blocks), comments, data after EOI,
  thumbnails inside EXIF, secondary images indexed by MPF.
- PNG: `tEXt`, `zTXt`, `iTXt`, `tIME`, `pHYs`, `eXIf`, Apple's `iDOT`, C2PA,
  private chunks, data after `IEND`.
- HEIC: EXIF and XMP items, thumbnails, depth and gain-map auxiliary images,
  item properties, Live Photo and burst identifiers, grid tiles.

Editing a file and removing the metadata we know about leaves whatever we do
not know about.

## Decision

Decode the primary image, draw its pixels into a new, empty bitmap and encode
that bitmap into a new file. Nothing from the source container is copied; only
pixel values cross over.

Two pieces of information are needed to show the pixels correctly and are
handled explicitly:

- Orientation is applied to the pixels while drawing, then dropped.
- Colour: the source profile is replaced by a standard one with the same gamut
  (Display P3, sRGB or gray), so custom profiles naming a device or an editing
  app do not survive, but colours stay correct.

ImageIO adds a little metadata of its own when encoding (JPEG: JFIF, an EXIF
block with the image size, an empty Photoshop/IPTC block; PNG: an `eXIf`
chunk). The JPEG and PNG output is therefore filtered through an allowlist of
segments and chunks that only describe pixels and colour. ImageIO's HEIC output
contains only structural boxes and the colour profile; a test pins that down.

## Consequences

- JPEG and HEIC go through a second lossy encode (quality 0.95). Lossless JPEG
  stripping was rejected because it cannot apply orientation and would have to
  trust its own parser to find every metadata location.
- HDR gain maps and other auxiliary images are lost by design.
- PNG keeps 16-bit depth and alpha; JPEG and HEIC are written at 8 bits.
