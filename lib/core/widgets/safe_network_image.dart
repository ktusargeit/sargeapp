import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Universal safe network image widget with local disk caching (native) and
/// WebGL-safe memory bounds (web / iPhone Safari).
///
/// Fixes:
/// 1. Uses `ValueKey(url)` so scrolling/filtering lists NEVER reuse a previous
///    item's image state (which previously caused mixed-up profile avatars).
/// 2. Always bounds decode resolution (`targetCacheWidth`), even when `width` is
///    `double.infinity` or `null`, preventing iPhone Safari from exceeding its
///    WebGL canvas memory limit and rendering black boxes.
class SafeNetworkImage extends StatelessWidget {
  final String? url;
  final double? width;
  final double? height;
  final double? size;
  final int? maxCacheWidth;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final Widget? placeholder;
  final Widget? errorWidget;
  final bool showLoadingIndicator;

  const SafeNetworkImage({
    super.key,
    this.url,
    this.width,
    this.height,
    this.size,
    this.maxCacheWidth,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.placeholder,
    this.errorWidget,
    this.showLoadingIndicator = true,
  });

  bool get _hasUrl => url != null && url!.trim().isNotEmpty;

  static final Set<String> _prewarmedUrls = <String>{};

  /// Quantizes any target pixel width into 4 shared cache buckets (`240`, `480`,
  /// `800`, `1080`) so avatars of different radii (16, 18, 20, 46) share the
  /// exact same CDN URL, disk cache entry, AND Flutter RAM `ImageCache` key.
  static int bucketForWidth(int? rawWidth) {
    final w = rawWidth ?? 480;
    if (w <= 240) return 240;
    if (w <= 520) return 480;
    if (w <= 850) return 800;
    return 1080;
  }

  /// Routes slow multi-megabyte ImgBB images through Cloudflare's global edge
  /// image CDN & resizer (`wsrv.nl`) with quantized width buckets so 1.5–2.0 MB
  /// photos shrink to ~8–15 KB and load in ~0.2s instead of 5–10s.
  static String optimizeUrl(String cleanUrl, [int? targetCacheWidth]) {
    if (cleanUrl.startsWith('https://i.ibb.co/') ||
        cleanUrl.startsWith('http://i.ibb.co/') ||
        cleanUrl.startsWith('https://ibb.co/')) {
      final bucketWidth = bucketForWidth(targetCacheWidth);
      final isPng = cleanUrl.toLowerCase().endsWith('.png');
      final fmt = isPng ? 'webp' : 'jpg';
      return 'https://wsrv.nl/?url=${Uri.encodeComponent(cleanUrl)}&w=$bucketWidth&q=78&output=$fmt';
    }
    return cleanUrl;
  }

  /// Pre-warms a remote image URL into both the disk cache and Flutter's
  /// in-memory `ImageCache` at the given bucket width so profile avatars and
  /// covers appear instantaneously (0ms) when the user navigates to them.
  static void prewarmUrl(
    BuildContext context,
    String? rawUrl, {
    int targetWidth = 240,
  }) {
    final cleanUrl = rawUrl?.trim() ?? '';
    if (cleanUrl.isEmpty) return;
    final bucket = bucketForWidth(targetWidth);
    final primaryUrl = optimizeUrl(cleanUrl, bucket);
    final cacheKey = '${primaryUrl}_$bucket';
    if (!_prewarmedUrls.add(cacheKey)) return;

    final ImageProvider provider = kIsWeb
        ? ResizeImage.resizeIfNeeded(bucket, null, NetworkImage(primaryUrl))
        : ResizeImage.resizeIfNeeded(
            bucket,
            null,
            CachedNetworkImageProvider(primaryUrl, maxWidth: 1280),
          );
    precacheImage(provider, context, onError: (_, __) {
      _prewarmedUrls.remove(cacheKey);
    });
  }

  static String _optimizedUrl(String cleanUrl, int? targetCacheWidth) =>
      optimizeUrl(cleanUrl, targetCacheWidth);

