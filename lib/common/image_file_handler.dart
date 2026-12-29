import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
// Only needed by the commented-out thumbnail functions below.
// import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

class ImageFileHandler {
  final String prefix;
  const ImageFileHandler({required this.prefix});

  /// Largest edge (in pixels) of a stored image. Mobile picks are already
  /// limited to this by ImagePicker; desktop crops are downscaled to it.
  static const maxImageSide = 1024;

  Future<String> localPath() async {
    final directory = await imagesDirectory();
    return directory.path;
  }

  Future<String> getImagePath(int id) async {
    final path = await localPath();
    return '$path/${prefix}_$id.jpg';
  }

  Future<File> saveImageData(Uint8List data, int id) async {
    final path = await getImagePath(id);
    final prevFile = File(path);
    if (await prevFile.exists()) {
      await FileImage(prevFile).evict();
    }
    File newFile = await File(path).create();
    await newFile.writeAsBytes(await _downscaleIfNeeded(data));
    return newFile;
  }

  Future<File> saveImage(String pickedPath, int id) async {
    final tempFile = File(pickedPath);
    final path = await getImagePath(id);
    final prevFile = File(path);
    if (await prevFile.exists()) {
      await FileImage(prevFile).evict();
    }
    final newFile = await tempFile.copy(path);
    if (await tempFile.exists()) {
      await tempFile.delete();
    }
    return newFile;
  }

  /// Returns the image for [id], or `null` when it doesn't exist.
  /// Only checks the file system; nothing is decoded.
  Future<File?> findImage(int id) async {
    final file = File(await getImagePath(id));
    return await file.exists() && await file.length() > 0 ? file : null;
  }

  Future<File> loadImage(int id) async {
    final path = await getImagePath(id);
    final imageFile = File(path);
    if (await imageFile.exists()) {
      return imageFile;
    } else {
      return Future.error(FileSystemException("File Not Found", path));
    }
  }

  Future<void> deleteImage(int id) async {
    final path = await getImagePath(id);
    final file = File(path);
    if (await file.exists()) {
      await FileImage(file).evict();
      await file.delete();
    }
  }

