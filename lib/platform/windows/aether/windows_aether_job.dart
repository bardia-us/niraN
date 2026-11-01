import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// A Windows job owns Aether and every Psiphon child, including after app exit.
class WindowsAetherJob {
  WindowsAetherJob._(this._handle);
  final Pointer<Void> _handle;
  bool _closed = false;
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _close = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CloseHandle');
  static final _terminate = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int)
      >('TerminateJobObject');
  static final _create = _kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Uint16>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Uint16>)
      >('CreateJobObjectW');
  static final _set = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Int32, Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int, Pointer<Void>, int)
      >('SetInformationJobObject');
  static final _open = _kernel
      .lookupFunction<
        Pointer<Void> Function(Uint32, Int32, Uint32),
        Pointer<Void> Function(int, int, int)
      >('OpenProcess');
  static final _assign = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)
      >('AssignProcessToJobObject');
  static final _heap = _kernel
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'GetProcessHeap',
      );
  static final _alloc = _kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Uint32, IntPtr),
        Pointer<Void> Function(Pointer<Void>, int, int)
      >('HeapAlloc');
  static final _free = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32, Pointer<Void>),
        int Function(Pointer<Void>, int, Pointer<Void>)
      >('HeapFree');

  factory WindowsAetherJob.attach(int pid) {
    if (!Platform.isWindows || sizeOf<IntPtr>() != 8) {
      throw UnsupportedError('Aether needs Windows x64');
    }
    final handle = _create(nullptr, nullptr);
    if (handle == nullptr) {
      throw const FileSystemException('Cannot create Aether job');
    }
    final data = _alloc(
      _heap(),
      8,
      144,
    ); // JOBOBJECT_EXTENDED_LIMIT_INFORMATION, zeroed.
    if (data == nullptr) {
      _close(handle);
      throw const FileSystemException('Cannot allocate Aether job');
    }
    try {
      data
          .cast<Uint8>()
          .asTypedList(144)
          .buffer
          .asByteData()
          .setUint32(16, 0x2000, Endian.little);
      if (_set(handle, 9, data, 144) == 0) {
        throw const FileSystemException('Cannot configure Aether job');
      }
      final child = _open(
        0x0101,
        0,
        pid,
      ); // PROCESS_SET_QUOTA | PROCESS_TERMINATE
      if (child == nullptr) {
        throw const FileSystemException('Cannot open Aether process');
      }
      try {
        if (_assign(handle, child) == 0) {
          throw const FileSystemException('Cannot own Aether process tree');
        }
      } finally {
        _close(child);
      }
      return WindowsAetherJob._(handle);
    } catch (_) {
      _close(handle);
      rethrow;
    } finally {
      _free(_heap(), 0, data);
    }
  }
  void terminate() {
    if (_closed) return;
    _terminate(_handle, 1);
    _close(_handle);
    _closed = true;
  }
}
