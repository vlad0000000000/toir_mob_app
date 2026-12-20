import 'dart:typed_data';
import 'dart:ui' as ui;

import 'photo_validation.dart';

/// Целевой размер сжатого PNG при пережатии слишком больших кадров (> 10 МБ):
/// без него PNG шириной 1600px легко весит 7–9.8 МБ и в base64 раздувает
/// запись Hive и multipart-запрос на слабой цеховой связи.
const int _targetDownscaledPhotoBytes = 2 * 1024 * 1024;

/// Пропорционально уменьшает изображение, если оно превышает серверный лимит
/// [maxUploadPhotoBytes] (10 МБ), используя встроенный кодек Flutter (`dart:ui`).
///
/// Для изображений в пределах лимита и невалидных файлов возвращает исходные
/// байты без изменений — дальнейшую проверку выполняет [validatePhotoBytes].
Future<Uint8List> downscalePhotoIfTooLarge(Uint8List bytes) async {
  if (bytes.length <= maxUploadPhotoBytes || !hasKnownImageSignature(bytes)) {
    return bytes;
  }
  Uint8List? bestWithinServerLimit;
  for (final targetWidth in const [1200, 960, 720, 540]) {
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
      if (encoded.isEmpty) continue;
      if (encoded.length <= _targetDownscaledPhotoBytes) {
        return encoded;
      }
      if (encoded.length <= maxUploadPhotoBytes &&
          (bestWithinServerLimit == null ||
              encoded.length < bestWithinServerLimit.length)) {
        bestWithinServerLimit = encoded;
      }
    } catch (_) {
      break;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }
  return bestWithinServerLimit ?? bytes;
}
