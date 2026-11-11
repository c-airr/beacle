// Demo na webie: brak natywnych okien wyboru plikow.
class NativeDialogs {
  static Future<String?> saveFile(String suggestedName) async => throw const NativeDialogUnavailable();
  static Future<List<String>> openFiles() async => throw const NativeDialogUnavailable();
}

class NativeDialogUnavailable implements Exception {
  const NativeDialogUnavailable();
  @override
  String toString() => 'Not available in the web demo.';
}
