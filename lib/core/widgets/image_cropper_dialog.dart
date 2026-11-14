import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../theme/app_colors.dart';

/// Interactive cross-platform (Android, iOS Web/Safari, Desktop) image cropper
/// dialog that lets the user freely drag the top, bottom, left, right edges or
/// any of the 4 corners, rotate 90°, choose optional aspect ratio presets, or
/// use the original image without cropping.
///
/// Uses Flutter's native OS/GPU codec (`ui.instantiateImageCodec` + `Canvas.drawImageRect`)
/// so HEIC, WebP, PNG, and EXIF-rotated camera JPEGs are cropped and resized
/// in milliseconds without failing or blocking after the dialog closes.
class ImageCropperDialog extends StatefulWidget {
  final Uint8List imageBytes;
  final double? initialAspectRatio;
  final int maxOutputDimension;
  final int jpegQuality;

  const ImageCropperDialog({
    super.key,
    required this.imageBytes,
    this.initialAspectRatio,
    this.maxOutputDimension = 1080,
    this.jpegQuality = 82,
  });

  /// Opens the interactive cropper dialog and returns:
  /// - Cropped & compressed [Uint8List] (JPEG) when confirmed
  /// - `null` when cancelled
  static Future<Uint8List?> show(
    BuildContext context, {
    required Uint8List imageBytes,
    double? initialAspectRatio,
    int maxOutputDimension = 1080,
    int jpegQuality = 82,
  }) {
    return showDialog<Uint8List>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.92),
      useSafeArea: false,
      builder: (_) => ImageCropperDialog(
        imageBytes: imageBytes,
        initialAspectRatio: initialAspectRatio,
        maxOutputDimension: maxOutputDimension,
        jpegQuality: jpegQuality,
      ),
    );
  }

  @override
  State<ImageCropperDialog> createState() => _ImageCropperDialogState();
}

enum _DragHandle {
  none,
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
}

class _ImageCropperDialogState extends State<ImageCropperDialog> {
  ui.Image? _decodedUiImage;
  bool _loading = true;
  bool _processing = false;

  /// Quarter turns (0, 1, 2, 3) applied via the "Döndür" button.
  int _quarterTurns = 0;

  /// Normalized crop rect in `[0.0 .. 1.0]` rotated image coordinates.
  Rect _cropNorm = const Rect.fromLTWH(0.05, 0.05, 0.90, 0.90);

  /// `null` means free-form (user can drag left, right, top, bottom independently).
  double? _aspectRatio;

  _DragHandle _activeHandle = _DragHandle.none;
  Offset? _lastFocalPoint;

  @override
  void initState() {
    super.initState();
    _aspectRatio = widget.initialAspectRatio;
    _decodeForPreview(widget.imageBytes);
  }

  @override
  void dispose() {
    _decodedUiImage?.dispose();
    super.dispose();
  }

  double get _effectiveImgWidth {
    final u = _decodedUiImage;
    if (u == null) return 1;
    return (_quarterTurns.isOdd ? u.height : u.width).toDouble();
  }

  double get _effectiveImgHeight {
    final u = _decodedUiImage;
    if (u == null) return 1;
    return (_quarterTurns.isOdd ? u.width : u.height).toDouble();
  }

