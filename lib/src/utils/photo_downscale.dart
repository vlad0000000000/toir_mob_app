import 'dart:typed_data';
import 'dart:ui' as ui;

import 'photo_validation.dart';

/// Пропорционально уменьшает изображение, если оно превышает серверный лимит
/// [maxUploadPhotoBytes] (10 МБ), используя встроенный кодек Flutter (`dart:ui`).
///
/// Для изображений в пределах лимита и невалидных файлов возвращает исходные
/// байты без изменений — дальнейшую проверку выполняет [validatePhotoBytes].
Future<Uint8List> downscalePhotoIfTooLarge(Uint8List bytes) async {
  if (bytes.length <= maxUploadPhotoBytes || !hasKnownImageSignature(bytes)) {
    return bytes;
  }
  for (final targetWidth in const [1600, 1200, 800, 600]) {
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) continue;
      final encoded = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      if (encoded.isNotEmpty && encoded.length <= maxUploadPhotoBytes) {
        return encoded;
      }
    } catch (_) {
      break;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }
  return bytes;
}