  @override
  Widget build(BuildContext context) {
    final effectiveWidth = size ?? width;
    final effectiveHeight = size ?? height;
    final cleanUrl = url?.trim() ?? '';

    Widget child;
    if (!_hasUrl) {
      child = errorWidget ?? _defaultError();
    } else {
      // Bound decoded texture size on both finite and infinite/null widths so
      // iOS Safari WebGL never runs out of texture memory (black squares), and
      // quantize into shared buckets so all avatar sizes share one RAM decode.
      const dpr = kIsWeb ? 1.75 : 2.2;
      const maxDim = kIsWeb ? 850 : 1280;

      int rawTargetWidth;
      if (maxCacheWidth != null) {
        rawTargetWidth = maxCacheWidth!.clamp(80, maxDim);
      } else if (effectiveWidth != null &&
          !effectiveWidth.isInfinite &&
          effectiveWidth > 0) {
        rawTargetWidth = (effectiveWidth * dpr).round().clamp(80, maxDim);
      } else if (effectiveHeight != null &&
          !effectiveHeight.isInfinite &&
          effectiveHeight > 0) {
        rawTargetWidth =
            (effectiveHeight * 1.6 * dpr).round().clamp(160, maxDim);
      } else {
        rawTargetWidth = (kIsWeb ? 640 : 960).clamp(160, maxDim);
      }

      final targetCacheWidth = bucketForWidth(rawTargetWidth);
      final primaryUrl = _optimizedUrl(cleanUrl, targetCacheWidth);

      if (kIsWeb) {
        // On Web (especially iPhone Safari), native browser HTTP cache via
        // Image.network with bounded cacheWidth avoids XHR CORS/Blob leaks and
        // prevents WebGL canvas memory exhaustion.
        child = Image.network(
          primaryUrl,
          key: ValueKey('web_img_$primaryUrl'),
          width: effectiveWidth,
          height: effectiveHeight,
          fit: fit,
          cacheWidth: targetCacheWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          loadingBuilder: (context, imgChild, loadingProgress) {
            if (loadingProgress == null) return imgChild;
            if (!showLoadingIndicator) return const SizedBox.shrink();
            return placeholder ??
                _LoadingBox(
                  width: effectiveWidth,
                  height: effectiveHeight,
                );
          },
          errorBuilder: (context, error, stackTrace) {
            if (primaryUrl != cleanUrl) {
              return Image.network(
                cleanUrl,
                key: ValueKey('web_img_fallback_$cleanUrl'),
                width: effectiveWidth,
                height: effectiveHeight,
                fit: fit,
                cacheWidth: targetCacheWidth,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
                errorBuilder: (context, err2, _) {
                  debugPrint('SafeNetworkImage (web) error for $cleanUrl: $err2');
                  return errorWidget ?? _defaultError();
                },
              );
            }
            debugPrint('SafeNetworkImage (web) error for $cleanUrl: $error');
            return errorWidget ?? _defaultError();
          },
        );
      } else {
        child = CachedNetworkImage(
          key: ValueKey('native_img_$primaryUrl'),
          imageUrl: primaryUrl,
          width: effectiveWidth,
          height: effectiveHeight,
          fit: fit,
          memCacheWidth: targetCacheWidth,
          maxWidthDiskCache: 1280,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          placeholderFadeInDuration: Duration.zero,
          useOldImageOnUrlChange: true,
          placeholder: (context, _) {
            if (!showLoadingIndicator) return const SizedBox.shrink();
            return placeholder ??
                _LoadingBox(
                  width: effectiveWidth,
                  height: effectiveHeight,
                );
          },
          errorWidget: (context, _, error) {
            if (primaryUrl != cleanUrl) {
              return CachedNetworkImage(
                key: ValueKey('native_img_fallback_$cleanUrl'),
                imageUrl: cleanUrl,
                width: effectiveWidth,
                height: effectiveHeight,
                fit: fit,
                memCacheWidth: targetCacheWidth,
                maxWidthDiskCache: 1280,
                fadeInDuration: Duration.zero,
                fadeOutDuration: Duration.zero,
                placeholderFadeInDuration: Duration.zero,
                useOldImageOnUrlChange: true,
                errorWidget: (context, _, err2) {
                  debugPrint('SafeNetworkImage error for $cleanUrl: $err2');
                  return errorWidget ?? _defaultError();
                },
              );
            }
            debugPrint('SafeNetworkImage error for $cleanUrl: $error');
            return errorWidget ?? _defaultError();
          },
        );
      }
    }

    if (borderRadius != null) {
      return ClipRRect(borderRadius: borderRadius!, child: child);
    }
    return child;
  }

  Widget _defaultError() {
    return Container(
      width: size ?? width,
      height: size ?? height,
      color: AppColors.surface2,
      child: Center(
        child: Icon(Icons.broken_image_outlined,
            size: 24, color: AppColors.textSecondary),
      ),
    );
  }
}

/// Convenience: circular avatar version of SafeNetworkImage with strict keying
/// so avatars never mix between users in scrollable/filtered lists.
class SafeAvatar extends StatelessWidget {
  final String? url;
  final double radius;
  final IconData fallbackIcon;
  final Color? backgroundColor;

  const SafeAvatar({
    super.key,
    this.url,
    this.radius = 20,
    this.fallbackIcon = Icons.person_outline,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final cleanUrl = url?.trim() ?? '';
    final hasUrl = cleanUrl.isNotEmpty;
    final size = radius * 2;
    final bgColor = backgroundColor ?? AppColors.surface2;
    if (!hasUrl) {
      return CircleAvatar(
        key: const ValueKey('empty_avatar'),
        radius: radius,
        backgroundColor: bgColor,
        child: Icon(fallbackIcon,
            size: radius * 0.7, color: AppColors.textSecondary),
      );
    }
    return ClipOval(
      key: ValueKey('avatar_$cleanUrl'),
      child: SafeNetworkImage(
        key: ValueKey('avatar_img_$cleanUrl'),
        url: cleanUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorWidget: Container(
          width: size,
          height: size,
          color: bgColor,
          child: Center(
            child: Icon(fallbackIcon,
                size: radius * 0.7, color: AppColors.textSecondary),
          ),
        ),
      ),
    );
  }
}

class _LoadingBox extends StatelessWidget {
  final double? width;
  final double? height;

  const _LoadingBox({this.width, this.height});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      color: AppColors.surface2,
      child: const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppColors.primaryGreen,
          ),
        ),
      ),
    );
  }
}