  Future<void> deleteFile(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    } else {
      return Future.error(FileSystemException("File Not Found", path));
    }
  }

  // ---- Resize-on-decode (replaces stored thumbnails) ----

  /// Provider that decodes [file] directly at [side] x [side] physical
  /// pixels (aspect ratio preserved), so small previews use little memory.
  static ImageProvider resizedImageProvider(File file, int side) {
    return ResizeImage(
      FileImage(file),
      width: side,
      height: side,
      policy: ResizeImagePolicy.fit,
    );
  }

  /// Removes the resized decode of [file] from the image cache so an updated
  /// image is shown instead of the cached old one.
  static Future<bool> evictResizedImage(File file, int side) {
    return resizedImageProvider(file, side).evict();
  }

  /// Downscales encoded image [data] so its longest edge is at most
  /// [maxSide]. Returns the original bytes when no resize is needed or when
  /// decoding fails.
  Future<Uint8List> _downscaleIfNeeded(
    Uint8List data, {
    int maxSide = maxImageSide,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      final longest = math.max(width, height);
      if (longest <= maxSide) return data;
      final scale = maxSide / longest;
      codec = await descriptor.instantiateCodec(
        targetWidth: (width * scale).round(),
        targetHeight: (height * scale).round(),
      );
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      frame.image.dispose();
      return bytes?.buffer.asUint8List() ?? data;
    } catch (error) {
      debugPrint('Image downscale failed, saving original.\n$error');
      return data;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  // ---- Stored thumbnails (disabled) ----
  // Replaced by resize-on-decode (see resizedImageProvider). Kept for
  // reference; re-enabling needs the flutter_image_compress import above and
  // the dependency in pubspec.yaml.
  /*
  /// Thumbnail edge length in physical pixels. Thumbnails are shown at
  /// 100 logical pixels, so 300 px stays sharp on up to 3x density screens.
  static const thumbnailSide = 300;

  /// JPEG quality used for thumbnails (default of the compressor is 95).
  static const thumbnailQuality = 90;

  /// The size is part of the file name so thumbnails created with an older
  /// size are treated as missing and regenerated from the full image.
  Future<String> getThumbnailImagePath(int id) async {
    final path = await localPath();
    return '$path/${prefix}_${id}_thumb_$thumbnailSide.jpg';
  }

  /// Path used by older app versions for 100 px thumbnails.
  Future<String> _getLegacyThumbnailImagePath(int id) async {
    final path = await localPath();
    return '$path/${prefix}_${id}_thumb.jpg';
  }

  Future<void> _deleteLegacyThumbnail(int id) async {
    final legacy = File(await _getLegacyThumbnailImagePath(id));
    if (await legacy.exists()) {
      await FileImage(legacy).evict();
      await legacy.delete();
    }
  }

  /// Creates a downscaled thumbnail for the image with [id].
  /// Returns `true` when a non-empty thumbnail was written.
  Future<bool> saveThumbnail(int id, [int side = thumbnailSide]) async {
    final fromPath = await getImagePath(id);
    final toPath = await getThumbnailImagePath(id);
    final prevFile = File(toPath);
    if (await prevFile.exists()) {
      await FileImage(prevFile).evict();
      await prevFile.delete();
    }
    try {
      final result = await FlutterImageCompress.compressAndGetFile(
        fromPath,
        toPath,
        minWidth: side,
        minHeight: side,
        quality: thumbnailQuality,
      );
      if (result == null) {
        debugPrint('Thumbnail creation returned no file for $fromPath.');
        return false;
      }
      final thumbnail = File(toPath);
      if (!await thumbnail.exists() || await thumbnail.length() == 0) {
        debugPrint('Thumbnail creation produced an empty file for $fromPath.');
        if (await thumbnail.exists()) await thumbnail.delete();
        return false;
      }
      await _deleteLegacyThumbnail(id);
      return true;
    } catch (error) {
      // A failed thumbnail must not prevent the full image from being saved.
      debugPrint('Thumbnail creation failed for $fromPath.\n$error');
      return false;
    }
  }

  /// Returns the thumbnail for [id], creating it from the full image when it
  /// is missing or empty. Returns `null` when there is no usable image.
  Future<File?> loadOrCreateThumbnail(int id) async {
    final thumbnail = File(await getThumbnailImagePath(id));
    if (await thumbnail.exists() && await thumbnail.length() > 0) {
      return thumbnail;
    }
    if (!await File(await getImagePath(id)).exists()) return null;
    return await saveThumbnail(id) ? thumbnail : null;
  }

  Future<File> loadThumbnail(int id) async {
    final path = await getThumbnailImagePath(id);
    final imageFile = File(path);
    if (await imageFile.exists()) {
      return imageFile;
    } else {
      return Future.error(FileSystemException("File Not Found", path));
    }
  }

  Future<void> deleteThumbnail(int id) async {
    final file = File(await getThumbnailImagePath(id));
    if (await file.exists()) {
      await FileImage(file).evict();
      await file.delete();
    }
    await _deleteLegacyThumbnail(id);
  }
  */

  /// Deletes thumbnail files written by older app versions
  /// (`*_thumb.jpg`, `*_thumb_300.jpg`) for this family.
  Future<void> deleteLegacyThumbnails() async {
    final directory = await imagesDirectory();
    // Exact match so another family whose name starts with this prefix
    // is never touched.
    final pattern = RegExp(
      '^${RegExp.escape(prefix)}_\\d+_thumb(_\\d+)?\\.jpg\$',
    );
    await for (final entity in directory.list()) {
      final fileName = basename(entity.path);
      if (entity is File && pattern.hasMatch(fileName)) {
        try {
          await entity.delete();
        } catch (error) {
          debugPrint('Could not delete old thumbnail $fileName.\n$error');
        }
      }
    }
  }

  static Future<Directory> imagesDirectory() async {
    final directory = await getApplicationDocumentsDirectory();
    final imagesDir = await Directory(join(directory.path, 'images')).create();
    return imagesDir;
  }

  static Future<void> deleteFiles(String name) async {
    final directory = await imagesDirectory();
    if (await directory.exists()) {
      directory.list().forEach((file) async {
        String fileName = file.path.split('/').last;
        if (fileName.contains("${name}_")) {
          await file.delete();
        }
      });
    }
  }
}
