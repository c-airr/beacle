// Atrapa dart:io dla dema na webie: pliki zyja w pamieci, procesy i siec
// rzucaja UnsupportedError (wolajacy i tak to lapia, bo na desktopie tez moga
// sie nie udac).
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

final Map<String, List<int>> _files = {};
final Set<String> _dirs = {'/'};

Never _no(String what) => throw UnsupportedError('$what is not available in the web demo');

String _parentOf(String p) {
  final i = p.lastIndexOf('/');
  return i <= 0 ? '/' : p.substring(0, i);
}

class Platform {
  static const pathSeparator = '/';
  static const isWindows = false;
  static const isMacOS = false;
  static const isLinux = true;
  static const operatingSystem = 'linux';
  static const resolvedExecutable = '/demo/beacle';
  static const Map<String, String> environment = {'HOME': '/demo'};
}

class FileStat {
  final DateTime modified;
  final int size;
  FileStat(this.modified, this.size);
}

abstract class FileSystemEntity {
  String get path;
  bool existsSync();
  Future<bool> exists() async => existsSync();
  void deleteSync({bool recursive = false});
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    deleteSync(recursive: recursive);
    return this;
  }

  Directory get parent => Directory(_parentOf(path));
  Uri get uri => Uri.file(path);
  FileStat statSync() => FileStat(DateTime.now(), 0);
  Future<FileStat> stat() async => statSync();
}

enum FileMode { read, write, append, writeOnly, writeOnlyAppend }

class File extends FileSystemEntity {
  @override
  final String path;
  File(this.path);

  @override
  bool existsSync() => _files.containsKey(path);
  @override
  void deleteSync({bool recursive = false}) => _files.remove(path);

  List<int> readAsBytesSync() => _files[path] ?? _no('reading $path');
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(readAsBytesSync());
  String readAsStringSync({Encoding encoding = utf8}) => encoding.decode(readAsBytesSync());
  Future<String> readAsString({Encoding encoding = utf8}) async => readAsStringSync(encoding: encoding);
  List<String> readAsLinesSync() => const LineSplitter().convert(readAsStringSync());
  Future<List<String>> readAsLines() async => readAsLinesSync();

  void writeAsBytesSync(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) {
    final old = mode == FileMode.append ? (_files[path] ?? const []) : const <int>[];
    _files[path] = [...old, ...bytes];
  }

  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    writeAsBytesSync(bytes, mode: mode);
    return this;
  }

  void writeAsStringSync(String s, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(s), mode: mode);
  Future<File> writeAsString(String s, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) async {
    writeAsStringSync(s, mode: mode, encoding: encoding);
    return this;
  }

  void createSync({bool recursive = false, bool exclusive = false}) => _files.putIfAbsent(path, () => []);
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    createSync();
    return this;
  }

  int lengthSync() => _files[path]?.length ?? 0;
  Future<int> length() async => lengthSync();
  DateTime lastModifiedSync() => DateTime.now();
  Future<DateTime> lastModified() async => lastModifiedSync();

  File renameSync(String to) {
    _files[to] = _files.remove(path) ?? const [];
    return File(to);
  }

  Future<File> rename(String to) async => renameSync(to);
  File copySync(String to) {
    _files[to] = [...readAsBytesSync()];
    return File(to);
  }

  Future<File> copy(String to) async => copySync(to);
  Stream<List<int>> openRead([int? start, int? end]) => Stream.value(readAsBytesSync());
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) => IOSink._(this, mode);
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _no('RandomAccessFile');
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async => _no('RandomAccessFile');
}

class RandomAccessFile {
  Future<void> close() async {}
  void closeSync() {}
  Future<RandomAccessFile> writeFrom(List<int> b, [int s = 0, int? e]) async => this;
  void writeFromSync(List<int> b, [int s = 0, int? e]) {}
  Future<Uint8List> read(int n) async => Uint8List(0);
  Uint8List readSync(int n) => Uint8List(0);
  Future<RandomAccessFile> setPosition(int p) async => this;
  void setPositionSync(int p) {}
  int lengthSync() => 0;
  Future<int> length() async => 0;
}

