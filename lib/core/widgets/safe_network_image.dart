import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Universal safe network image widget with local disk caching. Never crashes on load failure —
/// always shows a placeholder, loading spinner, or error icon gracefully.
class SafeNetworkImage extends StatelessWidget {
  final String? url;
  final double? width;
  final double? height;
  final double? size;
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
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.placeholder,
    this.errorWidget,
    this.showLoadingIndicator = true,
  });

  bool get _hasUrl => url != null && url!.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final effectiveWidth = size ?? width;
    final effectiveHeight = size ?? height;

    Widget child;
    if (!_hasUrl) {
      child = errorWidget ?? _defaultError();
    } else {
      child = ClipRRect(
        borderRadius: borderRadius ?? BorderRadius.zero,
        child: CachedNetworkImage(
          imageUrl: url!,
          width: effectiveWidth,
          height: effectiveHeight,
          fit: fit,
          memCacheWidth: effectiveWidth != null && !effectiveWidth.isInfinite
              ? (effectiveWidth * 4.0).toInt().clamp(300, 2560)
              : null,
          memCacheHeight: effectiveHeight != null && !effectiveHeight.isInfinite
              ? (effectiveHeight * 4.0).toInt().clamp(300, 2560)
              : null,
          fadeInDuration: const Duration(milliseconds: 60),
          fadeOutDuration: Duration.zero,
          placeholder: (context, _) {
            if (!showLoadingIndicator) return const SizedBox.shrink();
            return placeholder ??
                _LoadingBox(
                  width: effectiveWidth,
                  height: effectiveHeight,
                );
          },
          errorWidget: (context, error, stackTrace) {
            debugPrint('SafeNetworkImage error for $url: $error');
            return errorWidget ?? _defaultError();
          },
        ),
      );
    }

    if (borderRadius != null && _hasUrl) {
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

/// Convenience: circular avatar version of SafeNetworkImage with local caching.
class SafeAvatar extends StatelessWidget {
  final String? url;
  final double radius;
  final IconData fallbackIcon;

  const SafeAvatar({
    super.key,
    this.url,
    this.radius = 20,
    this.fallbackIcon = Icons.person_outline,
  });

  @override
  Widget build(BuildContext context) {
    final hasUrl = url != null && url!.isNotEmpty;
    final size = radius * 2;
    if (!hasUrl) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: AppColors.surface2,
        child: Icon(fallbackIcon,
            size: radius * 0.7, color: AppColors.textSecondary),
      );
    }
    return ClipOval(
      child: SafeNetworkImage(
        url: url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorWidget: Container(
          width: size,
          height: size,
          color: AppColors.surface2,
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
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppColors.primaryGreen,
          ),
        ),
      ),
    );
  }
}
