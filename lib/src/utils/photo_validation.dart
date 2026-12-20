import 'dart:convert';
import 'dart:typed_data';

/// Серверный предел размера одного загружаемого изображения (10 МБ,
/// `backend/utilities/file_validation.py`).
const int maxUploadPhotoBytes = 10 * 1024 * 1024;

/// Максимальное число фотографий на один ремонт (`backend/api/v1/repair.py`).
const int maxRepairPhotos = 10;

/// Проверяет, что заголовок байтов соответствует поддерживаемому растровому
/// формату (JPEG, PNG, GIF, WebP, BMP, HEIC/HEIF/AVIF).
///
/// Нужен, чтобы отсеивать пустые, обрубленные или случайно подсунутые
/// не-изображения ещё до постановки записи в локальную очередь.
bool hasKnownImageSignature(Uint8List bytes) {
  if (bytes.length < 4) return false;
  // JPEG: FF D8 FF
  if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return true;
  }
  // GIF: GIF87a / GIF89a
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return true;
  }
  // WebP: RIFF....WEBP
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return true;
  }
  // BMP: BM
  if (bytes[0] == 0x42 && bytes[1] == 0x4D && bytes.length >= 14) return true;
  // ISO BMFF (HEIC / HEIF / AVIF): ....ftyp<brand> — отсекаем видео/аудио
  // контейнеры MP4/MOV/M4A/3GP, у которых байты 4..7 тоже `ftyp`.
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12));
    const imageBrands = {
      'heic',
      'heix',
      'hevc',
      'hevx',
      'mif1',
      'msf1',
      'avif',
      'avis',
    };
    return imageBrands.contains(brand);
  }
  return false;
}

/// Определяет MIME-подтип и расширение изображения по магическим байтам.
///
/// Сервер в `backend/utilities/file_validation.py` проверяет
/// `content_type.startswith("image/")` и реальное содержимое (JPEG/PNG/WebP/
/// GIF/BMP/HEIC/HEIF/AVIF), поэтому отправлять реальный тип вместо жёсткого
/// `image/jpeg` корректнее и не вводит хранилище/прокси в заблуждение.
({String subtype, String extension}) detectPhotoMediaType(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return (subtype: 'jpeg', extension: 'jpg');
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return (subtype: 'png', extension: 'png');
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return (subtype: 'gif', extension: 'gif');
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return (subtype: 'webp', extension: 'webp');
  }
  if (bytes.length >= 14 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return (subtype: 'bmp', extension: 'bmp');
  }
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12));
    if (brand == 'avif' || brand == 'avis') {
      return (subtype: 'avif', extension: 'avif');
    }
    if (brand == 'mif1' || brand == 'msf1') {
      return (subtype: 'heif', extension: 'heif');
    }
    if (brand == 'heic' ||
        brand == 'heix' ||
        brand == 'hevc' ||
        brand == 'hevx') {
      return (subtype: 'heic', extension: 'heic');
    }
  }
  return (subtype: 'jpeg', extension: 'jpg');
}

/// Проверяет сырые байты снимка перед сохранением и отправкой.
/// Возвращает `null`, если снимок валиден, иначе человекочитаемую причину.
String? validatePhotoBytes(Uint8List bytes) {
  if (bytes.isEmpty) {
    return 'Снимок пустой — попробуйте сделать фото ещё раз.';
  }
  if (bytes.length > maxUploadPhotoBytes) {
    return 'Фото больше 10 МБ — сделайте снимок меньшего размера.';
  }
  if (!hasKnownImageSignature(bytes)) {
    return 'Снимок повреждён или не является изображением — переснимите его.';
  }
  return null;
}

/// Проверяет base64-снимок (допускает data-URI с запятой).
String? validateBase64Photo(String raw, {int? index}) {
  final prefix = index == null ? '' : 'Снимок $index: ';
  final clean = raw.contains(',') ? raw.split(',').last.trim() : raw.trim();
  if (clean.isEmpty) {
    return '$prefix' 'Снимок пустой — попробуйте сделать фото ещё раз.';
  }
  final Uint8List bytes;
  try {
    bytes = base64Decode(clean);
  } catch (_) {
    return '$prefix' 'Снимок повреждён — удалите и переснимите его.';
  }
  final error = validatePhotoBytes(bytes);
  return error == null ? null : '$prefix$error';
}

/// Проверяет список base64-снимков осмотра; возвращает первую ошибку или `null`.
String? validateBase64Photos(Iterable<String> images) {
  var index = 0;
  for (final raw in images) {
    index++;
    final error = validateBase64Photo(raw, index: index);
    if (error != null) return error;
  }
  return null;
}
