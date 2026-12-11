import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';
import '../services/image_sync_service.dart';
import '../state/product_catalog.dart';

/// Displays a product image strictly from local device storage ([Image.file]).
///
/// Never triggers [Image.network] during build, scroll, or UI rebuilds. If the
/// product has a remote image URL that isn't cached yet on disk (for example a
/// first-time missed image or newly constructed model), it schedules one
/// background cache check/download via [ImageSyncService.ensureCachedLocally]
/// and attaches the resolved local file path in memory.
class ProductImage extends StatefulWidget {
  final ProductModel product;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final Widget? fallback;

  const ProductImage({
    super.key,
    required this.product,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.fallback,
  });

  @override
  State<ProductImage> createState() => _ProductImageState();
}

class _ProductImageState extends State<ProductImage> {
  String? _resolvedPath;
  String? _attemptedKey;
  bool _resolving = false;

  @override
  void initState() {
    super.initState();
    _resolveSyncOrSchedule();
  }

  @override
  void didUpdateWidget(covariant ProductImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldKey = ImageSyncService.canonicalImageKey(oldWidget.product.imageUrl);
    final newKey = ImageSyncService.canonicalImageKey(widget.product.imageUrl);
    if (oldWidget.product.id != widget.product.id ||
        oldKey != newKey ||
        oldWidget.product.localImagePath != widget.product.localImagePath) {
      _resolveSyncOrSchedule();
    }
  }

  void _resolveSyncOrSchedule() {
    final direct = widget.product.localImagePath?.trim();
    if (direct != null && direct.isNotEmpty && File(direct).existsSync()) {
      _resolvedPath = direct;
      return;
    }

    final onDisk = ImageSyncService.getCachedLocalPath(
      widget.product.id,
      widget.product.imageUrl,
    );
    if (onDisk != null && onDisk.isNotEmpty && File(onDisk).existsSync()) {
      _resolvedPath = onDisk;
      return;
    }

    _resolvedPath = null;
    final urlKey = ImageSyncService.canonicalImageKey(widget.product.imageUrl);
    if (urlKey == null || urlKey.isEmpty) return;

    final attemptToken = '${widget.product.id}:$urlKey';
    if (_resolving || _attemptedKey == attemptToken) return;
    _attemptedKey = attemptToken;
    _resolving = true;

    unawaited(_cacheInBackground(attemptToken));
  }

  Future<void> _cacheInBackground(String attemptToken) async {
    try {
      final path = await ImageSyncService.instance.ensureCachedLocally(
        widget.product,
      );
      if (!mounted) return;
      final currentUrlKey =
          ImageSyncService.canonicalImageKey(widget.product.imageUrl);
      if ('${widget.product.id}:$currentUrlKey' != attemptToken) return;
      if (path != null && path.isNotEmpty && File(path).existsSync()) {
        ProductCatalog.instance.attachLocalImagePath(widget.product.id, path);
        setState(() => _resolvedPath = path);
      }
    } finally {
      _resolving = false;
    }
  }

  Widget _buildFallback() {
    if (widget.fallback != null) return widget.fallback!;
    return Center(
      child: Icon(
        widget.product.isCombo
            ? Icons.layers_rounded
            : Icons.fastfood_rounded,
        size: 32,
        color: AppConstants.textLight,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final path = _resolvedPath;
    Widget content;
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      content = Image.file(
        File(path),
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _buildFallback(),
      );
    } else {
      content = SizedBox(
        width: widget.width,
        height: widget.height,
        child: _buildFallback(),
      );
    }

    if (widget.borderRadius != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius!,
        child: content,
      );
    }
    return content;
  }
}