class IOSink implements StreamSink<List<int>> {
  final File? _file;
  IOSink._(this._file, FileMode mode) {
    if (mode != FileMode.append) _file?.writeAsBytesSync(const []);
  }

  @override
  void add(List<int> data) => _file?.writeAsBytesSync(data, mode: FileMode.append);
  void write(Object? o) => add(utf8.encode('$o'));
  void writeln([Object? o = '']) => write('$o\n');
  @override
  void addError(Object e, [StackTrace? st]) {}
  @override
  Future<void> addStream(Stream<List<int>> s) => s.forEach(add);
  Future<void> flush() async {}
  @override
  Future<void> close() async {}
  @override
  Future<void> get done async {}
}

final stdout = IOSink._(null, FileMode.append);
final stderr = IOSink._(null, FileMode.append);
Never exit(int code) => _no('exit');
const pid = 0;

class Directory extends FileSystemEntity {
  @override
  final String path;
  Directory(this.path);

  static Directory get current => Directory('/demo');
  static Directory get systemTemp => Directory('/tmp');

  @override
  bool existsSync() => _dirs.contains(path);
  @override
  void deleteSync({bool recursive = false}) {
    _dirs.removeWhere((d) => d == path || d.startsWith('$path/'));
    _files.removeWhere((f, _) => f.startsWith('$path/'));
  }

  void createSync({bool recursive = false}) {
    for (var p = path; p != '/' && p.isNotEmpty; p = _parentOf(p)) {
      _dirs.add(p);
    }
  }

  Future<Directory> create({bool recursive = false}) async {
    createSync();
    return this;
  }

  Directory createTempSync([String prefix = '']) {
    final d = Directory('$path/$prefix${DateTime.now().microsecondsSinceEpoch}')..createSync();
    return d;
  }

  Future<Directory> createTemp([String prefix = '']) async => createTempSync(prefix);

  List<FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) => [
        for (final d in _dirs)
          if (_parentOf(d) == path && d != path) Directory(d),
        for (final f in _files.keys)
          if (_parentOf(f) == path) File(f),
      ];
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => Stream.fromIterable(listSync());
}

class ProcessResult {
  final int pid;
  final int exitCode;
  final dynamic stdout;
  final dynamic stderr;
  ProcessResult(this.pid, this.exitCode, this.stdout, this.stderr);
}

enum ProcessStartMode { normal, inheritStdio, detached, detachedWithStdio }

class Process {
  int get pid => 0;
  Stream<List<int>> get stdout => const Stream.empty();
  Stream<List<int>> get stderr => const Stream.empty();
  IOSink get stdin => IOSink._(null, FileMode.append);
  Future<int> get exitCode async => 0;
  bool kill() => false;

  static Future<ProcessResult> run(String exe, List<String> args,
          {String? workingDirectory, Map<String, String>? environment, bool runInShell = false, Encoding? stdoutEncoding, Encoding? stderrEncoding}) async =>
      _no('Process.run');
  static Future<Process> start(String exe, List<String> args,
          {String? workingDirectory, Map<String, String>? environment, bool runInShell = false, ProcessStartMode mode = ProcessStartMode.normal}) async =>
      _no('Process.start');
}

class HttpClient {
  Duration? connectionTimeout;
  void close({bool force = false}) {}
  Future<dynamic> postUrl(Uri u) async => _no('HttpClient');
  Future<dynamic> getUrl(Uri u) async => _no('HttpClient');
}

class Socket {
  static Future<Socket> connect(Object host, int port, {Duration? timeout}) async => _no('Socket');
  void destroy() {}
}

class WebSocket {
  static Future<WebSocket> connect(String url, {Iterable<String>? protocols, Map<String, dynamic>? headers}) async => _no('WebSocket');
}

class SocketException implements Exception {
  final String message;
  const SocketException(this.message);
}

class FileSystemException implements Exception {
  final String message;
  final String? path;
  const FileSystemException([this.message = '', this.path]);
}

class ProcessException implements Exception {
  final String executable;
  final List<String> arguments;
  final String message;
  const ProcessException(this.executable, this.arguments, [this.message = '']);
}

final Stream<List<int>> stdin = const Stream.empty();
