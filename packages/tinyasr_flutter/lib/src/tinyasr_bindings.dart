import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

final class FfiModels extends ffi.Opaque {}

final class FfiFileJob extends ffi.Opaque {}

final class FfiLid extends ffi.Opaque {}

typedef _TaVersionNative = ffi.Uint32 Function();
typedef _TaVersionDart = int Function();

typedef _TaModelsLoadNative = ffi.Pointer<FfiModels> Function(
  ffi.Pointer<Utf8> asrPath,
  ffi.Pointer<Utf8> vadPath,
  ffi.Pointer<Utf8> paraPath,
  ffi.Uint32 threads,
  ffi.Pointer<Utf8> err,
  ffi.Size errLen,
);
typedef _TaModelsLoadDart = ffi.Pointer<FfiModels> Function(
  ffi.Pointer<Utf8> asrPath,
  ffi.Pointer<Utf8> vadPath,
  ffi.Pointer<Utf8> paraPath,
  int threads,
  ffi.Pointer<Utf8> err,
  int errLen,
);

typedef _TaModelsFreeNative = ffi.Void Function(ffi.Pointer<FfiModels> m);
typedef _TaModelsFreeDart = void Function(ffi.Pointer<FfiModels> m);

typedef _TaModelsLangsNative = ffi.Pointer<Utf8> Function(
  ffi.Pointer<FfiModels> m,
);
typedef _TaModelsLangsDart = ffi.Pointer<Utf8> Function(
  ffi.Pointer<FfiModels> m,
);

typedef _TaStringFreeNative = ffi.Void Function(ffi.Pointer<Utf8> s);
typedef _TaStringFreeDart = void Function(ffi.Pointer<Utf8> s);

typedef _TaFileNewNative = ffi.Pointer<FfiFileJob> Function(
  ffi.Pointer<FfiModels> m,
  ffi.Pointer<Utf8> lang,
  ffi.Uint32 beam,
  ffi.Pointer<Utf8> err,
  ffi.Size errLen,
);
typedef _TaFileNewDart = ffi.Pointer<FfiFileJob> Function(
  ffi.Pointer<FfiModels> m,
  ffi.Pointer<Utf8> lang,
  int beam,
  ffi.Pointer<Utf8> err,
  int errLen,
);

typedef _TaFileSetContextNative = ffi.Void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<Utf8> title,
  ffi.Pointer<Utf8> description,
  ffi.Pointer<Utf8> caption,
  ffi.Float score,
);
typedef _TaFileSetContextDart = void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<Utf8> title,
  ffi.Pointer<Utf8> description,
  ffi.Pointer<Utf8> caption,
  double score,
);

typedef _TaFileSetEnhanceNative = ffi.Void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Int32 mode,
);
typedef _TaFileSetEnhanceDart = void Function(
  ffi.Pointer<FfiFileJob> job,
  int mode,
);

typedef _TaFilePushF32Native = ffi.Void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<ffi.Float> pcm,
  ffi.Size nSamples,
);
typedef _TaFilePushF32Dart = void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<ffi.Float> pcm,
  int nSamples,
);

typedef _TaFilePushPcm16Native = ffi.Void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<ffi.Int16> pcm,
  ffi.Size nSamples,
);
typedef _TaFilePushPcm16Dart = void Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<ffi.Int16> pcm,
  int nSamples,
);

typedef _TaFilePushWavFileNative = ffi.Int32 Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<Utf8> wavPath,
  ffi.Pointer<Utf8> err,
  ffi.Size errLen,
);
typedef _TaFilePushWavFileDart = int Function(
  ffi.Pointer<FfiFileJob> job,
  ffi.Pointer<Utf8> wavPath,
  ffi.Pointer<Utf8> err,
  int errLen,
);

typedef _TaFileFinishNative = ffi.Void Function(ffi.Pointer<FfiFileJob> job);
typedef _TaFileFinishDart = void Function(ffi.Pointer<FfiFileJob> job);

typedef _TaFileNextNative = ffi.Pointer<Utf8> Function(
  ffi.Pointer<FfiFileJob> job,
);
typedef _TaFileNextDart = ffi.Pointer<Utf8> Function(
  ffi.Pointer<FfiFileJob> job,
);

typedef _TaFileProgressNative = ffi.Float Function(ffi.Pointer<FfiFileJob> job);
typedef _TaFileProgressDart = double Function(ffi.Pointer<FfiFileJob> job);

typedef _TaFilePositionNative = ffi.Float Function(ffi.Pointer<FfiFileJob> job);
typedef _TaFilePositionDart = double Function(ffi.Pointer<FfiFileJob> job);

typedef _TaFileFreeNative = ffi.Void Function(ffi.Pointer<FfiFileJob> job);
typedef _TaFileFreeDart = void Function(ffi.Pointer<FfiFileJob> job);

typedef _TaLidLoadNative = ffi.Pointer<FfiLid> Function(
  ffi.Pointer<Utf8> lidPath,
  ffi.Pointer<Utf8> vadPath,
  ffi.Uint32 threads,
  ffi.Pointer<Utf8> err,
  ffi.Size errLen,
);
typedef _TaLidLoadDart = ffi.Pointer<FfiLid> Function(
  ffi.Pointer<Utf8> lidPath,
  ffi.Pointer<Utf8> vadPath,
  int threads,
  ffi.Pointer<Utf8> err,
  int errLen,
);