  Future<void> _decodeForPreview(Uint8List bytes) async {
    setState(() => _loading = true);
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) return;
      setState(() {
        _decodedUiImage = frame.image;
        _loading = false;
        _resetCropRect();
      });
    } catch (e) {
      debugPrint('ImageCropperDialog decode error: $e');
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _resetCropRect() {
    if (_aspectRatio == null || _decodedUiImage == null) {
      _cropNorm = const Rect.fromLTWH(0.05, 0.05, 0.90, 0.90);
      return;
    }
    _applyAspectRatio(_aspectRatio!);
  }

  void _applyAspectRatio(double ratio) {
    final imgW = _effectiveImgWidth;
    final imgH = _effectiveImgHeight;
    final normRatio = ratio * (imgH / imgW);
    double w = 0.86;
    double h = w / normRatio;
    if (h > 0.86) {
      h = 0.86;
      w = h * normRatio;
    }
    w = w.clamp(0.15, 0.96);
    h = h.clamp(0.15, 0.96);
    final left = (1.0 - w) / 2;
    final top = (1.0 - h) / 2;
    setState(() {
      _aspectRatio = ratio;
      _cropNorm = Rect.fromLTWH(left, top, w, h);
    });
  }

  void _rotate90() {
    if (_processing || _decodedUiImage == null) return;
    setState(() {
      _quarterTurns = (_quarterTurns + 1) % 4;
      _resetCropRect();
    });
  }

  /// Renders the normalized [normRect] from [_decodedUiImage] (applying
  /// [_quarterTurns] rotation and scaling down to [widget.maxOutputDimension])
  /// on the GPU, then encodes the resulting small bitmap to JPEG.
  Future<Uint8List> _renderCroppedBytes(Rect normRect) async {
    final srcImg = _decodedUiImage;
    if (srcImg == null) return widget.imageBytes;

    final rotW = _effectiveImgWidth;
    final rotH = _effectiveImgHeight;

    final cropX = (normRect.left * rotW).clamp(0.0, rotW - 1.0);
    final cropY = (normRect.top * rotH).clamp(0.0, rotH - 1.0);
    final cropW = (normRect.width * rotW).clamp(1.0, rotW - cropX);
    final cropH = (normRect.height * rotH).clamp(1.0, rotH - cropY);

    // Scale output so neither width nor height exceeds maxOutputDimension
    final maxDim = widget.maxOutputDimension.toDouble();
    double scale = 1.0;
    if (cropW > maxDim || cropH > maxDim) {
      scale = math.min(maxDim / cropW, maxDim / cropH);
    }
    final outW = math.max(1, (cropW * scale).round());
    final outH = math.max(1, (cropH * scale).round());

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // Fill white background in case of transparent PNG converted to JPEG
    canvas.drawRect(
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      Paint()..color = const Color(0xFFFFFFFF),
    );

    canvas.save();
    canvas.scale(outW / cropW, outH / cropH);
    canvas.translate(-cropX, -cropY);

    // Apply rotation around the rotated image space
    switch (_quarterTurns) {
      case 1:
        canvas.translate(rotW, 0);
        canvas.rotate(math.pi / 2);
        break;
      case 2:
        canvas.translate(rotW, rotH);
        canvas.rotate(math.pi);
        break;
      case 3:
        canvas.translate(0, rotH);
        canvas.rotate(3 * math.pi / 2);
        break;
      default:
        break;
    }

    final paint = Paint()..filterQuality = FilterQuality.medium;
    canvas.drawImage(srcImg, Offset.zero, paint);
    canvas.restore();

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(outW, outH);
    picture.dispose();
    final byteData =
        await rendered.toByteData(format: ui.ImageByteFormat.rawRgba);
    rendered.dispose();

    if (byteData == null) return widget.imageBytes;
    final rgbaBytes = byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );

    return compute(
      _encodeRgbaToJpg,
      _EncodeRgbaArgs(
        rgbaBytes: rgbaBytes,
        width: outW,
        height: outH,
        quality: widget.jpegQuality,
      ),
    );
  }

  static Uint8List _encodeRgbaToJpg(_EncodeRgbaArgs args) {
    final image = img.Image.fromBytes(
      width: args.width,
      height: args.height,
      bytes: args.rgbaBytes.buffer,
      bytesOffset: args.rgbaBytes.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    return Uint8List.fromList(img.encodeJpg(image, quality: args.quality));
  }

  Future<void> _confirmCrop({bool fullImage = false}) async {
    if (_processing) return;
    setState(() => _processing = true);
    try {
      final targetRect =
          fullImage ? const Rect.fromLTWH(0, 0, 1, 1) : _cropNorm;
      final outBytes = await _renderCroppedBytes(targetRect);
      if (mounted) {
        Navigator.of(context).pop(outBytes);
      }
    } catch (e) {
      debugPrint('Crop failed, returning original: $e');
      if (mounted) {
        Navigator.of(context).pop(widget.imageBytes);
      }
    }
  }

  Rect _imageDisplayRect(Size viewportSize) {
    if (_decodedUiImage == null) return Offset.zero & viewportSize;
    final imgW = _effectiveImgWidth;
    final imgH = _effectiveImgHeight;
    const pad = 24.0;
    final availW = math.max(100.0, viewportSize.width - pad * 2);
    final availH = math.max(100.0, viewportSize.height - pad * 2);
    final scale = math.min(availW / imgW, availH / imgH);
    final dispW = imgW * scale;
    final dispH = imgH * scale;
    final left = (viewportSize.width - dispW) / 2;
    final top = (viewportSize.height - dispH) / 2;
    return Rect.fromLTWH(left, top, dispW, dispH);
  }

  _DragHandle _hitTestHandle(Offset localPos, Rect cropScreenRect) {
    const hitRadius = 28.0;

    // 1. Corners first
    if ((localPos - cropScreenRect.topLeft).distance <= hitRadius) {
      return _DragHandle.topLeft;
    }
    if ((localPos - cropScreenRect.topRight).distance <= hitRadius) {
      return _DragHandle.topRight;
    }
    if ((localPos - cropScreenRect.bottomLeft).distance <= hitRadius) {
      return _DragHandle.bottomLeft;
    }
    if ((localPos - cropScreenRect.bottomRight).distance <= hitRadius) {
      return _DragHandle.bottomRight;
    }

    // 2. Edges (top, bottom, left, right)
    if ((localPos.dy - cropScreenRect.top).abs() <= hitRadius &&
        localPos.dx >= cropScreenRect.left &&
        localPos.dx <= cropScreenRect.right) {
      return _DragHandle.top;
    }
    if ((localPos.dy - cropScreenRect.bottom).abs() <= hitRadius &&
        localPos.dx >= cropScreenRect.left &&
        localPos.dx <= cropScreenRect.right) {
      return _DragHandle.bottom;
    }
    if ((localPos.dx - cropScreenRect.left).abs() <= hitRadius &&
        localPos.dy >= cropScreenRect.top &&
        localPos.dy <= cropScreenRect.bottom) {
      return _DragHandle.left;
    }
    if ((localPos.dx - cropScreenRect.right).abs() <= hitRadius &&
        localPos.dy >= cropScreenRect.top &&
        localPos.dy <= cropScreenRect.bottom) {
      return _DragHandle.right;
    }

    // 3. Inside box -> move
    if (cropScreenRect.contains(localPos)) {
      return _DragHandle.move;
    }

    return _DragHandle.none;
  }

  void _onPanUpdate(Offset delta, Rect imgRect) {
    if (_activeHandle == _DragHandle.none ||
        imgRect.width <= 0 ||
        imgRect.height <= 0) {
      return;
    }

    final dx = delta.dx / imgRect.width;
    final dy = delta.dy / imgRect.height;
    const minSize = 0.08;

    double l = _cropNorm.left;
    double t = _cropNorm.top;
    double r = _cropNorm.right;
    double b = _cropNorm.bottom;

    if (_activeHandle == _DragHandle.move) {
      final w = r - l;
      final h = b - t;
      l = (l + dx).clamp(0.0, 1.0 - w);
      t = (t + dy).clamp(0.0, 1.0 - h);
      r = l + w;
      b = t + h;
      setState(() => _cropNorm = Rect.fromLTRB(l, t, r, b));
      return;
    }

    switch (_activeHandle) {
      case _DragHandle.left:
        l = (l + dx).clamp(0.0, r - minSize);
        break;
      case _DragHandle.right:
        r = (r + dx).clamp(l + minSize, 1.0);
        break;
      case _DragHandle.top:
        t = (t + dy).clamp(0.0, b - minSize);
        break;
      case _DragHandle.bottom:
        b = (b + dy).clamp(t + minSize, 1.0);
        break;
      case _DragHandle.topLeft:
        l = (l + dx).clamp(0.0, r - minSize);
        t = (t + dy).clamp(0.0, b - minSize);
        break;
      case _DragHandle.topRight:
        r = (r + dx).clamp(l + minSize, 1.0);
        t = (t + dy).clamp(0.0, b - minSize);
        break;
      case _DragHandle.bottomLeft:
        l = (l + dx).clamp(0.0, r - minSize);
        b = (b + dy).clamp(t + minSize, 1.0);
        break;
      case _DragHandle.bottomRight:
        r = (r + dx).clamp(l + minSize, 1.0);
        b = (b + dy).clamp(t + minSize, 1.0);
        break;
      case _DragHandle.none:
      case _DragHandle.move:
        break;
    }

    if (_aspectRatio != null && _decodedUiImage != null) {
      final imgW = _effectiveImgWidth;
      final imgH = _effectiveImgHeight;
      final normRatio = _aspectRatio! * (imgH / imgW);
      if (_activeHandle == _DragHandle.top ||
          _activeHandle == _DragHandle.bottom) {
        double h = (b - t).clamp(minSize, 1.0);
        double w = h * normRatio;
        if (w > 1.0) {
          w = 1.0;
          h = (w / normRatio).clamp(minSize, 1.0);
        } else if (w < minSize) {
          w = minSize;
          h = (w / normRatio).clamp(minSize, 1.0);
        }
        final cx = (l + r) / 2;
        l = (cx - w / 2).clamp(0.0, 1.0 - w);
        r = l + w;
        if (_activeHandle == _DragHandle.top) {
          t = (b - h).clamp(0.0, 1.0 - h);
          b = t + h;
        } else {
          b = (t + h).clamp(h, 1.0);
          t = b - h;
        }
      } else {
        double w = (r - l).clamp(minSize, 1.0);
        double h = w / normRatio;
        if (h > 1.0) {
          h = 1.0;
          w = (h * normRatio).clamp(minSize, 1.0);
        } else if (h < minSize) {
          h = minSize;
          w = (h * normRatio).clamp(minSize, 1.0);
        }
        if (_activeHandle == _DragHandle.left ||
            _activeHandle == _DragHandle.topLeft ||
            _activeHandle == _DragHandle.bottomLeft) {
          l = (r - w).clamp(0.0, 1.0 - w);
          r = l + w;
        } else {
          r = (l + w).clamp(w, 1.0);
          l = r - w;
        }
        if (_activeHandle == _DragHandle.topLeft ||
            _activeHandle == _DragHandle.topRight) {
          t = (b - h).clamp(0.0, 1.0 - h);
          b = t + h;
        } else {
          b = (t + h).clamp(h, 1.0);
          t = b - h;
        }
      }
    }

    setState(() {
      _cropNorm = Rect.fromLTRB(l, t, r, b);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12121A),
        foregroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white),
          tooltip: 'İptal',
          onPressed: _processing ? null : () => Navigator.of(context).pop(null),
        ),
        title: const Text(
          'Fotoğrafı Düzenle / Kırp',
          style: TextStyle(
              color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        actions: [
          TextButton.icon(
            onPressed:
                _processing ? null : () => _confirmCrop(fullImage: true),
            icon: const Icon(Icons.fullscreen,
                size: 18, color: AppColors.sargeGold),
            label: const Text(
              'Kırpmadan Kullan',
              style: TextStyle(
                  color: AppColors.sargeGold,
                  fontSize: 12,
                  fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.sargeGold))
          : Column(
              children: [
                Container(
                  width: double.infinity,
                  color: const Color(0xFF161621),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: const Text(
                    'Kenarlardan (sağ, sol, üst, alt) veya köşelerden sürükleyerek istediğiniz gibi kırpabilirsiniz.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final viewport =
                          Size(constraints.maxWidth, constraints.maxHeight);
                      final imgRect = _imageDisplayRect(viewport);
                      final cropScreenRect = Rect.fromLTWH(
                        imgRect.left + _cropNorm.left * imgRect.width,
                        imgRect.top + _cropNorm.top * imgRect.height,
                        _cropNorm.width * imgRect.width,
                        _cropNorm.height * imgRect.height,
                      );

                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (details) {
                          _activeHandle = _hitTestHandle(
                              details.localPosition, cropScreenRect);
                          _lastFocalPoint = details.localPosition;
                        },
                        onPanUpdate: (details) {
                          if (_lastFocalPoint == null) return;
                          final delta =
                              details.localPosition - _lastFocalPoint!;
                          _lastFocalPoint = details.localPosition;
                          _onPanUpdate(delta, imgRect);
                        },
                        onPanEnd: (_) {
                          _activeHandle = _DragHandle.none;
                          _lastFocalPoint = null;
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Positioned.fromRect(
                              rect: imgRect,
                              child: RotatedBox(
                                quarterTurns: _quarterTurns,
                                child: RawImage(
                                  image: _decodedUiImage,
                                  fit: BoxFit.fill,
                                ),
                              ),
                            ),
                            CustomPaint(
                              size: viewport,
                              painter: _CropOverlayPainter(
                                imageRect: imgRect,
                                cropRect: cropScreenRect,
                              ),
                            ),
                            if (_processing)
                              Container(
                                color: Colors.black54,
                                child: const Center(
                                  child: CircularProgressIndicator(
                                      color: AppColors.sargeGold),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                Container(
                  color: const Color(0xFF12121A),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _RatioChip(
                                label: 'Serbest',
                                icon: Icons.crop_free,
                                selected: _aspectRatio == null,
                                onTap: () =>
                                    setState(() => _aspectRatio = null),
                              ),
                              const SizedBox(width: 8),
                              _RatioChip(
                                label: '1:1 Kare',
                                icon: Icons.crop_square,
                                selected: _aspectRatio == 1.0,
                                onTap: () => _applyAspectRatio(1.0),
                              ),
                              const SizedBox(width: 8),
                              _RatioChip(
                                label: '4:3',
                                icon: Icons.crop_landscape,
                                selected: _aspectRatio == 4 / 3,
                                onTap: () => _applyAspectRatio(4 / 3),
                              ),
                              const SizedBox(width: 8),
                              _RatioChip(
                                label: '16:9',
                                icon: Icons.crop_16_9,
                                selected: _aspectRatio == 16 / 9,
                                onTap: () => _applyAspectRatio(16 / 9),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton.icon(
                                onPressed: _processing ? null : _rotate90,
                                icon: const Icon(Icons.rotate_right,
                                    size: 16, color: Colors.white),
                                label: const Text('Döndür',
                                    style: TextStyle(
                                        color: Colors.white, fontSize: 12)),
                                style: OutlinedButton.styleFrom(
                                  side: const BorderSide(color: Colors.white24),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton.icon(
                                onPressed: _processing
                                    ? null
                                    : () => setState(() {
                                          _aspectRatio = null;
                                          _quarterTurns = 0;
                                          _cropNorm = const Rect.fromLTWH(
                                              0.05, 0.05, 0.90, 0.90);
                                        }),
                                icon: const Icon(Icons.refresh,
                                    size: 16, color: Colors.white70),
                                label: const Text('Sıfırla',
                                    style: TextStyle(
                                        color: Colors.white70, fontSize: 12)),
                                style: OutlinedButton.styleFrom(
                                  side: const BorderSide(color: Colors.white24),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          height: 46,
                          child: ElevatedButton.icon(
                            onPressed: _processing
                                ? null
                                : () => _confirmCrop(fullImage: false),
                            icon: const Icon(Icons.check, size: 20),
                            label: const Text(
                              'Kırp ve Kullan',
                              style: TextStyle(
                                  fontWeight: FontWeight.w700, fontSize: 15),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.sargeGold,
                              foregroundColor: Colors.black,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _RatioChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _RatioChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.sargeGold.withValues(alpha: 0.2)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? AppColors.sargeGold : Colors.white24,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 15,
                color: selected ? AppColors.sargeGold : Colors.white70),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: selected ? AppColors.sargeGold : Colors.white70,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final Rect imageRect;
  final Rect cropRect;

  _CropOverlayPainter({
    required this.imageRect,
    required this.cropRect,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final maskPaint = Paint()..color = Colors.black.withValues(alpha: 0.62);
    final fullPath = Path()..addRect(Offset.zero & size);
    final holePath = Path()..addRect(cropRect);
    final diffPath = Path.combine(PathOperation.difference, fullPath, holePath);
    canvas.drawPath(diffPath, maskPaint);

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    for (var i = 1; i <= 2; i++) {
      final dx = cropRect.left + (cropRect.width / 3) * i;
      canvas.drawLine(
          Offset(dx, cropRect.top), Offset(dx, cropRect.bottom), gridPaint);
      final dy = cropRect.top + (cropRect.height / 3) * i;
      canvas.drawLine(
          Offset(cropRect.left, dy), Offset(cropRect.right, dy), gridPaint);
    }

    final borderPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke;
    canvas.drawRect(cropRect, borderPaint);

    final handlePaint = Paint()
      ..color = AppColors.sargeGold
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const cornerLen = 18.0;
    const edgeLen = 22.0;

    // Top-left corner
    canvas.drawLine(cropRect.topLeft,
        cropRect.topLeft + const Offset(cornerLen, 0), handlePaint);
    canvas.drawLine(cropRect.topLeft,
        cropRect.topLeft + const Offset(0, cornerLen), handlePaint);

    // Top-right corner
    canvas.drawLine(cropRect.topRight,
        cropRect.topRight + const Offset(-cornerLen, 0), handlePaint);
    canvas.drawLine(cropRect.topRight,
        cropRect.topRight + const Offset(0, cornerLen), handlePaint);

    // Bottom-left corner
    canvas.drawLine(cropRect.bottomLeft,
        cropRect.bottomLeft + const Offset(cornerLen, 0), handlePaint);
    canvas.drawLine(cropRect.bottomLeft,
        cropRect.bottomLeft + const Offset(0, -cornerLen), handlePaint);

    // Bottom-right corner
    canvas.drawLine(cropRect.bottomRight,
        cropRect.bottomRight + const Offset(-cornerLen, 0), handlePaint);
    canvas.drawLine(cropRect.bottomRight,
        cropRect.bottomRight + const Offset(0, -cornerLen), handlePaint);

    // Top-center edge bar
    final topCenter = Offset(cropRect.center.dx, cropRect.top);
    canvas.drawLine(topCenter - const Offset(edgeLen / 2, 0),
        topCenter + const Offset(edgeLen / 2, 0), handlePaint);

    // Bottom-center edge bar
    final bottomCenter = Offset(cropRect.center.dx, cropRect.bottom);
    canvas.drawLine(bottomCenter - const Offset(edgeLen / 2, 0),
        bottomCenter + const Offset(edgeLen / 2, 0), handlePaint);

    // Left-center edge bar
    final leftCenter = Offset(cropRect.left, cropRect.center.dy);
    canvas.drawLine(leftCenter - const Offset(0, edgeLen / 2),
        leftCenter + const Offset(0, edgeLen / 2), handlePaint);

    // Right-center edge bar
    final rightCenter = Offset(cropRect.right, cropRect.center.dy);
    canvas.drawLine(rightCenter - const Offset(0, edgeLen / 2),
        rightCenter + const Offset(0, edgeLen / 2), handlePaint);
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) {
    return oldDelegate.cropRect != cropRect ||
        oldDelegate.imageRect != imageRect;
  }
}

class _EncodeRgbaArgs {
  final Uint8List rgbaBytes;
  final int width;
  final int height;
  final int quality;

  const _EncodeRgbaArgs({
    required this.rgbaBytes,
    required this.width,
    required this.height,
    required this.quality,
  });
}
