import 'dart:ffi';
import 'dart:io';

/// Win32 error codes relevant to `ReplaceFileW`.
abstract final class Win32ReplaceErrorCodes {
  static const int fileNotFound = 2;
  static const int accessDenied = 5;
  static const int notSameDevice = 17;
  static const int sharingViolation = 32;
  static const int unableToMoveReplacement = 1175;
  static const int unableToMoveReplacement2 = 1176;
  static const int unableToRemoveReplaced = 1177;
}

/// Outcome of a Windows native `ReplaceFileW` call.
class WindowsReplaceResult {
  /// Whether `ReplaceFileW` succeeded (`BOOL != 0`).
  final bool succeeded;

  /// Win32 `GetLastError()` code when [succeeded] is false, or `0` on success.
  final int win32ErrorCode;

  /// Human-readable diagnostic message.
  final String message;

  /// True when the Win32 contract guarantees the original target was NOT
  /// displaced (e.g., `ERROR_UNABLE_TO_MOVE_REPLACEMENT`, `ERROR_ACCESS_DENIED`,
  /// `ERROR_SHARING_VIOLATION`, `ERROR_FILE_NOT_FOUND`).
  final bool originalIntact;

  /// True when `ReplaceFileW` failed after displacing the original file into
  /// the backup path and could not automatically restore it
  /// (`ERROR_UNABLE_TO_MOVE_REPLACEMENT_2` = 1176). Recovery is required.
  final bool backupMayHoldOriginal;

  const WindowsReplaceResult({
    required this.succeeded,
    required this.win32ErrorCode,
    required this.message,
    required this.originalIntact,
    required this.backupMayHoldOriginal,
  });

  const WindowsReplaceResult.success()
    : succeeded = true,
      win32ErrorCode = 0,
      message = 'ReplaceFileW succeeded',
      originalIntact = false,
      backupMayHoldOriginal = false;

  factory WindowsReplaceResult.fromWin32Error(int errorCode) {
    switch (errorCode) {
      case Win32ReplaceErrorCodes.unableToMoveReplacement:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_UNABLE_TO_MOVE_REPLACEMENT=1175): '
              'replacement file could not be renamed; original target remains intact.',
          originalIntact: true,
          backupMayHoldOriginal: false,
        );
      case Win32ReplaceErrorCodes.unableToMoveReplacement2:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_UNABLE_TO_MOVE_REPLACEMENT_2=1176): '
              'replacement file could not be moved into place after displacing '
              'the original; original data may reside only in the backup path.',
          originalIntact: false,
          backupMayHoldOriginal: true,
        );
      case Win32ReplaceErrorCodes.unableToRemoveReplaced:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_UNABLE_TO_REMOVE_REPLACED=1177): '
              'unable to remove the replaced file.',
          originalIntact: false,
          backupMayHoldOriginal: true,
        );
      case Win32ReplaceErrorCodes.sharingViolation:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_SHARING_VIOLATION=32): '
              'file is locked by another process or scanner.',
          originalIntact: true,
          backupMayHoldOriginal: false,
        );
      case Win32ReplaceErrorCodes.accessDenied:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_ACCESS_DENIED=5): '
              'access denied.',
          originalIntact: true,
          backupMayHoldOriginal: false,
        );
      case Win32ReplaceErrorCodes.notSameDevice:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_NOT_SAME_DEVICE=17): '
              'source and target are on different volumes.',
          originalIntact: true,
          backupMayHoldOriginal: false,
        );
      case Win32ReplaceErrorCodes.fileNotFound:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message:
              'ReplaceFileW failed (ERROR_FILE_NOT_FOUND=2): '
              'target or replacement file does not exist.',
          originalIntact: true,
          backupMayHoldOriginal: false,
        );
      default:
        return WindowsReplaceResult(
          succeeded: false,
          win32ErrorCode: errorCode,
          message: 'ReplaceFileW failed with Win32 error code $errorCode.',
          originalIntact: false,
          backupMayHoldOriginal: true,
        );
    }
  }
}

/// Platform abstraction for Windows native file replacement (`ReplaceFileW`).
///
/// Isolates Win32 FFI bindings from lyric domain/codec logic and allows
/// deterministic fault injection across platforms.
abstract class WindowsFileReplacer {
  bool get isSupported;

  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = false,
  });
}

/// No-op implementation used on non-Windows platforms or when native replace
/// is intentionally disabled in tests.
class UnsupportedWindowsFileReplacer implements WindowsFileReplacer {
  const UnsupportedWindowsFileReplacer();

  @override
  bool get isSupported => false;

  @override
  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = false,
  }) {
    return const WindowsReplaceResult(
      succeeded: false,
      win32ErrorCode: -1,
      message: 'Windows ReplaceFileW is not supported on this platform.',
      originalIntact: true,
      backupMayHoldOriginal: false,
    );
  }
}

typedef _GetProcessHeapNative = Pointer<Void> Function();
typedef _GetProcessHeapDart = Pointer<Void> Function();

typedef _HeapAllocNative =
    Pointer<Void> Function(Pointer<Void> hHeap, Uint32 dwFlags, IntPtr dwBytes);
typedef _HeapAllocDart =
    Pointer<Void> Function(Pointer<Void> hHeap, int dwFlags, int dwBytes);

