import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../routing/app_router.dart';
import '../widgets/image_cropper_dialog.dart';

/// Unified image picker + cropper + compressor helper that works identically
/// on Web (including iPhone Safari) and Native (Android/iOS).
///
/// Every picked image:
/// 1. Opens the interactive [ImageCropperDialog] so the user can freely crop
///    from left, right, top, bottom, or corners (or tap "Kırpmadan Kullan").
/// 2. Crops & resizes directly on the GPU inside [ImageCropperDialog] so there
///    is ZERO delay after the dialog closes and 100% compatibility with HEIC,
///    WebP, PNG, and EXIF-rotated camera photos.
class PickedImage {
  final Uint8List? bytes;
  final File? dartFile;

  /// Optimized max dimension (1080px) for crisp visuals and fast uploads (~60-120 KB).
  static const double kMaxCompressWidth = 1080;

  /// Balanced JPEG quality (80%) — sharp visuals with ~90% smaller file size.
  static const int kCompressQuality = 80;

  const PickedImage({this.bytes, this.dartFile});

  /// Resizes + encodes [imageBytes] down to [maxWidth] and [quality].
  static Future<Uint8List> compressBytes(
    Uint8List imageBytes, {
    double maxWidth = kMaxCompressWidth,
    int quality = kCompressQuality,
  }) async {
    if (imageBytes.length < 300 * 1024) {
      return imageBytes;
    }
    return compute(_compressSync, _CompressArgs(imageBytes, maxWidth, quality));
  }

  static Uint8List _compressSync(_CompressArgs args) {
    try {
      var decoded = img.decodeImage(args.bytes);
      if (decoded == null) return args.bytes;
      decoded = img.bakeOrientation(decoded);

      if (decoded.width <= args.maxWidth &&
          decoded.height <= args.maxWidth &&
          args.bytes.length < 300 * 1024) {
        return args.bytes;
      }

      img.Image resized = decoded;
      if (decoded.width > args.maxWidth || decoded.height > args.maxWidth) {
        if (decoded.width >= decoded.height) {
          final scale = args.maxWidth / decoded.width;
          resized = img.copyResize(
            decoded,
            width: args.maxWidth.round(),
            height: (decoded.height * scale).round(),
            interpolation: img.Interpolation.linear,
          );
        } else {
          final scale = args.maxWidth / decoded.height;
          resized = img.copyResize(
            decoded,
            width: (decoded.width * scale).round(),
            height: args.maxWidth.round(),
            interpolation: img.Interpolation.linear,
          );
        }
      }

      return Uint8List.fromList(
        img.encodeJpg(resized, quality: args.quality),
      );
    } catch (e) {
      debugPrint('Image compression failed, using original: $e');
      return args.bytes;
    }
  }

  /// Returns the compressed bytes ready to upload.
  /// Always prefers [bytes] (which holds the cropped image) over [dartFile].
  Future<Uint8List> compressedUploadBytes() async {
    try {
      if (bytes != null && bytes!.isNotEmpty) {
        if (bytes!.length < 350 * 1024) return bytes!;
        return await compressBytes(bytes!);
      }
      if (dartFile != null) {
        final raw = await dartFile!.readAsBytes();
        if (raw.length < 350 * 1024) return raw;
        return await compressBytes(raw);
      }
      return Uint8List(0);
    } catch (e) {
      debugPrint('compressedUploadBytes fallback: $e');
      if (bytes != null) return bytes!;
      if (dartFile != null) return await dartFile!.readAsBytes();
      return Uint8List(0);
    }
  }

  /// Picks a single image from [source], opens the interactive cropper dialog,
  /// and returns a [PickedImage] with both `bytes` and (on native) a temp `dartFile`.
  static Future<PickedImage?> pick(
    ImageSource source, {
    BuildContext? context,
    double maxWidth = kMaxCompressWidth,
    double maxHeight = kMaxCompressWidth,
    int imageQuality = kCompressQuality,
    double? initialAspectRatio,
    bool enableCrop = true,
  }) async {
    final picker = ImagePicker();
    final xFile = await picker.pickImage(
      source: source,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 88,
    );
    if (xFile == null) return null;

    Uint8List finalBytes = await xFile.readAsBytes();

    if (enableCrop) {
      final navContext = context ??
          rootNavigatorKey.currentState?.overlay?.context ??
          rootNavigatorKey.currentContext;
      if (navContext != null && navContext.mounted) {
        final cropped = await ImageCropperDialog.show(
          navContext,
          imageBytes: finalBytes,
          initialAspectRatio: initialAspectRatio,
          maxOutputDimension: maxWidth.round().clamp(400, 1440),
          jpegQuality: imageQuality,
        );
        if (cropped == null) {
          // User cancelled cropping
          return null;
        }
        finalBytes = cropped;
      }
    } else {
      finalBytes = await compressBytes(
        finalBytes,
        maxWidth: maxWidth,
        quality: imageQuality,
      );
    }

    if (kIsWeb) {
      return PickedImage(bytes: finalBytes);
    } else {
      final tempFile = await _writeTempFile(finalBytes);
      return PickedImage(
        bytes: finalBytes,
        dartFile: tempFile ?? File(xFile.path),
      );
    }
  }

  /// Multi-select image picker with interactive cropping for each selected image.
  static Future<List<PickedImage>> pickMultiple({
    BuildContext? context,
    double maxWidth = kMaxCompressWidth,
    double maxHeight = kMaxCompressWidth,
    int imageQuality = kCompressQuality,
    bool enableCrop = true,
  }) async {
    final picker = ImagePicker();
    final files = await picker.pickMultiImage(
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 88,
    );
    if (files.isEmpty) return const [];

    final out = <PickedImage>[];
    for (final xFile in files) {
      Uint8List finalBytes = await xFile.readAsBytes();
      if (enableCrop) {
        final navContext = context ??
            rootNavigatorKey.currentState?.overlay?.context ??
            rootNavigatorKey.currentContext;
        if (navContext != null && navContext.mounted) {
          final cropped = await ImageCropperDialog.show(
            navContext,
            imageBytes: finalBytes,
            maxOutputDimension: maxWidth.round().clamp(400, 1440),
            jpegQuality: imageQuality,
          );
          if (cropped == null) continue;
          finalBytes = cropped;
        }
      } else {
        finalBytes = await compressBytes(
          finalBytes,
          maxWidth: maxWidth,
          quality: imageQuality,
        );
      }
      if (kIsWeb) {
        out.add(PickedImage(bytes: finalBytes));
      } else {
        final tempFile = await _writeTempFile(finalBytes);
        out.add(PickedImage(
          bytes: finalBytes,
          dartFile: tempFile ?? File(xFile.path),
        ));
      }
    }
    return out;
  }

  static Future<File?> _writeTempFile(Uint8List bytes) async {
    try {
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/sarge_crop_${DateTime.now().microsecondsSinceEpoch}.jpg';
      final file = File(path);
      await file.writeAsBytes(bytes, flush: true);
      return file;
    } catch (e) {
      debugPrint('Temp file write failed: $e');
      return null;
    }
  }
}

/// Arguments for the synchronous compress function used with [compute].
class _CompressArgs {
  final Uint8List bytes;
  final double maxWidth;
  final int quality;

  const _CompressArgs(this.bytes, this.maxWidth, this.quality);
}
