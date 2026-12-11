import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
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

  static final Set<String> _prewarmedUrls = <String>{};
  static final Set<String> _failedProxyUrls = <String>{};
  static int _consecutiveProxyFailures = 0;
  static DateTime? _proxyCircuitOpenUntil;

  static const int _maxTrackedUrls = 500;
  static const int _maxPrewarmedUrls = 2000;
  static const int _proxyCircuitThreshold = 5;
  static const Duration _proxyCircuitCooldown = Duration(minutes: 2);

  /// Long-lived disk cache (365 days, 2000 images) so downloaded images are
  /// stored once on device and never re-fetched until a new URL is uploaded.
  static final CacheManager persistentCacheManager = CacheManager(
    Config(
      'sarge_persistent_images_v1',
      stalePeriod: const Duration(days: 365),
      maxNrOfCacheObjects: 2000,
    ),
  );

  static String _diskCacheKey(String cleanUrl, int bucket) =>
      'sarge_img_${cleanUrl}_$bucket';

  /// Cleans and validates a raw image URL, returning `''` for empty/invalid
  /// values, upgrading known HTTP image hosts to HTTPS (avoiding web mixed
  /// content blocks), and converting Google Drive share links into direct
  /// image URLs.
  static String normalizeUrl(String? rawUrl) {
    if (rawUrl == null) return '';
    var s = rawUrl.trim();
    if (s.length >= 2 &&
        ((s.startsWith('"') && s.endsWith('"')) ||
            (s.startsWith("'") && s.endsWith("'")))) {
      s = s.substring(1, s.length - 1).trim();
    }
    if (s.isEmpty || s.toLowerCase() == 'null') return '';

    final uri = Uri.tryParse(s);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return '';
    }

    final host = uri.host.toLowerCase();

    // Upgrade known HTTPS-capable image hosts so web HTTPS never blocks them.
    if (uri.scheme == 'http' &&
        (host == 'i.ibb.co' ||
            host == 'firebasestorage.googleapis.com' ||
            host == 'storage.googleapis.com' ||
            host == 'lh3.googleusercontent.com' ||
            host == 'drive.google.com')) {
      s = uri.replace(scheme: 'https').toString();
    }

    // Convert Google Drive share links into direct image URLs.
    if (host == 'drive.google.com') {
      final driveId = _extractGoogleDriveId(uri);
      if (driveId != null && driveId.isNotEmpty) {
        return 'https://lh3.googleusercontent.com/d/$driveId';
      }
    }

    return s;
  }

  static String? _extractGoogleDriveId(Uri uri) {
    final segments = uri.pathSegments;
    final dIndex = segments.indexOf('d');
    if (dIndex != -1 && dIndex + 1 < segments.length) {
      return segments[dIndex + 1];
    }
    return uri.queryParameters['id'];
  }

  static bool _shouldSkipProxy(String normalizedUrl) {
    if (_failedProxyUrls.contains(normalizedUrl)) return true;
    final openUntil = _proxyCircuitOpenUntil;
    if (openUntil != null) {
      if (DateTime.now().isBefore(openUntil)) {
        return true;
      }
      // Cooldown expired: half-open circuit and allow retrying proxy.
      _proxyCircuitOpenUntil = null;
      _consecutiveProxyFailures = 0;
    }
    return false;
  }

  static void _recordProxyFailure(String normalizedUrl) {
    if (_failedProxyUrls.length >= _maxTrackedUrls) {
      _failedProxyUrls.clear();
    }
    _failedProxyUrls.add(normalizedUrl);
    _consecutiveProxyFailures++;
    if (_consecutiveProxyFailures >= _proxyCircuitThreshold) {
      _proxyCircuitOpenUntil = DateTime.now().add(_proxyCircuitCooldown);
    }
  }

  static void _recordProxySuccess() {
    _consecutiveProxyFailures = 0;
    _proxyCircuitOpenUntil = null;
  }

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

  /// Routes slow multi-megabyte images (ImgBB, Firebase Storage, GCS) through
  /// Cloudflare's global edge image CDN & resizer (`wsrv.nl`) with quantized
  /// width buckets so 1.5–5 MB photos shrink to ~8–25 KB and load in ~0.2s.
  ///
  /// Automatically skips the proxy for URLs that previously failed or when
  /// the proxy circuit breaker is open.
  static String optimizeUrl(String rawUrl, [int? targetCacheWidth]) {
    final cleanUrl = normalizeUrl(rawUrl);
    if (cleanUrl.isEmpty) return '';

    final uri = Uri.tryParse(cleanUrl);
    if (uri == null) return cleanUrl;
    final host = uri.host.toLowerCase();

    // Avoid double-wrapping already-proxied URLs.
    if (host == 'wsrv.nl') return cleanUrl;

    final bucketWidth = bucketForWidth(targetCacheWidth);

    // Google Drive direct links converted to lh3.googleusercontent.com/d/<id>
    // support native Google CDN width sizing without a third-party proxy.
    if (host == 'lh3.googleusercontent.com' &&
        uri.path.startsWith('/d/') &&
        !uri.path.contains('=')) {
      return '$cleanUrl=w$bucketWidth';
    }

    final isProxyEligible = host == 'i.ibb.co' ||
        host == 'firebasestorage.googleapis.com' ||
        host == 'storage.googleapis.com';

    if (isProxyEligible && !_shouldSkipProxy(cleanUrl)) {
      final lowerPath = uri.path.toLowerCase();
      final preserveAlpha = lowerPath.endsWith('.png') ||
          lowerPath.endsWith('.webp') ||
          lowerPath.endsWith('.gif');
      final fmt = preserveAlpha ? 'webp' : 'jpg';
      return 'https://wsrv.nl/?url=${Uri.encodeComponent(cleanUrl)}&w=$bucketWidth&q=78&we&output=$fmt';
    }
    return cleanUrl;
  }

  /// Pre-warms a remote image URL into both the disk cache and Flutter's
  /// in-memory `ImageCache` at the given bucket width so profile avatars and
  /// gallery thumbnails appear instantaneously when the user views them.
  static void prewarmUrl(
    BuildContext context,
    String? rawUrl, {
    int targetWidth = 240,
  }) {
    final cleanUrl = normalizeUrl(rawUrl);
    if (cleanUrl.isEmpty) return;
    final bucket = bucketForWidth(targetWidth);
    final primaryUrl = optimizeUrl(cleanUrl, bucket);
    _prewarmSingleUrl(
      context,
      cleanUrl: cleanUrl,
      fetchUrl: primaryUrl,
      fallbackUrl: primaryUrl != cleanUrl ? cleanUrl : null,
      bucket: bucket,
    );
  }

  static void _prewarmSingleUrl(
    BuildContext context, {
    required String cleanUrl,
    required String fetchUrl,
    required String? fallbackUrl,
    required int bucket,
  }) {
    final cacheKey = _diskCacheKey(cleanUrl, bucket);
    if (_prewarmedUrls.length >= _maxPrewarmedUrls) {
      _prewarmedUrls.clear();
    }
    if (!_prewarmedUrls.add(cacheKey)) return;

    final ImageProvider provider = kIsWeb
        ? ResizeImage.resizeIfNeeded(bucket, null, NetworkImage(fetchUrl))
        : ResizeImage.resizeIfNeeded(
            bucket,
            null,
            CachedNetworkImageProvider(
              fetchUrl,
              cacheKey: cacheKey,
              cacheManager: persistentCacheManager,
              maxWidth: fallbackUrl != null ? bucket : 1280,
            ),
          );
    precacheImage(provider, context, onError: (_, __) {
      _prewarmedUrls.remove(cacheKey);
      if (fallbackUrl != null) {
        _recordProxyFailure(fallbackUrl);
        if (context.mounted) {
          _prewarmSingleUrl(
            context,
            cleanUrl: cleanUrl,
            fetchUrl: fallbackUrl,
            fallbackUrl: null,
            bucket: bucket,
          );
        }
      }
    });
  }

  static String _optimizedUrl(String cleanUrl, int? targetCacheWidth) =>
      optimizeUrl(cleanUrl, targetCacheWidth);

  Widget _buildLoading(double? effectiveWidth, double? effectiveHeight) {
    if (!showLoadingIndicator && placeholder == null) {
      return const SizedBox.shrink();
    }
    return placeholder ??
        _LoadingBox(
          width: effectiveWidth,
          height: effectiveHeight,
        );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveWidth = size ?? width;
    final effectiveHeight = size ?? height;
    final cleanUrl = normalizeUrl(url);

    Widget child;
    if (cleanUrl.isEmpty) {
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
      final isProxied = primaryUrl != cleanUrl;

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
            if (loadingProgress == null) {
              if (isProxied) _recordProxySuccess();
              return imgChild;
            }
            return _buildLoading(effectiveWidth, effectiveHeight);
          },
          errorBuilder: (context, error, stackTrace) {
            if (isProxied) {
              _recordProxyFailure(cleanUrl);
              return Image.network(
                cleanUrl,
                key: ValueKey('web_img_fallback_$cleanUrl'),
                width: effectiveWidth,
                height: effectiveHeight,
                fit: fit,
                cacheWidth: targetCacheWidth,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
                loadingBuilder: (context, imgChild, loadingProgress) {
                  if (loadingProgress == null) return imgChild;
                  return _buildLoading(effectiveWidth, effectiveHeight);
                },
                errorBuilder: (context, err2, _) {
                  debugPrint(
                      'SafeNetworkImage (web) error for $cleanUrl: $err2');
                  return errorWidget ?? _defaultError();
                },
              );
            }
            debugPrint('SafeNetworkImage (web) error for $cleanUrl: $error');
            return errorWidget ?? _defaultError();
          },
        );
      } else {
        final diskKey = _diskCacheKey(cleanUrl, targetCacheWidth);
        child = CachedNetworkImage(
          key: ValueKey('native_img_$diskKey'),
          imageUrl: primaryUrl,
          cacheKey: diskKey,
          cacheManager: persistentCacheManager,
          width: effectiveWidth,
          height: effectiveHeight,
          fit: fit,
          memCacheWidth: targetCacheWidth,
          maxWidthDiskCache: isProxied ? targetCacheWidth : 1280,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          placeholderFadeInDuration: Duration.zero,
          useOldImageOnUrlChange: true,
          imageBuilder: isProxied
              ? (context, imageProvider) {
                  _recordProxySuccess();
                  return Image(
                    image: imageProvider,
                    width: effectiveWidth,
                    height: effectiveHeight,
                    fit: fit,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.low,
                  );
                }
              : null,
          placeholder: (context, _) =>
              _buildLoading(effectiveWidth, effectiveHeight),
          errorWidget: (context, _, error) {
            if (isProxied) {
              _recordProxyFailure(cleanUrl);
              return CachedNetworkImage(
                key: ValueKey('native_img_fallback_$diskKey'),
                imageUrl: cleanUrl,
                cacheKey: diskKey,
                cacheManager: persistentCacheManager,
                width: effectiveWidth,
                height: effectiveHeight,
                fit: fit,
                memCacheWidth: targetCacheWidth,
                maxWidthDiskCache: 1280,
                fadeInDuration: Duration.zero,
                fadeOutDuration: Duration.zero,
                placeholderFadeInDuration: Duration.zero,
                useOldImageOnUrlChange: true,
                placeholder: (context, _) =>
                    _buildLoading(effectiveWidth, effectiveHeight),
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
    final cleanUrl = SafeNetworkImage.normalizeUrl(url);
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
    final cacheBucket = SafeNetworkImage.bucketForWidth((size * 2.2).round());
    return ClipOval(
      key: ValueKey('avatar_$cleanUrl'),
      child: SafeNetworkImage(
        key: ValueKey('avatar_img_$cleanUrl'),
        url: cleanUrl,
        width: size,
        height: size,
        maxCacheWidth: cacheBucket,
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