typedef _HeapFreeNative =
    Int32 Function(Pointer<Void> hHeap, Uint32 dwFlags, Pointer<Void> lpMem);
typedef _HeapFreeDart =
    int Function(Pointer<Void> hHeap, int dwFlags, Pointer<Void> lpMem);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

typedef _ReplaceFileWNative =
    Int32 Function(
      Pointer<Uint16> lpReplacedFileName,
      Pointer<Uint16> lpReplacementFileName,
      Pointer<Uint16> lpBackupFileName,
      Uint32 dwReplaceFlags,
      Pointer<Void> lpExclude,
      Pointer<Void> lpReserved,
    );
typedef _ReplaceFileWDart =
    int Function(
      Pointer<Uint16> lpReplacedFileName,
      Pointer<Uint16> lpReplacementFileName,
      Pointer<Uint16> lpBackupFileName,
      int dwReplaceFlags,
      Pointer<Void> lpExclude,
      Pointer<Void> lpReserved,
    );

/// Pure `dart:ffi` binding to Windows `kernel32.dll!ReplaceFileW`.
///
/// Uses `kernel32.dll` process heap allocation (`GetProcessHeap` / `HeapAlloc`
/// / `HeapFree`) so it requires zero external FFI packages while properly
/// freeing all UTF-16LE native string buffers in `finally`.
///
/// Guarantees:
/// - Replaces an existing [replacedPath] with [replacementPath] while
///   preserving NTFS metadata/ACLs/creation time and atomically moving the
///   original to [backupPath] inside a single Win32 call, eliminating the
///   user-space two-rename gap where a process crash could leave the target
///   missing.
/// - Does NOT guarantee sudden power-loss durability on its own (hardware and
///   filesystem write-back caches can still reorder or drop dirty pages).
class Win32Kernel32FileReplacer implements WindowsFileReplacer {
  static const int _heapZeroMemory = 0x00000008;
  static const int _replacefileWriteThrough = 0x00000001;
  static const int _replacefileIgnoreMergeErrors = 0x00000002;

  static DynamicLibrary? _kernel32;
  static _GetProcessHeapDart? _getProcessHeap;
  static _HeapAllocDart? _heapAlloc;
  static _HeapFreeDart? _heapFree;
  static _GetLastErrorDart? _getLastError;
  static _ReplaceFileWDart? _replaceFileW;

  const Win32Kernel32FileReplacer();

  @override
  bool get isSupported => Platform.isWindows;

  static void _ensureLoaded() {
    if (_kernel32 != null) return;
    final lib = DynamicLibrary.open('kernel32.dll');
    _getProcessHeap = lib
        .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>(
          'GetProcessHeap',
        );
    _heapAlloc = lib.lookupFunction<_HeapAllocNative, _HeapAllocDart>(
      'HeapAlloc',
    );
    _heapFree = lib.lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');
    _getLastError = lib.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
      'GetLastError',
    );
    _replaceFileW = lib.lookupFunction<_ReplaceFileWNative, _ReplaceFileWDart>(
      'ReplaceFileW',
    );
    _kernel32 = lib;
  }

  static Pointer<Uint16> _allocUtf16(Pointer<Void> heap, String value) {
    final units = value.codeUnits;
    final byteCount = (units.length + 1) * 2;
    final raw = _heapAlloc!(heap, _heapZeroMemory, byteCount);
    if (raw == nullptr) {
      throw StateError('HeapAlloc failed allocating $byteCount bytes');
    }
    final ptr = raw.cast<Uint16>();
    final view = ptr.asTypedList(units.length + 1);
    for (var i = 0; i < units.length; i++) {
      view[i] = units[i];
    }
    view[units.length] = 0;
    return ptr;
  }

  @override
  WindowsReplaceResult replaceFile({
    required String replacedPath,
    required String replacementPath,
    String? backupPath,
    bool writeThrough = false,
  }) {
    if (!Platform.isWindows) {
      return const UnsupportedWindowsFileReplacer().replaceFile(
        replacedPath: replacedPath,
        replacementPath: replacementPath,
        backupPath: backupPath,
        writeThrough: writeThrough,
      );
    }

    _ensureLoaded();
    final heap = _getProcessHeap!();
    Pointer<Uint16> pReplaced = nullptr;
    Pointer<Uint16> pReplacement = nullptr;
    Pointer<Uint16> pBackup = nullptr;

    try {
      pReplaced = _allocUtf16(heap, replacedPath);
      pReplacement = _allocUtf16(heap, replacementPath);
      if (backupPath != null) {
        pBackup = _allocUtf16(heap, backupPath);
      }

      var flags = _replacefileIgnoreMergeErrors;
      if (writeThrough) {
        flags |= _replacefileWriteThrough;
      }

      final ok = _replaceFileW!(
        pReplaced,
        pReplacement,
        pBackup,
        flags,
        nullptr,
        nullptr,
      );
      if (ok != 0) {
        return const WindowsReplaceResult.success();
      }
      final err = _getLastError!();
      return WindowsReplaceResult.fromWin32Error(err);
    } finally {
      if (pReplaced != nullptr) _heapFree!(heap, 0, pReplaced.cast<Void>());
      if (pReplacement != nullptr) {
        _heapFree!(heap, 0, pReplacement.cast<Void>());
      }
      if (pBackup != nullptr) _heapFree!(heap, 0, pBackup.cast<Void>());
    }
  }
}
