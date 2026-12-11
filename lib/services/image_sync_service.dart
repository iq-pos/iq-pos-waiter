import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../constants/app_constants.dart';
import '../models/models.dart';

// ══════════════════════════════════════════════════════
//  IMAGE SYNC SERVICE
//
//  Downloads product images during synchronization and stores them in private
//  device storage (`getApplicationSupportDirectory()/product_images/`) so the
//  Sub Terminal displays product images strictly from local storage without
//  repeating GET /uploads/... requests on launch, scroll, or UI rebuilds.
// ══════════════════════════════════════════════════════

class ImageSyncService {
  ImageSyncService._();
  static final ImageSyncService instance = ImageSyncService._();

  /// Overridable for tests.
  @visibleForTesting
  http.Client client = http.Client();

  /// Maximum parallel image downloads during a sync.
  static const int _maxConcurrent = 6;

  /// Per-image download timeout.
  static const Duration _downloadTimeout = Duration(seconds: 20);

  /// Prefix used for staging subdirectories during atomic full syncs.
  static const String _stagingPrefix = '.staging_';

  static String? _cachedImagesDirPath;

  /// Monotonically increasing counter combined with timestamp so consecutive
  /// syncs within the same microsecond still produce distinct filenames.
  static int _tokenCounter = 0;

  /// Serializes directory-mutating operations so concurrent syncs/deletes
  /// never race or leave behind duplicate/orphaned images.
  Future<void>? _activeOp;

  /// Cached images directory path if already resolved.
  static String? get cachedImagesDirPath => _cachedImagesDirPath;

  /// Explicitly sets the images directory path (useful for testing).
  static void setImagesDirPath(String path) {
    _cachedImagesDirPath = p.normalize(path);
  }

  /// Ensures the image storage directory is initialized and cached in memory.
  Future<String> initialize() async {
    final dir = await _imagesDir();
    return dir.path;
  }

  /// Returns a host-independent canonical key for [rawOrResolvedUrl].
  ///
  /// Local uploads always carry `/uploads/...` with a server-generated unique
  /// filename on every upload. Comparing and hashing this canonical path ensures
  /// that switching LAN IPs or ngrok tunnel hostnames never invalidates already
  /// cached local images on device storage.
  static String? canonicalImageKey(String? rawOrResolvedUrl) {
    final trimmed = rawOrResolvedUrl?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final uploadsMatch = RegExp(r'/uploads/[^?#\s]+').firstMatch(trimmed);
    if (uploadsMatch != null) {
      return uploadsMatch.group(0)!;
    }
    return trimmed;
  }

  /// Returns all acceptable URL hashes for [imageUrl].
  static Set<String> _candidateUrlHashes(String imageUrl) {
    final trimmed = imageUrl.trim();
    final hashes = <String>{};
    final canonical = canonicalImageKey(trimmed);
    if (canonical != null && canonical.isNotEmpty) {
      hashes.add(_hashUrl(canonical));
    }
    if (trimmed.isNotEmpty) {
      hashes.add(_hashUrl(trimmed));
    }
    return hashes;
  }