typedef _TaLidDetectF32Native = ffi.Int32 Function(
  ffi.Pointer<FfiLid> lid,
  ffi.Pointer<ffi.Float> pcm,
  ffi.Size nSamples,
  ffi.Pointer<Utf8> candidates,
  ffi.Pointer<Utf8> langOut,
  ffi.Size langOutLen,
  ffi.Pointer<ffi.Float> probOut,
);
typedef _TaLidDetectF32Dart = int Function(
  ffi.Pointer<FfiLid> lid,
  ffi.Pointer<ffi.Float> pcm,
  int nSamples,
  ffi.Pointer<Utf8> candidates,
  ffi.Pointer<Utf8> langOut,
  int langOutLen,
  ffi.Pointer<ffi.Float> probOut,
);

typedef _TaLidFreeNative = ffi.Void Function(ffi.Pointer<FfiLid> lid);
typedef _TaLidFreeDart = void Function(ffi.Pointer<FfiLid> lid);

/// Low-level `dart:ffi` bindings to `libtinyasr_ffi`.
class TinyAsrBindings {
  TinyAsrBindings._(ffi.DynamicLibrary lib)
      : version = lib.lookupFunction<_TaVersionNative, _TaVersionDart>(
          'ta_version',
        ),
        modelsLoad = lib.lookupFunction<_TaModelsLoadNative, _TaModelsLoadDart>(
          'ta_models_load',
        ),
        modelsFree = lib.lookupFunction<_TaModelsFreeNative, _TaModelsFreeDart>(
          'ta_models_free',
        ),
        modelsLangs =
            lib.lookupFunction<_TaModelsLangsNative, _TaModelsLangsDart>(
          'ta_models_langs',
        ),
        stringFree = lib.lookupFunction<_TaStringFreeNative, _TaStringFreeDart>(
          'ta_string_free',
        ),
        fileNew = lib.lookupFunction<_TaFileNewNative, _TaFileNewDart>(
          'ta_file_new',
        ),
        fileSetContext =
            lib.lookupFunction<_TaFileSetContextNative, _TaFileSetContextDart>(
          'ta_file_set_context',
        ),
        fileSetEnhance =
            lib.lookupFunction<_TaFileSetEnhanceNative, _TaFileSetEnhanceDart>(
          'ta_file_set_enhance',
        ),
        filePushF32 =
            lib.lookupFunction<_TaFilePushF32Native, _TaFilePushF32Dart>(
          'ta_file_push_f32',
        ),
        filePushPcm16 =
            lib.lookupFunction<_TaFilePushPcm16Native, _TaFilePushPcm16Dart>(
          'ta_file_push_pcm16',
        ),
        filePushWavFile = lib.lookupFunction<_TaFilePushWavFileNative,
            _TaFilePushWavFileDart>(
          'ta_file_push_wav_file',
        ),
        fileFinish = lib.lookupFunction<_TaFileFinishNative, _TaFileFinishDart>(
          'ta_file_finish',
        ),
        fileNext = lib.lookupFunction<_TaFileNextNative, _TaFileNextDart>(
          'ta_file_next',
        ),
        fileProgress =
            lib.lookupFunction<_TaFileProgressNative, _TaFileProgressDart>(
          'ta_file_progress',
        ),
        filePosition =
            lib.lookupFunction<_TaFilePositionNative, _TaFilePositionDart>(
          'ta_file_position',
        ),
        fileFree = lib.lookupFunction<_TaFileFreeNative, _TaFileFreeDart>(
          'ta_file_free',
        ),
        lidLoad = lib.lookupFunction<_TaLidLoadNative, _TaLidLoadDart>(
          'ta_lid_load',
        ),
        lidDetectF32 =
            lib.lookupFunction<_TaLidDetectF32Native, _TaLidDetectF32Dart>(
          'ta_lid_detect_f32',
        ),
        lidFree = lib.lookupFunction<_TaLidFreeNative, _TaLidFreeDart>(
          'ta_lid_free',
        );

  factory TinyAsrBindings.open({String? libraryPath}) {
    if (libraryPath != null) {
      return TinyAsrBindings._(ffi.DynamicLibrary.open(libraryPath));
    }
    if (Platform.isIOS || Platform.isMacOS) {
      // Static XCFramework linked into the runner executable
      return TinyAsrBindings._(ffi.DynamicLibrary.process());
    }
    if (Platform.isAndroid || Platform.isLinux) {
      return TinyAsrBindings._(ffi.DynamicLibrary.open('libtinyasr_ffi.so'));
    }
    if (Platform.isWindows) {
      return TinyAsrBindings._(ffi.DynamicLibrary.open('tinyasr_ffi.dll'));
    }
    throw UnsupportedError('Unsupported platform: ${Platform.operatingSystem}');
  }

  final _TaVersionDart version;
  final _TaModelsLoadDart modelsLoad;
  final _TaModelsFreeDart modelsFree;
  final _TaModelsLangsDart modelsLangs;
  final _TaStringFreeDart stringFree;
  final _TaFileNewDart fileNew;
  final _TaFileSetContextDart fileSetContext;
  final _TaFileSetEnhanceDart fileSetEnhance;
  final _TaFilePushF32Dart filePushF32;
  final _TaFilePushPcm16Dart filePushPcm16;
  final _TaFilePushWavFileDart filePushWavFile;
  final _TaFileFinishDart fileFinish;
  final _TaFileNextDart fileNext;
  final _TaFileProgressDart fileProgress;
  final _TaFilePositionDart filePosition;
  final _TaFileFreeDart fileFree;
  final _TaLidLoadDart lidLoad;
  final _TaLidDetectF32Dart lidDetectF32;
  final _TaLidFreeDart lidFree;
}
