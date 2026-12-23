# Images

`Zaniah::Image` accepts PNG, GIF, and JPEG data. Paths are read as
bytes, then the format is selected from its signature; use `from_bytes` when
the application already has the encoded data:

```ruby
image = Zaniah::Image.from_bytes(File.binread("photo.jpg"))
explicit = Zaniah::Image.from_bytes(bytes, format: :jpeg)
```

An image fills its bounds, which stretches it when the proportions differ. `fit`
keeps them:

```ruby
Zaniah::Image.new("photo.jpg").fit(:cover).w(240).h(160).rounded(12)
Zaniah::Image.new("logo.png").fit(:contain).w(120)
```

`:cover` crops what does not fit, and `:contain` shows the whole image. With only
a width or only a height, both derive the other from the image. `rounded` clips the
corners. Rounded images, and fitted ones up to 65,536 device pixels, are averaged down
smoothly; larger fitted ones draw the nearest pixel. A new size of a rounded image
costs time in proportion to its area, so avoid it on large images that change size
every frame. Above one megapixel, corners stay square.

PNG decoding covers every standard color type and bit depth, including indexed
color, `tRNS` transparency, and Adam7 interlacing. 16-bit samples are scaled to
8 bits. Color-management chunks such as `gAMA` and `iCCP` are ignored.

JPEG decoding is pure Ruby and returns RGBA pixels. It supports 8-bit baseline,
extended sequential, and progressive files, in one or several scans, with
grayscale, RGB (Adobe transform 0), and YCbCr color, including JFIF frame
dimensions, Exif orientation 1–8, and 4:4:4, 4:2:2, and 4:2:0 sampling.
Arithmetic-coded, lossless, 12-bit, and CMYK JPEGs are not supported;
unsupported coding processes raise `Zaniah::JPEG::Error` instead of producing
an incomplete image. Files with more than 100 scans are rejected.

GIF frames are composited with their transparency and disposal methods, so every
`GIF::Frame` holds a complete RGBA canvas. All frames of one file together may hold
at most 16 times `max_pixels`.

`PNG.decode`, `JPEG.decode`, and `GIF.decode` limit images to 16,777,216 pixels by
default and accept a different positive `max_pixels` limit explicitly.