  /// Synchronously checks if a cached image file for [productId] and [imageUrl]
  /// exists on disk and matches the current image URL hash.
  static String? getCachedLocalPath(int productId, String? imageUrl) {
    final dirPath = _cachedImagesDirPath;
    if (dirPath == null) return null;

    final remoteUrl = imageUrl?.trim();
    if (remoteUrl == null || remoteUrl.isEmpty) return null;

    final dir = Directory(dirPath);
    if (!dir.existsSync()) return null;

    final hashes = _candidateUrlHashes(remoteUrl);
    final ext = _extensionFromUrl(remoteUrl);

    for (final urlHash in hashes) {
      final legacyFile = File(
        p.normalize(p.join(dirPath, 'product_${productId}_$urlHash$ext')),
      );
      if (legacyFile.existsSync() && legacyFile.lengthSync() > 0) {
        return legacyFile.path;
      }
    }

    final prefix = 'product_${productId}_';
    try {
      final entities = dir.listSync();
      for (final entity in entities) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (!name.startsWith(prefix)) continue;
          for (final urlHash in hashes) {
            if ((name.contains('_$urlHash.') || name.startsWith('url_$urlHash.')) &&
                entity.lengthSync() > 0) {
              return p.normalize(entity.path);
            }
          }
        }
      }
    } catch (_) {}
    return null;
  }

  final Map<String, Future<String?>> _inFlightDownloads = {};
  final Set<String> _permanentlyFailedKeys = {};

  /// Ensures an image for [product] is downloaded and stored in local storage.
  /// Deduplicates concurrent download requests and never calls the network if
  /// a valid file already exists locally.
  Future<String?> ensureCachedLocally(ProductModel product) async {
    final remoteUrl = product.resolvedImageUrl?.trim();
    if (remoteUrl == null || remoteUrl.isEmpty) return null;

    final key = canonicalImageKey(remoteUrl) ?? remoteUrl;
    if (_permanentlyFailedKeys.contains(key)) return null;

    final cached = getCachedLocalPath(product.id, remoteUrl);
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      return cached;
    }

    if (_inFlightDownloads.containsKey(key)) {
      return _inFlightDownloads[key];
    }

    final future = () async {
      try {
        final dir = await _imagesDir();
        final syncToken = _nextSyncToken();
        final filename = await _downloadProductToDir(
          product,
          dir,
          syncToken: syncToken,
        );
        if (filename != null) {
          return p.normalize(p.join(dir.path, filename));
        } else {
          _permanentlyFailedKeys.add(key);
          return null;
        }
      } catch (e) {
        debugPrint('ImageSync: ensureCachedLocally failed for product ${product.id}: $e');
        return null;
      } finally {
        _inFlightDownloads.remove(key);
      }
    }();

    _inFlightDownloads[key] = future;
    return future;
  }

  /// Complete image synchronization on initial sync or manual full refresh.
  Future<List<ProductModel>> replaceAllImages(List<ProductModel> products) {
    return _runExclusive(() async {
      final dir = await _imagesDir();
      _cleanupStaleStagingDirs(dir);

      final hasAnyRemoteImage = products.any(
        (prod) => (prod.resolvedImageUrl?.trim().isNotEmpty ?? false),
      );
      if (products.isEmpty || !hasAnyRemoteImage) {
        _deleteAllImageFiles(dir);
        if (products.isEmpty) return const <ProductModel>[];
        return products
            .map((prod) => _withLocalPath(prod, null))
            .toList(growable: false);
      }

      final syncToken = _nextSyncToken();
      final stagingDir = Directory(
        p.normalize(p.join(dir.path, '$_stagingPrefix$syncToken')),
      );
      stagingDir.createSync(recursive: true);

      final stagedFilenames = List<String?>.filled(products.length, null);

      try {
        for (var start = 0; start < products.length; start += _maxConcurrent) {
          final end = (start + _maxConcurrent).clamp(0, products.length);
          final batchIndices = List<int>.generate(end - start, (i) => start + i);

          final downloadedNames = await Future.wait(
            batchIndices.map(
              (idx) => _downloadProductToDir(
                products[idx],
                stagingDir,
                syncToken: syncToken,
              ),
            ),
          );

          for (var i = 0; i < batchIndices.length; i++) {
            stagedFilenames[batchIndices[i]] = downloadedNames[i];
          }
        }

        _deleteAllImageFiles(dir);

        final pathByProductId = <int, String?>{};
        final enriched = List<ProductModel>.generate(
          products.length,
          (i) => products[i],
        );

        for (var i = 0; i < products.length; i++) {
          final product = products[i];
          final filename = stagedFilenames[i];
          String? finalPath;

          if (filename != null) {
            final stagedFile = File(p.normalize(p.join(stagingDir.path, filename)));
            final destPath = p.normalize(p.join(dir.path, filename));
            if (stagedFile.existsSync() && _moveFileSync(stagedFile, destPath)) {
              finalPath = destPath;
            }
          }

          pathByProductId[product.id] = finalPath;
          enriched[i] = _withLocalPath(product, finalPath);
        }

        for (var i = 0; i < enriched.length; i++) {
          final product = enriched[i];
          if (product.comboItems.isEmpty) continue;
          final updatedComboItems = product.comboItems.map((item) {
            if (pathByProductId.containsKey(item.id)) {
              return _withLocalPath(item, pathByProductId[item.id]);
            }
            return item;
          }).toList(growable: false);
          enriched[i] = product.copyWith(comboItems: updatedComboItems);
        }

        return enriched;
      } finally {
        _safeDeleteDirectory(stagingDir);
      }
    });
  }

  /// Incremental image synchronization for changed products ONLY:
  /// reuses valid existing files when the canonical URL did not change,
  /// downloads ONLY new/changed images, and deletes images for removed products.
  Future<List<ProductModel>> syncDeltaImages({
    required List<ProductModel> upsertedProducts,
    required List<int> deletedProductIds,
    required Map<int, ProductModel> existingById,
  }) {
    return _runExclusive(() async {
      final dir = await _imagesDir();

      for (final deletedId in deletedProductIds) {
        final prevPath = existingById[deletedId]?.localImagePath;
        _deleteProductImagesInternal(dir, deletedId, extraPath: prevPath);
      }

      if (upsertedProducts.isEmpty) {
        return const <ProductModel>[];
      }

      final pathByProductId = <int, String?>{};
      final results = List<ProductModel>.generate(
        upsertedProducts.length,
        (i) => upsertedProducts[i],
      );

      for (var start = 0; start < upsertedProducts.length; start += _maxConcurrent) {
        final end = (start + _maxConcurrent).clamp(0, upsertedProducts.length);
        final batchIndices = List<int>.generate(end - start, (i) => start + i);

        final processed = await Future.wait(
          batchIndices.map((idx) async {
            final product = upsertedProducts[idx];
            final existing = existingById[product.id];
            final prevKey = canonicalImageKey(
              existing?.imageUrl ?? existing?.resolvedImageUrl,
            );
            final nextKey = canonicalImageKey(
              product.imageUrl ?? product.resolvedImageUrl,
            );
            final nextUrl = product.resolvedImageUrl?.trim();
            final prevPath = existing?.localImagePath;

            if (nextUrl == null || nextUrl.isEmpty || nextKey == null) {
              _deleteProductImagesInternal(dir, product.id, extraPath: prevPath);
              return _withLocalPath(product, null);
            }

            if (prevKey == nextKey &&
                prevPath != null &&
                prevPath.isNotEmpty) {
              final existingFile = File(prevPath);
              if (existingFile.existsSync() && existingFile.lengthSync() > 0) {
                return _withLocalPath(product, p.normalize(existingFile.path));
              }
            }

            final diskMatch = getCachedLocalPath(product.id, nextUrl);
            if (diskMatch != null && diskMatch.isNotEmpty) {
              final diskFile = File(diskMatch);
              if (diskFile.existsSync() && diskFile.lengthSync() > 0) {
                _deleteProductImagesInternal(
                  dir,
                  product.id,
                  keepFilename: p.basename(diskFile.path),
                );
                return _withLocalPath(product, p.normalize(diskFile.path));
              }
            }

            final syncToken = _nextSyncToken();
            final newFilename = await _downloadProductToDir(
              product,
              dir,
              syncToken: syncToken,
            );
            final newPath = newFilename != null
                ? p.normalize(p.join(dir.path, newFilename))
                : null;

            _deleteProductImagesInternal(
              dir,
              product.id,
              keepFilename: newFilename,
              extraPath: prevPath != null && p.normalize(prevPath) != newPath
                  ? prevPath
                  : null,
            );

            return _withLocalPath(product, newPath);
          }),
        );

        for (var i = 0; i < batchIndices.length; i++) {
          final updated = processed[i];
          results[batchIndices[i]] = updated;
          pathByProductId[updated.id] = updated.localImagePath;
        }
      }

      for (var i = 0; i < results.length; i++) {
        final product = results[i];
        if (product.comboItems.isEmpty) continue;
        final updatedComboItems = product.comboItems.map((item) {
          if (pathByProductId.containsKey(item.id)) {
            return _withLocalPath(item, pathByProductId[item.id]);
          }
          final cachedItem = existingById[item.id];
          if (cachedItem != null &&
              canonicalImageKey(cachedItem.imageUrl ?? cachedItem.resolvedImageUrl) ==
                  canonicalImageKey(item.imageUrl ?? item.resolvedImageUrl)) {
            return _withLocalPath(item, cachedItem.localImagePath);
          }
          return item;
        }).toList(growable: false);
        results[i] = product.copyWith(comboItems: updatedComboItems);
      }

      return results;
    });
  }

  /// Synchronizes a single product's image after a targeted edit or update.
  Future<ProductModel> syncSingleProductImage(
    ProductModel product, {
    String? previousLocalPath,
    String? previousImageUrl,
  }) {
    return _runExclusive(() async {
      final dir = await _imagesDir();
      final remoteUrl = product.resolvedImageUrl?.trim();
      final nextKey = canonicalImageKey(product.imageUrl ?? remoteUrl);

      if (remoteUrl == null || remoteUrl.isEmpty || nextKey == null) {
        _deleteProductImagesInternal(
          dir,
          product.id,
          extraPath: previousLocalPath,
        );
        return _withLocalPath(product, null);
      }

      final prevKey = canonicalImageKey(previousImageUrl);
      if (prevKey != null &&
          prevKey == nextKey &&
          previousLocalPath != null &&
          previousLocalPath.isNotEmpty) {
        final existingFile = File(previousLocalPath);
        if (existingFile.existsSync() && existingFile.lengthSync() > 0) {
          return _withLocalPath(product, p.normalize(existingFile.path));
        }
      }

      final diskMatch = getCachedLocalPath(product.id, remoteUrl);
      if (diskMatch != null && diskMatch.isNotEmpty) {
        final diskFile = File(diskMatch);
        if (diskFile.existsSync() && diskFile.lengthSync() > 0) {
          _deleteProductImagesInternal(
            dir,
            product.id,
            keepFilename: p.basename(diskFile.path),
          );
          return _withLocalPath(product, p.normalize(diskFile.path));
        }
      }

      final syncToken = _nextSyncToken();
      final newFilename = await _downloadProductToDir(
        product,
        dir,
        syncToken: syncToken,
      );

      final newPath = newFilename != null
          ? p.normalize(p.join(dir.path, newFilename))
          : null;

      _deleteProductImagesInternal(
        dir,
        product.id,
        keepFilename: newFilename,
        extraPath: previousLocalPath != null &&
                p.normalize(previousLocalPath) != newPath
            ? previousLocalPath
            : null,
      );

      return _withLocalPath(product, newPath);
    });
  }

  /// Deletes the local image file(s) for a single product, if any exist.
  Future<void> deleteLocalImage(int productId, {String? extraPath}) {
    return _runExclusive(() async {
      final dir = await _imagesDir();
      _deleteProductImagesInternal(dir, productId, extraPath: extraPath);
    });
  }

  /// Deletes ALL cached product images and temporary staging directories.
  Future<void> clearAllImages() {
    return _runExclusive(() async {
      final dir = await _imagesDir();
      _deleteAllImageFiles(dir);
      _cleanupStaleStagingDirs(dir);
    });
  }

  Future<T> _runExclusive<T>(Future<T> Function() action) async {
    final prev = _activeOp;
    final completer = Completer<void>();
    _activeOp = completer.future;
    if (prev != null) {
      await prev;
    }
    try {
      return await action();
    } finally {
      if (identical(_activeOp, completer.future)) {
        _activeOp = null;
      }
      completer.complete();
    }
  }

  static String _nextSyncToken() {
    _tokenCounter++;
    return '${DateTime.now().microsecondsSinceEpoch}_$_tokenCounter';
  }

  Future<Directory> _imagesDir() async {
    if (_cachedImagesDirPath != null) {
      final dir = Directory(_cachedImagesDirPath!);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return dir;
    }

    if (Platform.environment.containsKey('FLUTTER_TEST') ||
        _isTestBindingActive()) {
      final fallback = Directory(
        p.normalize(
          p.join(Directory.systemTemp.path, 'subterminal_product_images'),
        ),
      );
      if (!fallback.existsSync()) {
        fallback.createSync(recursive: true);
      }
      _cachedImagesDirPath = fallback.path;
      return fallback;
    }

    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.normalize(p.join(base.path, 'product_images')));
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      _cachedImagesDirPath = dir.path;
      return dir;
    } catch (e) {
      debugPrint('ImageSync: getApplicationSupportDirectory unavailable: $e');
      final fallback = Directory(
        p.normalize(
          p.join(Directory.systemTemp.path, 'subterminal_product_images'),
        ),
      );
      if (!fallback.existsSync()) {
        fallback.createSync(recursive: true);
      }
      _cachedImagesDirPath = fallback.path;
      return fallback;
    }
  }

  static bool _isTestBindingActive() {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Test');
    } catch (_) {
      return false;
    }
  }

  Future<String?> _downloadProductToDir(
    ProductModel product,
    Directory targetDir, {
    required String syncToken,
  }) async {
    final remoteUrl = product.resolvedImageUrl?.trim();
    if (remoteUrl == null || remoteUrl.isEmpty) return null;

    final uri = Uri.tryParse(remoteUrl);
    if (uri == null || !uri.hasScheme) {
      debugPrint('ImageSync: invalid image URL for product ${product.id}: $remoteUrl');
      return null;
    }

    final urlHash = _hashUrl(canonicalImageKey(remoteUrl) ?? remoteUrl);

    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        final response = await client
            .get(uri, headers: AppConstants.apiHeaders)
            .timeout(_downloadTimeout);

        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          final contentType =
              (response.headers['content-type'] ?? '').toLowerCase();
          if (contentType.contains('text/html') ||
              contentType.contains('application/json') ||
              contentType.contains('text/plain')) {
            return null;
          }

          final ext = _extensionFromContentType(contentType) ??
              _extensionFromUrl(remoteUrl);
          final filename = 'product_${product.id}_${syncToken}_$urlHash$ext';
          final file = File(p.normalize(p.join(targetDir.path, filename)));
          file.writeAsBytesSync(response.bodyBytes, flush: true);
          return filename;
        }

        if (response.statusCode >= 400 && response.statusCode < 500) {
          return null;
        }
      } catch (e) {
        debugPrint(
          'ImageSync: error downloading image for product ${product.id} '
          '(attempt $attempt): $e',
        );
      }

      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }

    return null;
  }

  void _deleteAllImageFiles(Directory dir) {
    try {
      if (!dir.existsSync()) return;
      final entities = dir.listSync();
      for (final entity in entities) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name.startsWith('product_')) {
            _deleteFileAndEvict(entity);
          }
        }
      }
    } catch (e) {
      debugPrint('ImageSync: failed to clear cached images: $e');
    }
  }

  void _deleteProductImagesInternal(
    Directory dir,
    int productId, {
    String? keepFilename,
    String? extraPath,
  }) {
    try {
      if (dir.existsSync()) {
        final prefix = 'product_${productId}_';
        final entities = dir.listSync();
        for (final entity in entities) {
          if (entity is File) {
            final name = p.basename(entity.path);
            if (name.startsWith(prefix) && name != keepFilename) {
              _deleteFileAndEvict(entity);
            }
          }
        }
      }

      if (extraPath != null && extraPath.isNotEmpty) {
        final extraFile = File(p.normalize(extraPath));
        if (extraFile.existsSync()) {
          _deleteFileAndEvict(extraFile);
        }
      }
    } catch (e) {
      debugPrint('ImageSync: could not delete image for product $productId: $e');
    }
  }

  void _deleteFileAndEvict(File file) {
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      debugPrint('ImageSync: failed to delete ${file.path}: $e');
    }
    _evictFromFlutterImageCache(file);
  }

  bool _moveFileSync(File source, String destPath) {
    try {
      source.renameSync(destPath);
      return true;
    } catch (_) {
      try {
        source.copySync(destPath);
        if (source.existsSync()) {
          source.deleteSync();
        }
        return true;
      } catch (e) {
        debugPrint('ImageSync: failed to move staged image to $destPath: $e');
        return false;
      }
    }
  }

  void _cleanupStaleStagingDirs(Directory dir) {
    try {
      if (!dir.existsSync()) return;
      final entities = dir.listSync();
      for (final entity in entities) {
        if (entity is Directory &&
            p.basename(entity.path).startsWith(_stagingPrefix)) {
          _safeDeleteDirectory(entity);
        }
      }
    } catch (_) {}
  }

  void _safeDeleteDirectory(Directory dir) {
    try {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {}
  }

  static void _evictFromFlutterImageCache(File file) {
    try {
      PaintingBinding.instance.imageCache.evict(FileImage(file));
    } catch (_) {}
  }

  static String _hashUrl(String url) {
    final bytes = utf8.encode(url);
    final digest = md5.convert(bytes);
    return digest.toString().substring(0, 8);
  }

  static String? _extensionFromContentType(String contentType) {
    if (contentType.contains('image/png')) return '.png';
    if (contentType.contains('image/webp')) return '.webp';
    if (contentType.contains('image/gif')) return '.gif';
    if (contentType.contains('image/bmp')) return '.bmp';
    if (contentType.contains('image/jfif')) return '.jfif';
    if (contentType.contains('image/jpeg') || contentType.contains('image/jpg')) {
      return '.jpg';
    }
    return null;
  }

  static String _extensionFromUrl(String url) {
    try {
      final path = Uri.parse(url).path;
      final ext = p.extension(path).toLowerCase();
      const valid = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.jfif'};
      return valid.contains(ext) ? ext : '.jpg';
    } catch (_) {
      return '.jpg';
    }
  }

  static ProductModel _withLocalPath(ProductModel product, String? path) {
    return ProductModel.fromJson({
      ...product.toJson(),
      'local_image_path': path,
    });
  }
}

